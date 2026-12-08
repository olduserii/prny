import CoreGraphics
import Foundation
import ImageIO
import Network

public enum ESCPRError: LocalizedError, Sendable {
    case invalidAddress
    case connectionFailed(String)
    case sendFailed(String)
    case emptyDocument
    case rasterizationFailed
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidAddress:
            return "Некорректный IP-адрес или порт 9100."
        case .connectionFailed(let reason):
            return "Не удалось открыть прямое TCP-соединение (порт 9100): \(reason)"
        case .sendFailed(let reason):
            return "Ошибка передачи данных ESC/P-R: \(reason)"
        case .emptyDocument:
            return "Нет страниц для отправки на печать."
        case .rasterizationFailed:
            return "Не удалось преобразовать страницу в растровые строки ESC/P-R."
        case .cancelled:
            return "Печать отменена пользователем."
        }
    }
}

/// Hardware-accurate Epson ESC/P-R raster print engine streamed over raw TCP port 9100 via Wi-Fi.
/// Implements official Epson REMOTE1 + ESCPR (`setq`, `setj`, `sttp`, `setn`, RLE `dsnd`, `endp`, `endj`) framing.
public actor ESCPREngine {
    private let socketQueue = DispatchQueue(label: "com.ecoprint.l3250.escpr", qos: .userInitiated)
    private let streamBatchBytes = 48 * 1024 // Flush over TCP in ~48 KB bursts for smooth progress & low RAM

    public init() {}

    /// Builds and streams a hardware-accurate ESC/P-R raster job to Epson L3250 over TCP port 9100.
    public func sendJob(
        to printer: PrinterDevice,
        pages: [RenderedPage],
        settings: PrintSettings,
        onProgress: @escaping @Sendable (Double, Int64, Int64, Int) -> Void
    ) async throws {
        guard !pages.isEmpty else {
            throw ESCPRError.emptyDocument
        }
        guard !printer.ipAddress.isEmpty,
              let nwPort = NWEndpoint.Port(rawValue: printer.rawPort) else {
            throw ESCPRError.invalidAddress
        }

        // Force Wi-Fi interface so iOS routes 192.168.223.1 (Wi-Fi Direct) over en0 even while LTE is active.
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .wifi

        let connBox = SendableNWConnectionBox(
            NWConnection(
                host: NWEndpoint.Host(printer.ipAddress),
                port: nwPort,
                using: parameters
            )
        )

        defer {
            connBox.connection.stateUpdateHandler = nil
            connBox.cancel()
        }

        try await connect(connBox: connBox, timeoutSeconds: 8.0)
        // Detach handshake handler so nothing can interfere while streaming page bands.
        connBox.connection.stateUpdateHandler = nil

        // Epson EcoTank L3250 physical paper feed is portrait at 360 DPI (`ir = 0`).
        let dpi: Double = 360.0
        let dimsMM = settings.paperSize.dimensionsMM
        let mmToInch = 1.0 / 25.4
        let paperWidth = UInt32(ceil(Double(dimsMM.width) * mmToInch * dpi))
        let paperHeight = UInt32(ceil(Double(dimsMM.height) * mmToInch * dpi))
        let marginPx: UInt16 = settings.borderless ? 0 : UInt16(floor(3.0 * mmToInch * dpi))
        let printableWidth = Int(paperWidth) - 2 * Int(marginPx)
        let printableHeight = Int(paperHeight) - 2 * Int(marginPx)

        guard printableWidth > 0, printableHeight > 0 else {
            throw ESCPRError.rasterizationFailed
        }

        let effectiveCopies = max(1, min(99, settings.copies))
        let totalJobPages = pages.count * effectiveCopies

        // 1. Send REMOTE1 initialization + ESCPR mode + `setq` + `setj`
        var headerBuffer = Data()
        appendJobStartCommands(
            to: &headerBuffer,
            jobName: "EcoPrintL3250",
            settings: settings,
            paperWidth: paperWidth,
            paperHeight: paperHeight,
            marginPx: marginPx,
            printableWidth: UInt32(printableWidth),
            printableHeight: UInt32(printableHeight)
        )

        var totalBytesSent: Int64 = 0
        let estimatedTotalBytes = Int64(max(1, totalJobPages * printableHeight * 320))
        try await sendChunk(headerBuffer, over: connBox)
        totalBytesSent += Int64(headerBuffer.count)
        onProgress(0.03, totalBytesSent, max(estimatedTotalBytes, totalBytesSent + 1), 1)

        // 2. Stream each copy & page line-by-line as PackBits RLE 24-bit RGB `dsnd` commands
        var globalPageIndex = 0
        for _ in 0..<effectiveCopies {
            for page in pages {
                try Task.checkCancellation()
                globalPageIndex += 1
                let remainingPages = max(0, totalJobPages - globalPageIndex)

                guard let rgbBuffer = rasterizePageToPortraitRGB(
                    jpegData: page.jpegData,
                    targetWidth: printableWidth,
                    targetHeight: printableHeight,
                    sourceIsLandscape: page.isLandscape
                ) else {
                    throw ESCPRError.rasterizationFailed
                }

                var batch = Data(capacity: streamBatchBytes + 4096)
                appendESCPRCommand(&batch, commandClass: 0x70, code: "sttp", payload: Data()) // Start Page
                appendESCPRCommand(&batch, commandClass: 0x70, code: "setn", payload: Data([UInt8(min(99, globalPageIndex))]))

                let rowStride = printableWidth * 3
                var rleLine = Data()
                rleLine.reserveCapacity(rowStride + 64)

                for y in 0..<printableHeight {
                    try Task.checkCancellation()
                    let rowStart = y * rowStride
                    let rowEnd = rowStart + rowStride

                    // Skip pure-white rows for dramatic speed & bandwidth improvement on documents
                    let isPureWhite = rgbBuffer.withUnsafeBytes { raw -> Bool in
                        guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return false }
                        var i = rowStart
                        while i < rowEnd {
                            if base[i] != 0xFF { return false }
                            i += 1
                        }
                        return true
                    }

                    if !isPureWhite {
                        encodeRGBRowPackBits(rgbBuffer, start: rowStart, pixelCount: printableWidth, into: &rleLine)
                        var dsndPayload = Data(capacity: 7 + rleLine.count)
                        dsndPayload.appendUInt16BE(0)                       // x offset = 0
                        dsndPayload.appendUInt16BE(UInt16(clamping: y))     // y row index
                        dsndPayload.append(0x01)                            // cmode = 1 (PackBits RLE)
                        dsndPayload.appendUInt16BE(UInt16(clamping: rleLine.count))
                        dsndPayload.append(rleLine)
                        appendESCPRCommand(&batch, commandClass: 0x64, code: "dsnd", payload: dsndPayload)
                    }

                    if batch.count >= streamBatchBytes {
                        try await sendChunk(batch, over: connBox)
                        totalBytesSent += Int64(batch.count)
                        batch.removeAll(keepingCapacity: true)

                        let pageProgress = Double(y + 1) / Double(printableHeight)
                        let overall = (Double(globalPageIndex - 1) + pageProgress) / Double(max(1, totalJobPages))
                        let clampedFraction = min(0.97, max(0.04, overall))
                        let dynamicTotal = max(totalBytesSent + 1, Int64(Double(totalBytesSent) / max(0.05, clampedFraction)))
                        onProgress(clampedFraction, totalBytesSent, dynamicTotal, globalPageIndex)
                    }
                }

                // End Page (`endp`)
                appendESCPRCommand(&batch, commandClass: 0x70, code: "endp", payload: Data([UInt8(min(99, remainingPages))]))
                try await sendChunk(batch, over: connBox)
                totalBytesSent += Int64(batch.count)

                let overallAfterPage = min(0.98, Double(globalPageIndex) / Double(max(1, totalJobPages)))
                onProgress(overallAfterPage, totalBytesSent, max(totalBytesSent, estimatedTotalBytes), globalPageIndex)
            }
        }

        // 3. End Job (`endj`) + REMOTE1 Load Defaults & Job End
        var trailer = Data()
        appendJobEndCommands(to: &trailer)
        try await sendChunk(trailer, over: connBox)
        totalBytesSent += Int64(trailer.count)

        // Allow L3250 TCP receive buffer to flush completely before closing the socket.
        try? await Task.sleep(for: .milliseconds(350))
        onProgress(1.0, totalBytesSent, totalBytesSent, totalJobPages)
    }

    // MARK: - Hardware-Exact Epson REMOTE1 & ESC/P-R Framing

    private func appendJobStartCommands(
        to buffer: inout Data,
        jobName: String,
        settings: PrintSettings,
        paperWidth: UInt32,
        paperHeight: UInt32,
        marginPx: UInt16,
        printableWidth: UInt32,
        printableHeight: UInt32
    ) {
        // Exit packet mode + EJL header + ESC @
        buffer.append(contentsOf: [0x00, 0x00, 0x00, 0x1B, 0x01])
        buffer.append(Data("@EJL 1284.4\n@EJL     \n".utf8))
        buffer.append(contentsOf: [0x1B, 0x40])

        // Enter REMOTE1 mode
        buffer.append(contentsOf: [0x1B, 0x28, 0x52, 0x08, 0x00, 0x00])
        buffer.append(Data("REMOTE1".utf8))

        // TI: Current local timestamp (YYYY BE16, MM, DD, hh, mm, ss)
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: Date())
        var tiData = Data()
        tiData.appendUInt16BE(UInt16(clamping: comps.year ?? 2026))
        tiData.append(UInt8(clamping: comps.month ?? 1))
        tiData.append(UInt8(clamping: comps.day ?? 1))
        tiData.append(UInt8(clamping: comps.hour ?? 0))
        tiData.append(UInt8(clamping: comps.minute ?? 0))
        tiData.append(UInt8(clamping: comps.second ?? 0))
        appendRemote1Command(&buffer, cmd: "TI", data: tiData)

        // JS: Job Start
        appendRemote1Command(&buffer, cmd: "JS", data: Data([0x00, 0x00, 0x00]))

        // JH: Job Header
        var jhData = Data()
        jhData.append(0x00)
        jhData.appendUInt32BE(UInt32.random(in: 1...999_999))
        jhData.append(Data(jobName.prefix(32).utf8))
        appendRemote1Command(&buffer, cmd: "JH", data: jhData)

        // HD: Hardware Device (source platform = 4)
        appendRemote1Command(&buffer, cmd: "HD", data: Data([0x03, 0x04]))

        // PP: Paper Path (dst=1, src=0 = Rear paper tray, standard for Epson EcoTank L3250)
        appendRemote1Command(&buffer, cmd: "PP", data: Data([0x01, 0x00]))

        // Exit REMOTE1 mode
        buffer.append(contentsOf: [0x1B, 0x00, 0x00, 0x00])

        // Enter ESC/P-R Raster Mode: ESC ( R 06 00 00 ESCPR
        buffer.append(contentsOf: [0x1B, 0x28, 0x52, 0x06, 0x00, 0x00])
        buffer.append(Data("ESCPR".utf8))

        // `setq`: Media Type, Quality, Color Mode, Brightness/Contrast/Saturation (0), ColorPalette=0 (24-bit RGB), PaletteLen=0
        var setq = Data()
        setq.append(settings.mediaType.escprMediaTypeID)
        setq.append(settings.quality.escprQualityID)
        setq.append(settings.colorMode.escprColorModeID)
        setq.append(0x00) // brightness = 0
        setq.append(0x00) // contrast = 0
        setq.append(0x00) // saturation = 0
        setq.append(0x00) // cp = 0 (FULLCOLOR RGB)
        setq.appendUInt16BE(0) // palette length = 0
        appendESCPRCommand(&buffer, commandClass: 0x71, code: "setq", payload: setq)

        // `setj`: Paper dimensions, margins, printable area, resolution (ir=0 -> 360 DPI), print direction (0 -> bidirectional)
        var setj = Data()
        setj.appendUInt32BE(paperWidth)
        setj.appendUInt32BE(paperHeight)
        setj.appendUInt16BE(marginPx) // marginTop
        setj.appendUInt16BE(marginPx) // marginLeft
        setj.appendUInt32BE(printableWidth)
        setj.appendUInt32BE(printableHeight)
        setj.append(0x00) // ir = 0 (360 DPI native Micro Piezo head resolution)
        setj.append(0x00) // pd = 0 (bidirectional)
        appendESCPRCommand(&buffer, commandClass: 0x6A, code: "setj", payload: setj)
    }

    private func appendJobEndCommands(to buffer: inout Data) {
        appendESCPRCommand(&buffer, commandClass: 0x6A, code: "endj", payload: Data())
        buffer.append(contentsOf: [0x1B, 0x40]) // ESC @

        // Enter REMOTE1 -> Load Defaults (LD) -> Job End (JE) -> Exit REMOTE1
        buffer.append(contentsOf: [0x1B, 0x28, 0x52, 0x08, 0x00, 0x00])
        buffer.append(Data("REMOTE1".utf8))
        appendRemote1Command(&buffer, cmd: "LD", data: Data())
        appendRemote1Command(&buffer, cmd: "JE", data: Data())
        buffer.append(contentsOf: [0x1B, 0x00, 0x00, 0x00])
    }

    private func appendRemote1Command(_ buffer: inout Data, cmd: String, data: Data) {
        buffer.append(Data(cmd.utf8.prefix(2)))
        buffer.appendUInt16LE(UInt16(clamping: data.count + 1))
        buffer.append(0x00) // response byte
        buffer.append(data)
    }

    private func appendESCPRCommand(
        _ buffer: inout Data,
        commandClass: UInt8,
        code: String,
        payload: Data
    ) {
        // ESC + classByte ('q'/'j'/'p'/'d') + UInt32LE(payload.count) + 4-byte ASCII code + payload
        buffer.append(0x1B)
        buffer.append(commandClass)
        buffer.appendUInt32LE(UInt32(payload.count))
        let codeBytes = Array(code.utf8.prefix(4))
        buffer.append(contentsOf: codeBytes)
        if codeBytes.count < 4 {
            buffer.append(contentsOf: [UInt8](repeating: 0x20, count: 4 - codeBytes.count))
        }
        buffer.append(payload)
    }

    // MARK: - Portrait 24-bit RGB Rasterizer & PackBits RLE Encoder

    /// Decodes a rendered JPEG page into an exact `(targetWidth x targetHeight)` 24-bit RGB pixel buffer.
    /// If the rendered page is landscape, rotates it 90° clockwise so it feeds cleanly on portrait paper in L3250.
    private func rasterizePageToPortraitRGB(
        jpegData: Data,
        targetWidth: Int,
        targetHeight: Int,
        sourceIsLandscape: Bool
    ) -> Data? {
        guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }

        let bytesPerPixelRGBA = 4
        let rgbaCount = targetWidth * targetHeight * bytesPerPixelRGBA
        var rgbaBuffer = [UInt8](repeating: 0xFF, count: rgbaCount)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        let renderedOK: Bool = rgbaBuffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: targetWidth,
                      height: targetHeight,
                      bitsPerComponent: 8,
                      bytesPerRow: targetWidth * bytesPerPixelRGBA,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
                  ) else {
                return false
            }

            ctx.interpolationQuality = .high
            ctx.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))

            if sourceIsLandscape {
                // Rotate 90 degrees clockwise to fit portrait physical paper tray
                ctx.translateBy(x: 0, y: CGFloat(targetHeight))
                ctx.rotate(by: -.pi / 2.0)
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetHeight, height: targetWidth))
            } else {
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
            }
            return true
        }

        guard renderedOK else { return nil }

        // Pack RGBA -> tightly packed 24-bit RGB (3 bytes/pixel)
        var rgbData = Data(count: targetWidth * targetHeight * 3)
        rgbData.withUnsafeMutableBytes { dstRaw in
            rgbaBuffer.withUnsafeBytes { srcRaw in
                guard let dst = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let src = srcRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return
                }
                let pixelTotal = targetWidth * targetHeight
                var s = 0
                var d = 0
                for _ in 0..<pixelTotal {
                    dst[d] = src[s]
                    dst[d + 1] = src[s + 1]
                    dst[d + 2] = src[s + 2]
                    s += 4
                    d += 3
                }
            }
        }
        return rgbData
    }

    /// Standard Epson ESC/P-R PackBits RLE for 3-byte RGB pixels.
    private func encodeRGBRowPackBits(_ rgbData: Data, start: Int, pixelCount: Int, into out: inout Data) {
        out.removeAll(keepingCapacity: true)
        rgbData.withUnsafeBytes { raw in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var p = 0
            while p < pixelCount {
                let idx = start + p * 3
                let r = base[idx]
                let g = base[idx + 1]
                let b = base[idx + 2]

                var repeatCount = 1
                while (p + repeatCount) < pixelCount && repeatCount < 129 {
                    let nIdx = start + (p + repeatCount) * 3
                    if base[nIdx] == r && base[nIdx + 1] == g && base[nIdx + 2] == b {
                        repeatCount += 1
                    } else {
                        break
                    }
                }

                if repeatCount >= 2 {
                    // Control byte: 257 - repeatCount (0xFF for 2 ... 0x80 for 129)
                    out.append(UInt8(257 - repeatCount))
                    out.append(r)
                    out.append(g)
                    out.append(b)
                    p += repeatCount
                } else {
                    // Collect literal run of non-repeating pixels (1 ... 128)
                    let litStart = p
                    var litCount = 1
                    p += 1
                    while p < pixelCount && litCount < 128 {
                        if (p + 1) < pixelCount {
                            let cIdx = start + p * 3
                            let nIdx = cIdx + 3
                            if base[cIdx] == base[nIdx] && base[cIdx + 1] == base[nIdx + 1] && base[cIdx + 2] == base[nIdx + 2] {
                                break
                            }
                        }
                        litCount += 1
                        p += 1
                    }
                    out.append(UInt8(litCount - 1))
                    let byteStart = start + litStart * 3
                    out.append(base + byteStart, count: litCount * 3)
                }
            }
        }
    }

    // MARK: - NWConnection Async Helpers

    private func connect(connBox: SendableNWConnectionBox, timeoutSeconds: Double) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = OneShotVoidThrowingContinuation(continuation)

            let timeoutTask = Task {
                do {
                    try await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                connBox.cancel()
                box.resume(throwing: ESCPRError.connectionFailed("Истекло время ожидания ответа от порта 9100"))
            }

            connBox.connection.stateUpdateHandler = { @Sendable state in
                switch state {
                case .ready:
                    timeoutTask.cancel()
                    box.resume()
                case .failed(let error):
                    timeoutTask.cancel()
                    box.resume(throwing: ESCPRError.connectionFailed(error.localizedDescription))
                case .cancelled:
                    timeoutTask.cancel()
                    box.resume(throwing: ESCPRError.cancelled)
                default:
                    break
                }
            }

            connBox.connection.start(queue: socketQueue)
        }
    }

    private func sendChunk(_ data: Data, over connBox: SendableNWConnectionBox) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = OneShotVoidThrowingContinuation(continuation)
            connBox.connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    box.resume(throwing: ESCPRError.sendFailed(error.localizedDescription))
                } else {
                    box.resume()
                }
            })
        }
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        var little = value.littleEndian
        Swift.withUnsafeBytes(of: &little) { append(contentsOf: $0) }
    }

    mutating func appendUInt16BE(_ value: UInt16) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }

    mutating func appendUInt32BE(_ value: UInt32) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }
}

import Foundation
import Network

public enum ESCPRError: LocalizedError, Sendable {
    case invalidAddress
    case connectionFailed(String)
    case sendFailed(String)
    case emptyDocument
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
        case .cancelled:
            return "Печать отменена пользователем."
        }
    }
}

/// Direct Epson ESC/P-R raster job wrapper streamed over raw TCP port 9100 using Network.framework.
public actor ESCPREngine {
    private let socketQueue = DispatchQueue(label: "com.ecoprint.l3250.escpr", qos: .userInitiated)
    private let chunkSize = 32 * 1024 // 32 KB chunks for smooth progress & immediate cancellation

    public init() {}

    /// Builds and streams a complete ESC/P-R print job for all rendered pages over TCP port 9100.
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

        let jobStream = buildESCPJobBuffer(pages: pages, settings: settings)
        let totalBytes = Int64(jobStream.count)

        let connBox = SendableNWConnectionBox(
            NWConnection(
                host: NWEndpoint.Host(printer.ipAddress),
                port: nwPort,
                using: .tcp
            )
        )

        defer {
            connBox.cancel()
        }

        try await connect(connBox: connBox, timeoutSeconds: 8.0)

        var offset = 0
        let totalCount = jobStream.count

        while offset < totalCount {
            try Task.checkCancellation()

            let end = min(offset + chunkSize, totalCount)
            let chunk = jobStream.subdata(in: offset..<end)

            try await sendChunk(chunk, over: connBox)
            offset = end

            let fraction = Double(offset) / Double(max(1, totalCount))
            let estimatedPage = min(pages.count, max(1, Int(ceil(fraction * Double(pages.count)))))
            onProgress(fraction, Int64(offset), totalBytes, estimatedPage)
        }

        // Allow printer TCP buffer to drain cleanly before closing socket.
        try? await Task.sleep(for: .milliseconds(250))
        onProgress(1.0, totalBytes, totalBytes, pages.count)
    }

    // MARK: - ESC/P-R Binary Framing

    /// Constructs an Epson ESC/P-R job stream:
    /// 1. Exit packet mode & enter ESC/P-R mode
    /// 2. `jobd` (Job Description: paper dimensions, media type, quality, borderless, color mode, copies)
    /// 3. Per-page `stpg` + chunked JPEG/raster `dsnd` bands + `endp`
    /// 4. `endj` (End Job)
    private func buildESCPJobBuffer(pages: [RenderedPage], settings: PrintSettings) -> Data {
        var buffer = Data()

        // 1. Standard Epson initialization & enter ESC/P-R mode
        buffer.append(contentsOf: [0x1B, 0x01]) // ESC SOH (Exit Packet Mode)
        buffer.append(Data("@EJL 1284.4\n@EJL     \n".utf8))
        buffer.append(contentsOf: [0x1B, 0x40]) // ESC @ (Initialize printer)
        buffer.append(contentsOf: [0x1B, 0x40]) // ESC @
        // Enter ESC/P-R remote command mode: ESC ( R 08 00 00 REMOTE1
        buffer.append(contentsOf: [0x1B, 0x28, 0x52, 0x08, 0x00, 0x00])
        buffer.append(Data("REMOTE1".utf8))
        // Switch to ESC/P-R command language ("ESCP-R")
        buffer.append(contentsOf: [0x1B, 0x00, 0x00, 0x00])
        buffer.append(contentsOf: [0x1B, 0x63]) // ESC c (ESC/P-R class prefix)

        // 2. Job Description (`jobd`)
        let firstPage = pages[0]
        var jobdPayload = Data()
        jobdPayload.appendUInt32LE(UInt32(firstPage.pixelWidth))
        jobdPayload.appendUInt32LE(UInt32(firstPage.pixelHeight))
        jobdPayload.append(settings.paperSize.escprMediaSizeID)
        jobdPayload.append(settings.mediaType.escprMediaTypeID)
        jobdPayload.append(settings.quality.escprQualityID)
        jobdPayload.append(settings.borderless ? 0x01 : 0x00)
        jobdPayload.append(settings.colorMode.escprColorModeID)
        jobdPayload.append(UInt8(max(1, min(99, settings.copies))))
        // Resolution tag (360 DPI = 0x0168, 300 DPI = 0x012C)
        let dpiUInt16 = UInt16(settings.quality.targetDPI)
        jobdPayload.appendUInt16LE(dpiUInt16)
        appendESCPCommand(&buffer, commandClass: 0x6A, command: "jobd", payload: jobdPayload)

        // 3. Emit each copy/page
        let effectiveCopies = max(1, min(99, settings.copies))
        for _ in 0..<effectiveCopies {
            for page in pages {
                // Start Page (`stpg`)
                var stpgPayload = Data()
                stpgPayload.appendUInt32LE(UInt32(page.pixelWidth))
                stpgPayload.appendUInt32LE(UInt32(page.pixelHeight))
                stpgPayload.append(settings.borderless ? 0x01 : 0x00)
                stpgPayload.append(settings.colorMode.escprColorModeID)
                appendESCPCommand(&buffer, commandClass: 0x70, command: "stpg", payload: stpgPayload)

                // Send Page JPEG/Raster Data (`dsnd`) in 60 KB bands
                let bandSize = 60 * 1024
                var pageOffset = 0
                let jpegBytes = page.jpegData
                while pageOffset < jpegBytes.count {
                    let bandEnd = min(pageOffset + bandSize, jpegBytes.count)
                    let slice = jpegBytes.subdata(in: pageOffset..<bandEnd)
                    var dsndPayload = Data(capacity: 12 + slice.count)
                    dsndPayload.append(0x02) // Compression mode 0x02 = JPEG stream
                    dsndPayload.append(settings.colorMode == .monochrome ? 0x01 : 0x03) // Channels: 1=Gray, 3=RGB
                    let clampedWidth = UInt16(clamping: max(0, page.pixelWidth))
                    dsndPayload.appendUInt16LE(clampedWidth)
                    dsndPayload.appendUInt32LE(UInt32(pageOffset))
                    dsndPayload.appendUInt32LE(UInt32(slice.count))
                    dsndPayload.append(slice)
                    appendESCPCommand(&buffer, commandClass: 0x64, command: "dsnd", payload: dsndPayload)
                    pageOffset = bandEnd
                }

                // End Page (`endp`)
                appendESCPCommand(&buffer, commandClass: 0x70, command: "endp", payload: Data([0x00]))
            }
        }

        // 4. End Job (`endj`) + Form Feed / Reset
        appendESCPCommand(&buffer, commandClass: 0x6A, command: "endj", payload: Data())
        buffer.append(contentsOf: [0x1B, 0x40]) // ESC @

        return buffer
    }

    private func appendESCPCommand(
        _ buffer: inout Data,
        commandClass: UInt8,
        command: String,
        payload: Data
    ) {
        // ESC 'q' + UInt32LE(payload length) + class byte + 4-byte ASCII command + payload
        buffer.append(0x1B)
        buffer.append(0x71) // 'q'
        buffer.appendUInt32LE(UInt32(payload.count))
        buffer.append(commandClass)
        let cmdBytes = Array(command.utf8.prefix(4))
        buffer.append(contentsOf: cmdBytes)
        if cmdBytes.count < 4 {
            buffer.append(contentsOf: [UInt8](repeating: 0x20, count: 4 - cmdBytes.count))
        }
        buffer.append(payload)
    }

    // MARK: - NWConnection Async Helpers

    private func connect(connBox: SendableNWConnectionBox, timeoutSeconds: Double) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let box = OneShotThrowingContinuation<Void>(continuation)

            let timeoutTask = Task {
                try? await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
                connBox.cancel()
                box.resume(throwing: ESCPRError.connectionFailed("Истекло время ожидания ответа от порта 9100"))
            }

            connBox.connection.stateUpdateHandler = { @Sendable state in
                switch state {
                case .ready:
                    timeoutTask.cancel()
                    box.resume(returning: ())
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
            let box = OneShotThrowingContinuation<Void>(continuation)
            connBox.connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    box.resume(throwing: ESCPRError.sendFailed(error.localizedDescription))
                } else {
                    box.resume(returning: ())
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
}

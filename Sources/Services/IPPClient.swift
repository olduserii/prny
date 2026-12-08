import Foundation

public enum IPPError: LocalizedError, Sendable {
    case invalidEndpoint
    case httpFailure(Int, String)
    case ippStatusError(UInt16, String)
    case invalidResponse
    case networkFailure(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidEndpoint:
            return "Некорректный адрес IPP-принтера."
        case .httpFailure(let code, let details):
            if code == 426 {
                return "Принтер требует защищённое соединение IPPS (TLS, HTTP 426). \(details)"
            }
            return "Ошибка HTTP \(code) при подключении по IPP: \(details)"
        case .ippStatusError(let status, let message):
            return "Принтер отклонил IPP-задание (код 0x\(String(status, radix: 16, uppercase: true))): \(message)"
        case .invalidResponse:
            return "Принтер вернул некорректный ответ IPP."
        case .networkFailure(let details):
            return "Сетевая ошибка IPP: \(details)"
        case .cancelled:
            return "Печать отменена пользователем."
        }
    }
}

public struct IPPAttributes: Sendable {
    public let statusCode: UInt16
    public let statusMessage: String?
    public let printerState: Int?
    public let stateReasons: [String]
    public let makeAndModel: String?
    public let markerNames: [String]
    public let markerLevels: [Int]
    public let markerColors: [String]
    public let supportedFormats: [String]
}

public struct IPPJobResult: Sendable {
    public let statusCode: UInt16
    public let jobID: Int?
    public let statusMessage: String
}

/// URLSession delegate that trusts self-signed TLS certificates ONLY for local LAN / Wi-Fi Direct
/// printer hosts (RFC 1918, link-local, `.local`) and reports upload progress for IPP/IPPS requests.
public final class LocalPrinterSessionDelegate: NSObject, URLSessionDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let totalExpected: Int64
    private let onProgress: (@Sendable (Double, Int64, Int64) -> Void)?

    public init(
        totalExpected: Int64 = 1,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)? = nil
    ) {
        self.totalExpected = max(1, totalExpected)
        self.onProgress = onProgress
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let host = challenge.protectionSpace.host
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust,
           Self.isLocalPrinterHost(host) {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        let host = challenge.protectionSpace.host
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust,
           Self.isLocalPrinterHost(host) {
            completionHandler(.useCredential, URLCredential(trust: trust))
            return
        }
        completionHandler(.performDefaultHandling, nil)
    }

    public func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        guard let onProgress else { return }
        let denom = totalBytesExpectedToSend > 0 ? totalBytesExpectedToSend : totalExpected
        let fraction = min(0.98, max(0.0, Double(totalBytesSent) / Double(max(1, denom))))
        onProgress(fraction, totalBytesSent, denom)
    }

    /// Verifies that `host` belongs to a private LAN, Epson Wi-Fi Direct (`192.168.223.1`), or `.local` mDNS domain.
    public static func isLocalPrinterHost(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower.hasSuffix(".local") {
            return true
        }
        if lower.hasPrefix("192.168.") || lower.hasPrefix("10.") || lower.hasPrefix("169.254.") {
            return true
        }
        let parts = lower.split(separator: ".")
        if parts.count == 4, parts[0] == "172", let second = Int(parts[1]), (16...31).contains(second) {
            return true
        }
        return false
    }
}

/// Binary RFC 8010 / 8011 IPP/IPPS 1.1 & 2.0 client targeting port 631 (`/ipp/print`) on Epson L3250.
/// Automatically upgrades to IPPS (HTTPS over port 631 with local self-signed TLS trust) when the
/// Epson L3250 responds with HTTP 426 Upgrade Required.
public actor IPPClient {
    private var nextRequestID: Int32 = 1
    private var ippsPreferredHosts: Set<String> = []

    public init() {}

    // MARK: - Public API

    public func getPrinterAttributes(printer: PrinterDevice) async throws -> IPPAttributes {
        let preferTLS = ippsPreferredHosts.contains(printer.ipAddress)
        do {
            return try await performGetPrinterAttributes(printer: printer, useTLS: preferTLS)
        } catch IPPError.httpFailure(426, _) where !preferTLS {
            ippsPreferredHosts.insert(printer.ipAddress)
            return try await performGetPrinterAttributes(printer: printer, useTLS: true)
        } catch where !preferTLS {
            // Some L3250 firmware resets plain HTTP on port 631 instead of returning 426; try IPPS.
            if let result = try? await performGetPrinterAttributes(printer: printer, useTLS: true) {
                ippsPreferredHosts.insert(printer.ipAddress)
                return result
            }
            throw IPPError.networkFailure("Не удалось получить атрибуты IPP/IPPS с принтера \(printer.ipAddress).")
        }
    }

    public func sendPrintJob(
        to printer: PrinterDevice,
        documentData: Data,
        mimeType: String,
        jobName: String,
        settings: PrintSettings,
        landscape: Bool,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async throws -> IPPJobResult {
        let preferTLS = ippsPreferredHosts.contains(printer.ipAddress)

        do {
            return try await performSendPrintJob(
                to: printer,
                documentData: documentData,
                mimeType: mimeType,
                jobName: jobName,
                settings: settings,
                landscape: landscape,
                useTLS: preferTLS,
                onProgress: onProgress
            )
        } catch IPPError.httpFailure(426, _) where !preferTLS {
            // Epson EcoTank L3250 enforces TLS (IPPS) on port 631 -> transparently upgrade to HTTPS.
            ippsPreferredHosts.insert(printer.ipAddress)
            return try await performSendPrintJob(
                to: printer,
                documentData: documentData,
                mimeType: mimeType,
                jobName: jobName,
                settings: settings,
                landscape: landscape,
                useTLS: true,
                onProgress: onProgress
            )
        }
    }

    // MARK: - Internal IPP / IPPS Flows

    private func performGetPrinterAttributes(printer: PrinterDevice, useTLS: Bool) async throws -> IPPAttributes {
        guard let url = useTLS ? printer.ippsEndpointURL : printer.ippEndpointURL else {
            throw IPPError.invalidEndpoint
        }
        let uri = useTLS ? printer.ippsURI : printer.ippURI

        let payload = buildGetPrinterAttributesPayload(
            printerURI: uri,
            versionMajor: 2,
            versionMinor: 0,
            requestID: allocateRequestID()
        )

        var responseData = try await postIPP(url: url, body: payload, timeout: 6.0, onProgress: nil)
        var parsed = try parseIPPResponse(data: responseData)

        // Fallback to IPP 1.1 if printer rejects 2.0 version (0x0503 = server-error-version-not-supported).
        if parsed.statusCode == 0x0503 {
            let fallbackPayload = buildGetPrinterAttributesPayload(
                printerURI: uri,
                versionMajor: 1,
                versionMinor: 1,
                requestID: allocateRequestID()
            )
            responseData = try await postIPP(url: url, body: fallbackPayload, timeout: 6.0, onProgress: nil)
            parsed = try parseIPPResponse(data: responseData)
        }

        return parsed
    }

    private func performSendPrintJob(
        to printer: PrinterDevice,
        documentData: Data,
        mimeType: String,
        jobName: String,
        settings: PrintSettings,
        landscape: Bool,
        useTLS: Bool,
        onProgress: @escaping @Sendable (Double, Int64, Int64) -> Void
    ) async throws -> IPPJobResult {
        guard let url = useTLS ? printer.ippsEndpointURL : printer.ippEndpointURL else {
            throw IPPError.invalidEndpoint
        }
        let uri = useTLS ? printer.ippsURI : printer.ippURI

        let sanitizedJobName = String(jobName.prefix(80))
        let requestPayload = buildPrintJobPayload(
            printerURI: uri,
            jobName: sanitizedJobName,
            mimeType: mimeType,
            settings: settings,
            landscape: landscape,
            documentData: documentData,
            versionMajor: 2,
            versionMinor: 0,
            requestID: allocateRequestID()
        )

        var responseData = try await postIPP(url: url, body: requestPayload, timeout: 90.0, onProgress: onProgress)
        var parsed = try parseIPPResponse(data: responseData)

        if parsed.statusCode == 0x0503 {
            let fallbackPayload = buildPrintJobPayload(
                printerURI: uri,
                jobName: sanitizedJobName,
                mimeType: mimeType,
                settings: settings,
                landscape: landscape,
                documentData: documentData,
                versionMajor: 1,
                versionMinor: 1,
                requestID: allocateRequestID()
            )
            responseData = try await postIPP(url: url, body: fallbackPayload, timeout: 90.0, onProgress: onProgress)
            parsed = try parseIPPResponse(data: responseData)
        }

        // IPP 0x0000...0x00FF represent successful-ok / successful-ok-ignored-or-substituted-attributes.
        guard parsed.statusCode < 0x0100 else {
            throw IPPError.ippStatusError(parsed.statusCode, parsed.statusMessage ?? describeIPPStatus(parsed.statusCode))
        }

        return IPPJobResult(
            statusCode: parsed.statusCode,
            jobID: nil,
            statusMessage: parsed.statusMessage ?? "OK"
        )
    }

    // MARK: - HTTP / HTTPS Transport (Wi-Fi Direct safe)

    private func postIPP(
        url: URL,
        body: Data,
        timeout: TimeInterval,
        onProgress: (@Sendable (Double, Int64, Int64) -> Void)?
    ) async throws -> Data {
        try Task.checkCancellation()

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = max(timeout, 120)
        config.waitsForConnectivity = false
        // Force traffic over Wi-Fi (including Epson Wi-Fi Direct without internet, when status bar shows LTE).
        config.allowsCellularAccess = false

        let sessionDelegate = LocalPrinterSessionDelegate(
            totalExpected: Int64(body.count),
            onProgress: onProgress
        )
        let session = URLSession(configuration: config, delegate: sessionDelegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/ipp", forHTTPHeaderField: "Content-Type")
        request.setValue("EcoPrintL3250/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("\(body.count)", forHTTPHeaderField: "Content-Length")

        do {
            let (data, response) = try await session.upload(for: request, from: body)
            guard let httpResponse = response as? HTTPURLResponse else {
                throw IPPError.invalidResponse
            }
            guard (200...299).contains(httpResponse.statusCode) else {
                let rawSnippet = String(data: data.prefix(200), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let snippet = rawSnippet.isEmpty
                    ? HTTPURLResponse.localizedString(forStatusCode: httpResponse.statusCode)
                    : rawSnippet
                throw IPPError.httpFailure(httpResponse.statusCode, snippet)
            }
            onProgress?(1.0, Int64(body.count), Int64(body.count))
            return data
        } catch is CancellationError {
            throw IPPError.cancelled
        } catch let error as IPPError {
            throw error
        } catch {
            if (error as NSError).code == NSURLErrorCancelled {
                throw IPPError.cancelled
            }
            throw IPPError.networkFailure(error.localizedDescription)
        }
    }

    // MARK: - Binary IPP Encoder

    private func allocateRequestID() -> Int32 {
        let current = nextRequestID
        nextRequestID = nextRequestID == Int32.max ? 1 : nextRequestID + 1
        return current
    }

    private func buildGetPrinterAttributesPayload(
        printerURI: String,
        versionMajor: UInt8,
        versionMinor: UInt8,
        requestID: Int32
    ) -> Data {
        var data = Data()
        // Version + Operation ID (0x000B = Get-Printer-Attributes) + Request ID
        data.append(versionMajor)
        data.append(versionMinor)
        data.appendBigEndian(UInt16(0x000B))
        data.appendBigEndian(UInt32(bitPattern: requestID))

        // Operation Attributes Tag (0x01)
        data.append(0x01)
        appendStringAttribute(&data, tag: 0x47, name: "attributes-charset", value: "utf-8")
        appendStringAttribute(&data, tag: 0x48, name: "attributes-natural-language", value: "ru")
        appendStringAttribute(&data, tag: 0x45, name: "printer-uri", value: printerURI)

        let requested = [
            "printer-state",
            "printer-state-reasons",
            "printer-make-and-model",
            "marker-names",
            "marker-levels",
            "marker-colors",
            "document-format-supported"
        ]
        for (index, attrName) in requested.enumerated() {
            appendStringAttribute(
                &data,
                tag: 0x44,
                name: index == 0 ? "requested-attributes" : "",
                value: attrName
            )
        }

        // End of Attributes Tag (0x03)
        data.append(0x03)
        return data
    }

    private func buildPrintJobPayload(
        printerURI: String,
        jobName: String,
        mimeType: String,
        settings: PrintSettings,
        landscape: Bool,
        documentData: Data,
        versionMajor: UInt8,
        versionMinor: UInt8,
        requestID: Int32
    ) -> Data {
        var data = Data(capacity: 512 + documentData.count)

        // Header: Version + Operation ID (0x0002 = Print-Job) + Request ID
        data.append(versionMajor)
        data.append(versionMinor)
        data.appendBigEndian(UInt16(0x0002))
        data.appendBigEndian(UInt32(bitPattern: requestID))

        // Operation Attributes Group (0x01)
        data.append(0x01)
        appendStringAttribute(&data, tag: 0x47, name: "attributes-charset", value: "utf-8")
        appendStringAttribute(&data, tag: 0x48, name: "attributes-natural-language", value: "ru")
        appendStringAttribute(&data, tag: 0x45, name: "printer-uri", value: printerURI)
        appendStringAttribute(&data, tag: 0x42, name: "requesting-user-name", value: "EcoPrint iOS")
        appendStringAttribute(&data, tag: 0x42, name: "job-name", value: jobName)
        appendStringAttribute(&data, tag: 0x49, name: "document-format", value: mimeType)

        // Job Template Attributes Group (0x02)
        data.append(0x02)
        appendInt32Attribute(&data, tag: 0x21, name: "copies", value: Int32(max(1, min(99, settings.copies))))
        appendStringAttribute(&data, tag: 0x44, name: "media", value: settings.paperSize.ippMediaKeyword)
        appendInt32Attribute(&data, tag: 0x23, name: "print-quality", value: Int32(settings.quality.rawValue))
        appendStringAttribute(&data, tag: 0x44, name: "print-color-mode", value: settings.colorMode.ippKeyword)
        appendInt32Attribute(&data, tag: 0x23, name: "orientation-requested", value: landscape ? 4 : 3)
        appendStringAttribute(&data, tag: 0x44, name: "media-type", value: settings.mediaType.ippMediaTypeKeyword)

        // End of Attributes Tag (0x03)
        data.append(0x03)

        // Document Payload
        data.append(documentData)
        return data
    }

    private func appendStringAttribute(_ data: inout Data, tag: UInt8, name: String, value: String) {
        let nameBytes = Data(name.utf8)
        let valueBytes = Data(value.utf8)
        data.append(tag)
        data.appendBigEndian(UInt16(nameBytes.count))
        data.append(nameBytes)
        data.appendBigEndian(UInt16(valueBytes.count))
        data.append(valueBytes)
    }

    private func appendInt32Attribute(_ data: inout Data, tag: UInt8, name: String, value: Int32) {
        let nameBytes = Data(name.utf8)
        data.append(tag)
        data.appendBigEndian(UInt16(nameBytes.count))
        data.append(nameBytes)
        data.appendBigEndian(UInt16(4))
        data.appendBigEndian(UInt32(bitPattern: value))
    }

    // MARK: - Binary IPP Parser

    private func parseIPPResponse(data: Data) throws -> IPPAttributes {
        guard data.count >= 8 else {
            throw IPPError.invalidResponse
        }

        let bytes = Array(data)
        let statusCode = (UInt16(bytes[2]) << 8) | UInt16(bytes[3])
        var offset = 8

        var statusMessage: String?
        var printerState: Int?
        var stateReasons: [String] = []
        var makeAndModel: String?
        var markerNames: [String] = []
        var markerLevels: [Int] = []
        var markerColors: [String] = []
        var supportedFormats: [String] = []

        var currentAttributeName = ""

        while offset < bytes.count {
            let tag = bytes[offset]
            offset += 1

            // End of Attributes tag
            if tag == 0x03 {
                break
            }

            // Delimiter tags (group headers 0x00...0x0F)
            if tag < 0x10 {
                currentAttributeName = ""
                continue
            }

            // Attribute value entry: 2-byte nameLength, name, 2-byte valueLength, value
            guard offset + 2 <= bytes.count else { break }
            let nameLen = Int((UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1]))
            offset += 2

            guard offset + nameLen + 2 <= bytes.count else { break }
            if nameLen > 0 {
                currentAttributeName = String(bytes: bytes[offset..<(offset + nameLen)], encoding: .utf8) ?? ""
            }
            offset += nameLen

            let valueLen = Int((UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1]))
            offset += 2

            guard offset + valueLen <= bytes.count else { break }
            let valueSlice = bytes[offset..<(offset + valueLen)]
            offset += valueLen

            switch currentAttributeName {
            case "status-message":
                statusMessage = String(bytes: valueSlice, encoding: .utf8)
            case "printer-state":
                if valueLen == 4 {
                    printerState = Int(readInt32BigEndian(Array(valueSlice)))
                }
            case "printer-state-reasons":
                if let str = String(bytes: valueSlice, encoding: .utf8), !str.isEmpty {
                    stateReasons.append(str)
                }
            case "printer-make-and-model":
                if let str = String(bytes: valueSlice, encoding: .utf8), !str.isEmpty {
                    makeAndModel = str
                }
            case "marker-names":
                if let str = String(bytes: valueSlice, encoding: .utf8), !str.isEmpty {
                    markerNames.append(str)
                }
            case "marker-levels":
                if valueLen == 4 {
                    markerLevels.append(Int(readInt32BigEndian(Array(valueSlice))))
                }
            case "marker-colors":
                if let str = String(bytes: valueSlice, encoding: .utf8), !str.isEmpty {
                    markerColors.append(str)
                }
            case "document-format-supported":
                if let str = String(bytes: valueSlice, encoding: .utf8), !str.isEmpty {
                    supportedFormats.append(str)
                }
            default:
                break
            }
        }

        return IPPAttributes(
            statusCode: statusCode,
            statusMessage: statusMessage,
            printerState: printerState,
            stateReasons: stateReasons,
            makeAndModel: makeAndModel,
            markerNames: markerNames,
            markerLevels: markerLevels,
            markerColors: markerColors,
            supportedFormats: supportedFormats
        )
    }

    private func readInt32BigEndian(_ bytes: [UInt8]) -> Int32 {
        guard bytes.count == 4 else { return 0 }
        let raw = (UInt32(bytes[0]) << 24)
            | (UInt32(bytes[1]) << 16)
            | (UInt32(bytes[2]) << 8)
            | UInt32(bytes[3])
        return Int32(bitPattern: raw)
    }

    private func describeIPPStatus(_ code: UInt16) -> String {
        switch code {
        case 0x0400: return "Некорректный запрос (client-error-bad-request)"
        case 0x040A: return "Формат документа не поддерживается принтером"
        case 0x040B: return "Атрибуты печати не поддерживаются"
        case 0x0507: return "Принтер занят, попробуйте через несколько секунд"
        default: return "Неизвестная ошибка IPP"
        }
    }
}

private extension Data {
    mutating func appendBigEndian(_ value: UInt16) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }

    mutating func appendBigEndian(_ value: UInt32) {
        var big = value.bigEndian
        Swift.withUnsafeBytes(of: &big) { append(contentsOf: $0) }
    }
}

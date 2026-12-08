import Darwin
import Foundation
import Network

/// Thread-safe single-shot wrapper around CheckedContinuation for Network.framework callbacks under Swift 6 strict concurrency.
public final class OneShotContinuation<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, Never>?

    public init(_ continuation: CheckedContinuation<Value, Never>) {
        self.continuation = continuation
    }

    public func resume(returning value: Value) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(returning: value)
    }
}

/// Thread-safe single-shot wrapper around throwing Void CheckedContinuation under Swift 6 strict concurrency.
public final class OneShotVoidThrowingContinuation: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?

    public init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    public func resume() {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume()
    }

    public func resume(throwing error: Error) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(throwing: error)
    }
}

/// Thread-safe box allowing NWConnection lifecycle control inside Swift 6 @Sendable closures.
public final class SendableNWConnectionBox: @unchecked Sendable {
    public let connection: NWConnection

    public init(_ connection: NWConnection) {
        self.connection = connection
    }

    public func cancel() {
        connection.cancel()
    }
}

public actor PrinterDiscoveryService {
    public static let bonjourServiceTypes: [String] = [
        "_ipp._tcp",
        "_ipps._tcp",
        "_pdl-datastream._tcp",
        "_printer._tcp",
        "_http._tcp"
    ]

    private var activeBrowsers: [NWBrowser] = []
    private let browserQueue = DispatchQueue(label: "com.ecoprint.l3250.discovery", qos: .userInitiated)

    public init() {}

    /// Starts multi-protocol discovery (Bonjour mDNS + Epson UDP 3289 broadcast) and emits discovered devices via AsyncStream.
    public func discoverPrinters() -> AsyncStream<PrinterDevice> {
        stopBrowsers()
        return AsyncStream { continuation in
            let streamBox = StreamYieldBox(continuation: continuation)

            // 1. Launch Bonjour/mDNS browsers for all printer service types.
            for serviceType in Self.bonjourServiceTypes {
                let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(type: serviceType, domain: "local.")
                let parameters = NWParameters()
                parameters.includePeerToPeer = true
                let browser = NWBrowser(for: descriptor, using: parameters)

                browser.browseResultsChangedHandler = { @Sendable results, _ in
                    for result in results {
                        guard case let .service(name, type, domain, _) = result.endpoint else { continue }

                        var txtDict: [String: String] = [:]
                        if case let .bonjour(txtRecord) = result.metadata {
                            txtDict = txtRecord.dictionary
                        }

                        // Filter generic _http._tcp devices to Epson or printer-like services.
                        if serviceType == "_http._tcp" {
                            let combined = "\(name) \(txtDict["ty"] ?? "") \(txtDict["product"] ?? "")".uppercased()
                            let isLikelyPrinter = combined.contains("EPSON")
                                || combined.contains("L3250")
                                || combined.contains("ECOTANK")
                                || combined.contains("PRINTER")
                            if !isLikelyPrinter {
                                continue
                            }
                        }

                        let capturedName = name
                        let capturedType = type
                        let capturedDomain = domain
                        let capturedTXT = txtDict
                        Task {
                            if let resolved = await Self.resolveBonjourEndpoint(
                                serviceName: capturedName,
                                serviceType: capturedType,
                                domain: capturedDomain,
                                txtRecord: capturedTXT
                            ) {
                                streamBox.yield(resolved)
                            }
                        }
                    }
                }

                browser.start(queue: browserQueue)
                activeBrowsers.append(browser)
            }

            // 0. Immediate Epson Wi-Fi Direct probe (192.168.223.1 — works even when mDNS/broadcast is absent).
            let wifiDirectTask = Task.detached(priority: .userInitiated) {
                if let directDevice = await Self.probeWiFiDirectPrinter(timeoutSeconds: 2.0) {
                    streamBox.yield(directDevice)
                }
            }

            // 2. Launch Epson proprietary UDP 3289 broadcast probes (twice for reliability on busy Wi-Fi routers).
            let udpTask = Task.detached(priority: .userInitiated) {
                let firstWave = Self.performEpsonUDPBroadcastScan(listenDuration: 2.0)
                for device in firstWave {
                    streamBox.yield(device)
                }

                try? await Task.sleep(for: .milliseconds(800))
                guard !Task.isCancelled else { return }

                let secondWave = Self.performEpsonUDPBroadcastScan(listenDuration: 1.8)
                for device in secondWave {
                    streamBox.yield(device)
                }
            }

            continuation.onTermination = { @Sendable _ in
                wifiDirectTask.cancel()
                udpTask.cancel()
                Task {
                    await self.stopBrowsers()
                }
            }
        }
    }

    public func stopBrowsers() {
        for browser in activeBrowsers {
            browser.cancel()
        }
        activeBrowsers.removeAll()
    }

    /// Tests TCP reachability on IPP (631), ESC/P-R Raw (9100), and EWS HTTP (80) simultaneously.
    public static func testReachability(ipAddress: String, timeoutSeconds: Double = 2.5) async -> PortReachability {
        let trimmed = ipAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        async let probe631 = probeTCPPort(host: trimmed, port: 631, timeoutSeconds: timeoutSeconds)
        async let probe9100 = probeTCPPort(host: trimmed, port: 9100, timeoutSeconds: timeoutSeconds)
        async let probe80 = probeTCPPort(host: trimmed, port: 80, timeoutSeconds: timeoutSeconds)

        let (r631, r9100, r80) = await (probe631, probe9100, probe80)
        let denied = r631.localNetworkDenied || r9100.localNetworkDenied || r80.localNetworkDenied

        return PortReachability(
            ipAddress: trimmed,
            ipp631: r631.isOpen,
            raw9100: r9100.isOpen,
            http80: r80.isOpen,
            checkedAt: Date(),
            localNetworkDenied: denied
        )
    }

    /// Probes the standard Epson Wi-Fi Direct gateway (`192.168.223.1`) on ports 9100, 631, and 80.
    /// Returns a ready-to-use `PrinterDevice` if the iPhone is currently joined to the printer's Wi-Fi Direct AP.
    public static func probeWiFiDirectPrinter(
        ipAddress: String = WiFiDirectService.defaultEpsonIP,
        timeoutSeconds: Double = 2.0
    ) async -> PrinterDevice? {
        let reachability = await testReachability(ipAddress: ipAddress, timeoutSeconds: timeoutSeconds)
        guard reachability.isPrintable else {
            return nil
        }

        return PrinterDevice(
            id: ipAddress,
            name: "Epson EcoTank L3250 (Wi-Fi Direct)",
            model: "EPSON L3250 Series",
            ipAddress: ipAddress,
            ippPort: 631,
            rawPort: 9100,
            httpPort: 80,
            ippResourcePath: "/ipp/print",
            discoverySource: .wifiDirect,
            lastSeen: Date()
        )
    }

    // MARK: - Bonjour Resolution

    private struct ResolvedHostPort: Sendable {
        let ipAddress: String
        let port: UInt16
    }

    private static func resolveBonjourEndpoint(
        serviceName: String,
        serviceType: String,
        domain: String,
        txtRecord: [String: String]
    ) async -> PrinterDevice? {
        let endpoint = NWEndpoint.service(name: serviceName, type: serviceType, domain: domain, interface: nil)
        let params = NWParameters.tcp
        params.requiredInterfaceType = .wifi
        let connBox = SendableNWConnectionBox(NWConnection(to: endpoint, using: params))
        let queue = DispatchQueue(label: "com.ecoprint.l3250.resolve.\(UUID().uuidString)")

        let resolvedHostPort: ResolvedHostPort? = await withCheckedContinuation { continuation in
            let box = OneShotContinuation<ResolvedHostPort?>(continuation)

            let timeoutTask = Task {
                do {
                    try await Task.sleep(for: .seconds(2.5))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                connBox.cancel()
                box.resume(returning: nil)
            }

            connBox.connection.stateUpdateHandler = { @Sendable state in
                switch state {
                case .ready:
                    timeoutTask.cancel()
                    let extracted = Self.extractHostAndPort(from: connBox.connection.currentPath?.remoteEndpoint)
                    connBox.cancel()
                    box.resume(returning: extracted)
                case .failed, .cancelled:
                    timeoutTask.cancel()
                    connBox.cancel()
                    box.resume(returning: nil)
                default:
                    break
                }
            }

            connBox.connection.start(queue: queue)
        }

        guard let resolvedHostPort, !resolvedHostPort.ipAddress.isEmpty else {
            return nil
        }
        let ipAddress = resolvedHostPort.ipAddress
        let port = resolvedHostPort.port

        let modelFromTXT = txtRecord["ty"]
            ?? txtRecord["usb_MDL"]
            ?? txtRecord["product"]?.trimmingCharacters(in: CharacterSet(charactersIn: "()"))
            ?? serviceName

        var resourcePath = txtRecord["rp"] ?? "ipp/print"
        if !resourcePath.hasPrefix("/") {
            resourcePath = "/\(resourcePath)"
        }

        let ippPort: UInt16 = (serviceType.contains("_ipp")) ? port : 631
        let rawPort: UInt16 = (serviceType.contains("_pdl-datastream")) ? port : 9100
        let httpPort: UInt16 = (serviceType.contains("_http")) ? port : 80

        return PrinterDevice(
            id: ipAddress,
            name: serviceName,
            model: modelFromTXT,
            ipAddress: ipAddress,
            ippPort: ippPort,
            rawPort: rawPort,
            httpPort: httpPort,
            ippResourcePath: resourcePath,
            macAddress: txtRecord["mac"],
            discoverySource: .bonjour,
            lastSeen: Date()
        )
    }

    private static func extractHostAndPort(from endpoint: NWEndpoint?) -> ResolvedHostPort? {
        guard case let .hostPort(host, port) = endpoint else { return nil }
        switch host {
        case .ipv4(let ipv4):
            let bytes = Array(ipv4.rawValue)
            guard bytes.count == 4 else { return nil }
            let ipString = "\(bytes[0]).\(bytes[1]).\(bytes[2]).\(bytes[3])"
            return ResolvedHostPort(ipAddress: ipString, port: port.rawValue)
        case .ipv6(let ipv6):
            let raw = ipv6.debugDescription
            let cleaned = raw.components(separatedBy: "%").first ?? raw
            // Handle IPv4-mapped IPv6 addresses like ::ffff:192.168.1.50
            if cleaned.lowercased().hasPrefix("::ffff:") {
                return ResolvedHostPort(ipAddress: String(cleaned.dropFirst(7)), port: port.rawValue)
            }
            return ResolvedHostPort(ipAddress: cleaned, port: port.rawValue)
        case .name(let hostName, _):
            return ResolvedHostPort(ipAddress: hostName, port: port.rawValue)
        @unknown default:
            return nil
        }
    }

    // MARK: - Epson UDP 3289 Proprietary Discovery

    /// Broadcasts Epson ENPC discovery packets on UDP port 3289 to locate Epson L3250 even when router blocks mDNS.
    private static func performEpsonUDPBroadcastScan(listenDuration: TimeInterval) -> [PrinterDevice] {
        let sock = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard sock >= 0 else { return [] }
        defer { Darwin.close(sock) }

        var broadcastEnable: Int32 = 1
        _ = Darwin.setsockopt(
            sock,
            SOL_SOCKET,
            SO_BROADCAST,
            &broadcastEnable,
            socklen_t(MemoryLayout<Int32>.size)
        )

        var reuseAddr: Int32 = 1
        _ = Darwin.setsockopt(
            sock,
            SOL_SOCKET,
            SO_REUSEADDR,
            &reuseAddr,
            socklen_t(MemoryLayout<Int32>.size)
        )

        var timeout = timeval(tv_sec: 0, tv_usec: 300_000)
        _ = Darwin.setsockopt(
            sock,
            SOL_SOCKET,
            SO_RCVTIMEO,
            &timeout,
            socklen_t(MemoryLayout<timeval>.size)
        )

        var broadcastAddr = sockaddr_in()
        broadcastAddr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        broadcastAddr.sin_family = sa_family_t(AF_INET)
        broadcastAddr.sin_port = UInt16(3289).bigEndian
        broadcastAddr.sin_addr = in_addr(s_addr: UInt32(0xFFFF_FFFF))

        // Standard Epson ENPC discovery payload ("EPSONP\0\xff\0\0\0\0\0\0\0")
        let epsonProbe1: [UInt8] = [
            0x45, 0x50, 0x53, 0x4F, 0x4E, 0x50, // "EPSONP"
            0x00, 0xFF, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
        ]
        // Secondary Epson ENPC query payload ("EPSONQ\x03\x00\x00\x01\x00\x00\x00\x00")
        let epsonProbe2: [UInt8] = [
            0x45, 0x50, 0x53, 0x4F, 0x4E, 0x51, // "EPSONQ"
            0x03, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00
        ]

        for payload in [epsonProbe1, epsonProbe2] {
            _ = payload.withUnsafeBytes { rawBuffer in
                withUnsafePointer(to: &broadcastAddr) { addrPtr in
                    addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddrPtr in
                        Darwin.sendto(
                            sock,
                            rawBuffer.baseAddress,
                            payload.count,
                            0,
                            sockAddrPtr,
                            socklen_t(MemoryLayout<sockaddr_in>.size)
                        )
                    }
                }
            }
        }

        var discoveredByIP: [String: PrinterDevice] = [:]
        var recvBuffer = [UInt8](repeating: 0, count: 1024)
        let deadline = Date().addingTimeInterval(listenDuration)

        while Date() < deadline {
            var senderAddr = sockaddr_in()
            var senderAddrLen = socklen_t(MemoryLayout<sockaddr_in>.size)

            let bytesRead: Int = recvBuffer.withUnsafeMutableBytes { rawBuffer in
                withUnsafeMutablePointer(to: &senderAddr) { addrPtr in
                    addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddrPtr in
                        Darwin.recvfrom(
                            sock,
                            rawBuffer.baseAddress,
                            rawBuffer.count,
                            0,
                            sockAddrPtr,
                            &senderAddrLen
                        )
                    }
                }
            }

            if bytesRead <= 0 {
                continue
            }

            var ipCString = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            var addrCopy = senderAddr.sin_addr
            guard Darwin.inet_ntop(AF_INET, &addrCopy, &ipCString, socklen_t(INET_ADDRSTRLEN)) != nil else {
                continue
            }
            let ipAddress = ipCString.withUnsafeBufferPointer { ptr -> String in
                guard let base = ptr.baseAddress else { return "" }
                return String(cString: base)
            }
            guard !ipAddress.isEmpty else { continue }

            let packetData = Data(recvBuffer[0..<bytesRead])
            guard let parsed = parseEpsonUDPResponse(data: packetData, ipAddress: ipAddress) else {
                continue
            }

            discoveredByIP[ipAddress] = parsed
        }

        return Array(discoveredByIP.values)
    }

    private static func parseEpsonUDPResponse(data: Data, ipAddress: String) -> PrinterDevice? {
        // Epson responses start with "EPSONp" or "EPSONq" or contain "EPSON" ASCII strings.
        guard data.count >= 6 else { return nil }
        let header = String(data: data.prefix(5), encoding: .ascii)?.uppercased() ?? ""
        guard header == "EPSON" else { return nil }

        // Extract printable ASCII segments to find model name (e.g. "EPSON L3250 Series") and MAC.
        var segments: [String] = []
        var currentBytes: [UInt8] = []
        for byte in data {
            if byte >= 0x20 && byte <= 0x7E {
                currentBytes.append(byte)
            } else if currentBytes.count >= 4 {
                if let str = String(bytes: currentBytes, encoding: .ascii)?
                    .trimmingCharacters(in: .whitespacesAndNewlines),
                   !str.isEmpty {
                    segments.append(str)
                }
                currentBytes.removeAll(keepingCapacity: true)
            } else {
                currentBytes.removeAll(keepingCapacity: true)
            }
        }
        if currentBytes.count >= 4,
           let str = String(bytes: currentBytes, encoding: .ascii)?
               .trimmingCharacters(in: .whitespacesAndNewlines),
           !str.isEmpty {
            segments.append(str)
        }

        let filtered = segments.filter { segment in
            let upper = segment.uppercased()
            return upper != "EPSONP" && upper != "EPSONQ"
        }

        let modelName = filtered.first(where: { $0.uppercased().contains("L3250") })
            ?? filtered.first(where: { $0.uppercased().contains("EPSON") && $0.count > 6 })
            ?? filtered.first(where: { $0.count >= 5 })
            ?? "EPSON EcoTank L3250"

        return PrinterDevice(
            id: ipAddress,
            name: modelName,
            model: modelName,
            ipAddress: ipAddress,
            ippPort: 631,
            rawPort: 9100,
            httpPort: 80,
            ippResourcePath: "/ipp/print",
            discoverySource: .epsonUDP,
            lastSeen: Date()
        )
    }

    // MARK: - TCP Port Reachability Probe

    private struct PortProbeOutcome: Sendable {
        let isOpen: Bool
        let localNetworkDenied: Bool
    }

    private static func probeTCPPort(host: String, port: UInt16, timeoutSeconds: Double) async -> PortProbeOutcome {
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: port) else {
            return PortProbeOutcome(isOpen: false, localNetworkDenied: false)
        }

        let params = NWParameters.tcp
        params.requiredInterfaceType = .wifi
        let connBox = SendableNWConnectionBox(NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params))
        let queue = DispatchQueue(label: "com.ecoprint.l3250.probe.\(port).\(UUID().uuidString)")

        return await withCheckedContinuation { continuation in
            let box = OneShotContinuation<PortProbeOutcome>(continuation)

            let timeoutTask = Task {
                do {
                    try await Task.sleep(for: .milliseconds(Int(timeoutSeconds * 1000)))
                } catch {
                    return
                }
                guard !Task.isCancelled else { return }
                connBox.cancel()
                box.resume(returning: PortProbeOutcome(isOpen: false, localNetworkDenied: false))
            }

            connBox.connection.stateUpdateHandler = { @Sendable state in
                switch state {
                case .ready:
                    timeoutTask.cancel()
                    connBox.cancel()
                    box.resume(returning: PortProbeOutcome(isOpen: true, localNetworkDenied: false))
                case .waiting(let error):
                    if Self.isLocalNetworkPolicyError(error) {
                        timeoutTask.cancel()
                        connBox.cancel()
                        box.resume(returning: PortProbeOutcome(isOpen: false, localNetworkDenied: true))
                    }
                case .failed(let error):
                    timeoutTask.cancel()
                    connBox.cancel()
                    box.resume(returning: PortProbeOutcome(isOpen: false, localNetworkDenied: Self.isLocalNetworkPolicyError(error)))
                case .cancelled:
                    timeoutTask.cancel()
                    box.resume(returning: PortProbeOutcome(isOpen: false, localNetworkDenied: false))
                default:
                    break
                }
            }

            connBox.connection.start(queue: queue)
        }
    }

    private static func isLocalNetworkPolicyError(_ error: NWError) -> Bool {
        switch error {
        case .dns(let dnsError):
            return dnsError == -65570 // kDNSServiceErr_PolicyDenied
        case .posix(let posixError):
            return posixError == .EPERM
        default:
            return false
        }
    }
}

private final class StreamYieldBox: @unchecked Sendable {
    private let continuation: AsyncStream<PrinterDevice>.Continuation

    init(continuation: AsyncStream<PrinterDevice>.Continuation) {
        self.continuation = continuation
    }

    func yield(_ device: PrinterDevice) {
        continuation.yield(device)
    }
}

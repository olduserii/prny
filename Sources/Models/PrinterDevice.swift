import Foundation

public enum DiscoverySource: String, Codable, Sendable, Hashable {
    case wifiDirect
    case bonjour
    case epsonUDP
    case manual

    public var displayBadge: String {
        switch self {
        case .wifiDirect:
            return "Wi-Fi Direct (192.168.223.1)"
        case .bonjour:
            return "Bonjour / mDNS"
        case .epsonUDP:
            return "Epson UDP 3289"
        case .manual:
            return "Вручную по IP"
        }
    }
}

public enum ConnectionProtocol: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case auto
    case ipp
    case escpr

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto:
            return "Авто (ESC/P-R → IPPS)"
        case .ipp:
            return "Только IPP/IPPS (порт 631)"
        case .escpr:
            return "Только ESC/P-R (порт 9100)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .auto:
            return "Авто"
        case .ipp:
            return "IPP 631"
        case .escpr:
            return "ESC/P-R 9100"
        }
    }
}

public struct PortReachability: Codable, Sendable, Hashable {
    public let ipAddress: String
    public let ipp631: Bool
    public let raw9100: Bool
    public let http80: Bool
    public let checkedAt: Date
    public let localNetworkDenied: Bool

    public init(
        ipAddress: String,
        ipp631: Bool,
        raw9100: Bool,
        http80: Bool,
        checkedAt: Date = Date(),
        localNetworkDenied: Bool = false
    ) {
        self.ipAddress = ipAddress
        self.ipp631 = ipp631
        self.raw9100 = raw9100
        self.http80 = http80
        self.checkedAt = checkedAt
        self.localNetworkDenied = localNetworkDenied
    }

    public var isPrintable: Bool {
        ipp631 || raw9100
    }

    public var isAnyPortOpen: Bool {
        ipp631 || raw9100 || http80
    }

    public var diagnosticMessage: String {
        if localNetworkDenied {
            return "Нет доступа к локальной сети. Разрешите доступ в Настройках iOS → EcoPrint L3250 → Локальная сеть."
        }
        if ipp631 && raw9100 {
            return "Принтер в сети: доступны IPP (631) и прямой ESC/P-R (9100)."
        }
        if ipp631 {
            return "Доступен протокол IPP (порт 631). Готов к печати."
        }
        if raw9100 {
            return "Доступен прямой протокол ESC/P-R (порт 9100). Готов к печати."
        }
        if http80 {
            return "Отвечает только веб-интерфейс (порт 80). Проверьте, не спит ли принтер и включена ли сетевая печать."
        }
        return "Принтер не отвечает на \(ipAddress). Убедитесь, что Epson L3250 включён, не спит и находится в той же сети Wi-Fi."
    }
}

public struct PrinterDevice: Identifiable, Codable, Sendable, Hashable {
    public let id: String
    public var name: String
    public var model: String
    public var ipAddress: String
    public var ippPort: UInt16
    public var rawPort: UInt16
    public var httpPort: UInt16
    public var ippResourcePath: String
    public var macAddress: String?
    public var discoverySource: DiscoverySource
    public var lastSeen: Date

    public init(
        id: String? = nil,
        name: String,
        model: String,
        ipAddress: String,
        ippPort: UInt16 = 631,
        rawPort: UInt16 = 9100,
        httpPort: UInt16 = 80,
        ippResourcePath: String = "/ipp/print",
        macAddress: String? = nil,
        discoverySource: DiscoverySource,
        lastSeen: Date = Date()
    ) {
        self.id = id ?? ipAddress
        self.name = name
        self.model = model
        self.ipAddress = ipAddress
        self.ippPort = ippPort
        self.rawPort = rawPort
        self.httpPort = httpPort
        self.ippResourcePath = ippResourcePath.hasPrefix("/") ? ippResourcePath : "/\(ippResourcePath)"
        self.macAddress = macAddress
        self.discoverySource = discoverySource
        self.lastSeen = lastSeen
    }

    public var isEpsonL3250: Bool {
        let combined = "\(name) \(model)".uppercased()
        return combined.contains("L3250") || combined.contains("L3251") || combined.contains("L3256")
    }

    public var isEpson: Bool {
        let combined = "\(name) \(model)".uppercased()
        return combined.contains("EPSON") || combined.contains("ECOTANK") || isEpsonL3250
    }

    public var displayTitle: String {
        if !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        if !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return model
        }
        return "Epson EcoTank L3250 (\(ipAddress))"
    }

    public var ippEndpointURL: URL? {
        URL(string: "http://\(ipAddress):\(ippPort)\(ippResourcePath)")
    }

    public var ippsEndpointURL: URL? {
        URL(string: "https://\(ipAddress):\(ippPort)\(ippResourcePath)")
    }

    public var ippURI: String {
        "ipp://\(ipAddress):\(ippPort)\(ippResourcePath)"
    }

    public var ippsURI: String {
        "ipps://\(ipAddress):\(ippPort)\(ippResourcePath)"
    }

    public var isWiFiDirect: Bool {
        discoverySource == .wifiDirect || ipAddress == "192.168.223.1"
    }
}

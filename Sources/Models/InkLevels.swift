import Foundation
import SwiftUI

public enum InkColorType: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case black
    case cyan
    case magenta
    case yellow

    public var id: String { rawValue }

    public var shortCode: String {
        switch self {
        case .black: return "BK"
        case .cyan: return "C"
        case .magenta: return "M"
        case .yellow: return "Y"
        }
    }

    public var displayName: String {
        switch self {
        case .black: return "Чёрный"
        case .cyan: return "Голубой"
        case .magenta: return "Пурпурный"
        case .yellow: return "Жёлтый"
        }
    }

    public var bottleCode: String {
        switch self {
        case .black: return "103 BK"
        case .cyan: return "103 C"
        case .magenta: return "103 M"
        case .yellow: return "103 Y"
        }
    }

    public var swiftUIColor: Color {
        switch self {
        case .black:
            return Color(red: 0.14, green: 0.15, blue: 0.18)
        case .cyan:
            return Color(red: 0.00, green: 0.68, blue: 0.94)
        case .magenta:
            return Color(red: 0.90, green: 0.08, blue: 0.52)
        case .yellow:
            return Color(red: 0.98, green: 0.80, blue: 0.05)
        }
    }
}

public struct InkTankLevel: Identifiable, Codable, Sendable, Hashable {
    public var id: String { color.rawValue }
    public let color: InkColorType
    public let level: Int?
    public let isLow: Bool

    public init(color: InkColorType, level: Int?, isLow: Bool = false) {
        self.color = color
        if let level {
            self.level = min(100, max(0, level))
            self.isLow = isLow || level <= 15
        } else {
            self.level = nil
            self.isLow = isLow
        }
    }

    public var formattedPercentage: String {
        guard let level else { return "—" }
        return "\(level)%"
    }
}

public enum PrinterOperationalState: String, Codable, Sendable, Hashable {
    case ready
    case printing
    case sleeping
    case paperOut
    case paperJam
    case coverOpen
    case offline
    case unknown

    public var title: String {
        switch self {
        case .ready: return "Готов к печати"
        case .printing: return "Идёт печать"
        case .sleeping: return "Спящий режим"
        case .paperOut: return "Нет бумаги"
        case .paperJam: return "Замятие бумаги"
        case .coverOpen: return "Открыта крышка"
        case .offline: return "Не в сети"
        case .unknown: return "Проверка..."
        }
    }

    public var symbolName: String {
        switch self {
        case .ready: return "checkmark.circle.fill"
        case .printing: return "printer.dotmatrix.filled.and.paper"
        case .sleeping: return "moon.zzz.fill"
        case .paperOut: return "doc.badge.ellipsis"
        case .paperJam: return "exclamationmark.triangle.fill"
        case .coverOpen: return "rectangle.topthird.inset.filled"
        case .offline: return "wifi.slash"
        case .unknown: return "questionmark.circle"
        }
    }

    public var tintColor: Color {
        switch self {
        case .ready: return .green
        case .printing: return .blue
        case .sleeping: return .indigo
        case .paperOut, .paperJam, .coverOpen: return .orange
        case .offline: return .red
        case .unknown: return .secondary
        }
    }
}

public struct PrinterStatusSnapshot: Codable, Sendable, Hashable {
    public let state: PrinterOperationalState
    public let stateMessage: String
    public let detectedModel: String?
    public let inkLevels: [InkTankLevel]
    public let source: String
    public let updatedAt: Date
    public let isVisualTankOnly: Bool

    public init(
        state: PrinterOperationalState,
        stateMessage: String,
        detectedModel: String? = nil,
        inkLevels: [InkTankLevel],
        source: String,
        updatedAt: Date = Date(),
        isVisualTankOnly: Bool = false
    ) {
        self.state = state
        self.stateMessage = stateMessage
        self.detectedModel = detectedModel
        self.inkLevels = inkLevels
        self.source = source
        self.updatedAt = updatedAt
        self.isVisualTankOnly = isVisualTankOnly
    }

    public static func defaultUnknownTanks() -> [InkTankLevel] {
        InkColorType.allCases.map { InkTankLevel(color: $0, level: nil) }
    }
}

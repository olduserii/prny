import Foundation

public enum PrintJobStatus: String, Codable, Sendable, Hashable {
    case preparing
    case sending
    case completed
    case failed
    case cancelled

    public var displayName: String {
        switch self {
        case .preparing: return "Подготовка"
        case .sending: return "Отправка"
        case .completed: return "Напечатано"
        case .failed: return "Ошибка"
        case .cancelled: return "Отменено"
        }
    }

    public var symbolName: String {
        switch self {
        case .preparing: return "gearshape.2"
        case .sending: return "arrow.up.circle.fill"
        case .completed: return "checkmark.circle.fill"
        case .failed: return "xmark.octagon.fill"
        case .cancelled: return "stop.circle.fill"
        }
    }
}

public enum PrintSourceKind: String, Codable, Sendable, Hashable {
    case photo
    case collage
    case pdf
    case scan
    case text

    public var displayName: String {
        switch self {
        case .photo: return "Фото"
        case .collage: return "Коллаж"
        case .pdf: return "PDF"
        case .scan: return "Скан"
        case .text: return "Текст"
        }
    }

    public var symbolName: String {
        switch self {
        case .photo: return "photo"
        case .collage: return "square.grid.2x2"
        case .pdf: return "doc.richtext"
        case .scan: return "doc.viewfinder"
        case .text: return "doc.plaintext"
        }
    }
}

public struct PrintJobRecord: Identifiable, Codable, Sendable, Hashable {
    public let id: UUID
    public let title: String
    public let sourceKind: PrintSourceKind
    public let printerName: String
    public let printerIP: String
    public let pageCount: Int
    public let copies: Int
    public let paperSize: PaperSize
    public let colorMode: ColorMode
    public let protocolUsed: String
    public let status: PrintJobStatus
    public let errorMessage: String?
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        title: String,
        sourceKind: PrintSourceKind,
        printerName: String,
        printerIP: String,
        pageCount: Int,
        copies: Int,
        paperSize: PaperSize,
        colorMode: ColorMode,
        protocolUsed: String,
        status: PrintJobStatus,
        errorMessage: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.sourceKind = sourceKind
        self.printerName = printerName
        self.printerIP = printerIP
        self.pageCount = pageCount
        self.copies = copies
        self.paperSize = paperSize
        self.colorMode = colorMode
        self.protocolUsed = protocolUsed
        self.status = status
        self.errorMessage = errorMessage
        self.createdAt = createdAt
    }
}

public struct ActivePrintProgress: Sendable, Equatable {
    public let jobID: UUID
    public let title: String
    public let phase: String
    public let protocolLabel: String
    public let progress: Double
    public let bytesSent: Int64
    public let totalBytes: Int64
    public let currentPage: Int
    public let totalPages: Int

    public init(
        jobID: UUID,
        title: String,
        phase: String,
        protocolLabel: String,
        progress: Double,
        bytesSent: Int64,
        totalBytes: Int64,
        currentPage: Int,
        totalPages: Int
    ) {
        self.jobID = jobID
        self.title = title
        self.phase = phase
        self.protocolLabel = protocolLabel
        self.progress = min(1.0, max(0.0, progress))
        self.bytesSent = bytesSent
        self.totalBytes = totalBytes
        self.currentPage = currentPage
        self.totalPages = totalPages
    }

    public var percentageText: String {
        "\(Int((progress * 100.0).rounded()))%"
    }

    public var formattedBytes: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowedUnits = [.useKB, .useMB]
        if totalBytes > 0 {
            return "\(formatter.string(fromByteCount: bytesSent)) / \(formatter.string(fromByteCount: totalBytes))"
        }
        return formatter.string(fromByteCount: bytesSent)
    }
}

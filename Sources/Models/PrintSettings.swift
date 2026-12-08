import CoreGraphics
import Foundation

public enum PaperSize: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case a4
    case photo4x6
    case photo5x7
    case a5
    case a6
    case letter
    case legal

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .a4: return "A4 (210×297 мм)"
        case .photo4x6: return "10×15 см (4×6\")"
        case .photo5x7: return "13×18 см (5×7\")"
        case .a5: return "A5 (148×210 мм)"
        case .a6: return "A6 (105×148 мм)"
        case .letter: return "Letter (216×279 мм)"
        case .legal: return "Legal (216×356 мм)"
        }
    }

    public var shortName: String {
        switch self {
        case .a4: return "A4"
        case .photo4x6: return "10×15"
        case .photo5x7: return "13×18"
        case .a5: return "A5"
        case .a6: return "A6"
        case .letter: return "Letter"
        case .legal: return "Legal"
        }
    }

    /// Physical portrait dimensions in millimeters.
    public var dimensionsMM: CGSize {
        switch self {
        case .a4: return CGSize(width: 210.0, height: 297.0)
        case .photo4x6: return CGSize(width: 101.6, height: 152.4)
        case .photo5x7: return CGSize(width: 127.0, height: 177.8)
        case .a5: return CGSize(width: 148.0, height: 210.0)
        case .a6: return CGSize(width: 105.0, height: 148.0)
        case .letter: return CGSize(width: 215.9, height: 279.4)
        case .legal: return CGSize(width: 215.9, height: 355.6)
        }
    }

    /// Standard PWG / IPP media keyword.
    public var ippMediaKeyword: String {
        switch self {
        case .a4: return "iso_a4_210x297mm"
        case .photo4x6: return "na_index-4x6_4x6in"
        case .photo5x7: return "na_5x7_5x7in"
        case .a5: return "iso_a5_148x210mm"
        case .a6: return "iso_a6_105x148mm"
        case .letter: return "na_letter_8.5x11in"
        case .legal: return "na_legal_8.5x14in"
        }
    }

    /// Epson ESC/P-R media size ID byte.
    public var escprMediaSizeID: UInt8 {
        switch self {
        case .a4: return 0x00
        case .photo4x6: return 0x04
        case .photo5x7: return 0x05
        case .a5: return 0x0A
        case .a6: return 0x0B
        case .letter: return 0x01
        case .legal: return 0x02
        }
    }

    public var nativeBorderlessSupportedOnL3250: Bool {
        switch self {
        case .photo4x6, .a6:
            return true
        default:
            return false
        }
    }

    public func pixelSize(dpi: CGFloat, landscape: Bool) -> CGSize {
        let mmPerInch: CGFloat = 25.4
        let rawW = (dimensionsMM.width / mmPerInch) * dpi
        let rawH = (dimensionsMM.height / mmPerInch) * dpi
        if landscape {
            return CGSize(width: round(rawH), height: round(rawW))
        }
        return CGSize(width: round(rawW), height: round(rawH))
    }
}

public enum MediaType: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case plain
    case matte
    case glossy
    case semiGloss
    case envelope

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .plain: return "Обычная бумага"
        case .matte: return "Матовая Epson"
        case .glossy: return "Глянцевая фотобумага"
        case .semiGloss: return "Полуглянцевая"
        case .envelope: return "Конверты"
        }
    }

    public var ippMediaTypeKeyword: String {
        switch self {
        case .plain: return "stationery"
        case .matte: return "stationery-coated"
        case .glossy: return "photographic-glossy"
        case .semiGloss: return "photographic-semi-gloss"
        case .envelope: return "envelope"
        }
    }

    /// Official Epson ESC/P-R MTID values.
    public var escprMediaTypeID: UInt8 {
        switch self {
        case .plain: return 0      // PLAIN
        case .matte: return 5      // MATTE
        case .glossy: return 11    // PGPHOTO (Premium Glossy)
        case .semiGloss: return 12 // PSPHOTO (Premium Semigloss)
        case .envelope: return 25  // ENVELOPE
        }
    }
}

public enum PrintQuality: Int, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case draft = 3
    case normal = 4
    case high = 5

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .draft: return "Черновик (быстро)"
        case .normal: return "Стандартное"
        case .high: return "Высокое (фото)"
        }
    }

    public var shortName: String {
        switch self {
        case .draft: return "Черновик"
        case .normal: return "Стандарт"
        case .high: return "Высокое"
        }
    }

    public var targetDPI: CGFloat {
        switch self {
        case .draft: return 200
        case .normal: return 300
        case .high: return 360
        }
    }

    public var jpegCompressionQuality: CGFloat {
        switch self {
        case .draft: return 0.78
        case .normal: return 0.88
        case .high: return 0.95
        }
    }

    public var escprQualityID: UInt8 {
        switch self {
        case .draft: return 0x00
        case .normal: return 0x01
        case .high: return 0x02
        }
    }
}

public enum ColorMode: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case color
    case monochrome

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .color: return "Цветная"
        case .monochrome: return "Чёрно-белая"
        }
    }

    public var shortName: String {
        switch self {
        case .color: return "Цвет"
        case .monochrome: return "Ч/Б"
        }
    }

    public var ippKeyword: String {
        switch self {
        case .color: return "color"
        case .monochrome: return "monochrome"
        }
    }

    public var escprColorModeID: UInt8 {
        switch self {
        case .color: return 0x00
        case .monochrome: return 0x01
        }
    }
}

public enum ScalingMode: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case fit
    case fill
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fit: return "Вписать"
        case .fill: return "Заполнить"
        case .custom: return "Масштаб"
        }
    }
}

public enum PageOrientation: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case auto
    case portrait
    case landscape

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Авто"
        case .portrait: return "Книжная"
        case .landscape: return "Альбомная"
        }
    }

    public var ippOrientationEnum: Int32 {
        switch self {
        case .auto, .portrait: return 3
        case .landscape: return 4
        }
    }
}

public enum PageRangeMode: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case all
    case range
    case oddOnly
    case evenOnly

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: return "Все страницы"
        case .range: return "Диапазон"
        case .oddOnly: return "Только нечётные (1, 3, 5…)"
        case .evenOnly: return "Только чётные (2, 4, 6…)"
        }
    }
}

public enum PhotosPerSheet: Int, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case one = 1
    case two = 2
    case four = 4

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .one: return "1 на лист"
        case .two: return "2 на лист"
        case .four: return "4 на лист"
        }
    }
}

public struct PrintSettings: Codable, Sendable, Equatable, Hashable {
    public var paperSize: PaperSize = .a4
    public var mediaType: MediaType = .plain
    public var quality: PrintQuality = .normal
    public var colorMode: ColorMode = .color
    public var borderless: Bool = false
    public var scalingMode: ScalingMode = .fit
    public var customScale: Double = 1.0 // 0.5 ... 2.0
    public var orientation: PageOrientation = .auto
    public var copies: Int = 1
    public var pageRangeMode: PageRangeMode = .all
    public var rangeStart: Int = 1
    public var rangeEnd: Int = 1
    public var photosPerSheet: PhotosPerSheet = .one
    public var transportProtocol: ConnectionProtocol = .auto

    public init() {}

    /// Returns 0-based page indices matching the current page range selection.
    public func resolvedPageIndices(totalPages: Int) -> [Int] {
        guard totalPages > 0 else { return [] }
        switch pageRangeMode {
        case .all:
            return Array(0..<totalPages)
        case .range:
            let clampedStart = max(1, min(rangeStart, totalPages))
            let clampedEnd = max(clampedStart, min(rangeEnd, totalPages))
            return Array((clampedStart - 1)..<clampedEnd)
        case .oddOnly:
            return (0..<totalPages).filter { ($0 + 1) % 2 == 1 }
        case .evenOnly:
            let evens = (0..<totalPages).filter { ($0 + 1) % 2 == 0 }
            return evens.isEmpty ? [0] : evens
        }
    }

    public func isLandscape(forContentSize contentSize: CGSize?) -> Bool {
        switch orientation {
        case .portrait:
            return false
        case .landscape:
            return true
        case .auto:
            guard let contentSize, contentSize.width > 0, contentSize.height > 0 else {
                return false
            }
            return contentSize.width > contentSize.height * 1.08
        }
    }
}

import CoreGraphics
import CoreImage
import CoreText
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

public struct RenderedPage: Sendable {
    public let pageIndex: Int
    public let jpegData: Data
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let isLandscape: Bool
}

/// Pure Sendable print input representation — safe across all Swift 6 concurrency domains.
public enum PrintRenderInput: Sendable {
    case imageData([Data])
    case pdfFile(URL)
    case plainText(String)
}

public enum PrintRenderError: LocalizedError, Sendable {
    case emptyInput
    case invalidPDF
    case encodingFailed

    public var errorDescription: String? {
        switch self {
        case .emptyInput:
            return "Нет содержимого для печати."
        case .invalidPDF:
            return "Не удалось открыть PDF-документ."
        case .encodingFailed:
            return "Не удалось подготовить растровое изображение страницы."
        }
    }
}

private final class SendableCIContext: @unchecked Sendable {
    static let shared = SendableCIContext()
    let context = CIContext(options: [.useSoftwareRenderer: false])
}

/// Thread-safe, pure CoreGraphics/ImageIO/CoreText/PDFKit renderer for Epson EcoTank L3250.
/// Zero UIKit/@MainActor dependencies so background Task.detached rendering is 100% Swift 6 compliant.
public struct PrintRenderer: Sendable {
    public init() {}

    /// Computes total printable sheet count for the given input and settings.
    public func totalSheetCount(for input: PrintRenderInput, settings: PrintSettings) -> Int {
        switch input {
        case .imageData(let dataList):
            guard !dataList.isEmpty else { return 0 }
            let perSheet = max(1, settings.photosPerSheet.rawValue)
            return Int(ceil(Double(dataList.count) / Double(perSheet)))
        case .pdfFile(let url):
            guard let doc = PDFDocument(url: url) else { return 0 }
            return doc.pageCount
        case .plainText(let text):
            let pages = paginatePlainText(text, paperSize: settings.paperSize, landscape: settings.orientation == .landscape)
            return max(1, pages.count)
        }
    }

    /// Renders a lightweight WYSIWYG preview JPEG (`Data`, Sendable) for instant canvas updates.
    public func renderPreviewSheetData(
        input: PrintRenderInput,
        sheetIndex: Int,
        settings: PrintSettings
    ) -> Data? {
        let previewDPI: CGFloat = 110.0
        guard let cgImage = renderSheetCGImage(
            input: input,
            sheetIndex: sheetIndex,
            settings: settings,
            dpi: previewDPI
        ) else {
            return nil
        }
        return encodeJPEG(cgImage: cgImage, quality: 0.82)
    }

    /// Renders all selected pages at full target print DPI (up to 360 DPI) as JPEG payloads ready for IPP or ESC/P-R.
    public func renderPrintPages(
        input: PrintRenderInput,
        settings: PrintSettings,
        onPageRendered: (@Sendable (Int, Int) -> Void)? = nil
    ) throws -> [RenderedPage] {
        let totalSheets = totalSheetCount(for: input, settings: settings)
        guard totalSheets > 0 else {
            throw PrintRenderError.emptyInput
        }

        let targetIndices: [Int]
        switch input {
        case .pdfFile, .plainText:
            targetIndices = settings.resolvedPageIndices(totalPages: totalSheets)
        case .imageData:
            targetIndices = Array(0..<totalSheets)
        }

        guard !targetIndices.isEmpty else {
            throw PrintRenderError.emptyInput
        }

        // Keep memory footprint safe on multi-page jobs while preserving crisp 300/360 DPI.
        let dpi: CGFloat = targetIndices.count > 12 ? min(settings.quality.targetDPI, 260) : settings.quality.targetDPI
        var rendered: [RenderedPage] = []
        rendered.reserveCapacity(targetIndices.count)

        for (step, sheetIdx) in targetIndices.enumerated() {
            try Task.checkCancellation()

            guard let cgImage = renderSheetCGImage(
                input: input,
                sheetIndex: sheetIdx,
                settings: settings,
                dpi: dpi
            ) else {
                throw PrintRenderError.encodingFailed
            }

            guard let jpegData = encodeJPEG(cgImage: cgImage, quality: settings.quality.jpegCompressionQuality) else {
                throw PrintRenderError.encodingFailed
            }

            let pixelW = cgImage.width
            let pixelH = cgImage.height
            let isLandscape = pixelW > pixelH

            rendered.append(
                RenderedPage(
                    pageIndex: sheetIdx,
                    jpegData: jpegData,
                    pixelWidth: pixelW,
                    pixelHeight: pixelH,
                    isLandscape: isLandscape
                )
            )
            onPageRendered?(step + 1, targetIndices.count)
        }

        return rendered
    }

    // MARK: - Core Sheet Composition (Pure CoreGraphics)

    private func renderSheetCGImage(
        input: PrintRenderInput,
        sheetIndex: Int,
        settings: PrintSettings,
        dpi: CGFloat
    ) -> CGImage? {
        switch input {
        case .imageData(let dataList):
            return renderImagesSheet(imageDataList: dataList, sheetIndex: sheetIndex, settings: settings, dpi: dpi)
        case .pdfFile(let url):
            return renderPDFSheet(url: url, pageIndex: sheetIndex, settings: settings, dpi: dpi)
        case .plainText(let text):
            return renderTextSheet(text: text, pageIndex: sheetIndex, settings: settings, dpi: dpi)
        }
    }

    private func renderImagesSheet(
        imageDataList: [Data],
        sheetIndex: Int,
        settings: PrintSettings,
        dpi: CGFloat
    ) -> CGImage? {
        guard !imageDataList.isEmpty else { return nil }
        let perSheet = max(1, settings.photosPerSheet.rawValue)
        let start = sheetIndex * perSheet
        guard start < imageDataList.count else { return nil }
        let end = min(imageDataList.count, start + perSheet)
        let sliceData = Array(imageDataList[start..<end])

        let maxLongEdge = Int(ceil(max(
            settings.paperSize.pixelSize(dpi: dpi, landscape: false).height,
            settings.paperSize.pixelSize(dpi: dpi, landscape: true).width
        )))

        let decodedPhotos: [CGImage] = sliceData.compactMap { data in
            decodeOrientedCGImage(from: data, maxPixelSize: max(1200, maxLongEdge))
        }
        guard !decodedPhotos.isEmpty else { return nil }

        let referenceSize: CGSize? = perSheet == 1
            ? CGSize(width: decodedPhotos[0].width, height: decodedPhotos[0].height)
            : nil
        let landscape = settings.isLandscape(forContentSize: referenceSize)
        let canvasSize = settings.paperSize.pixelSize(dpi: dpi, landscape: landscape)
        let marginPx: CGFloat = settings.borderless ? 0 : round((4.0 / 25.4) * dpi)
        let printableRect = CGRect(origin: .zero, size: canvasSize).insetBy(dx: marginPx, dy: marginPx)

        guard let cg = makeWhiteBitmapContext(size: canvasSize) else { return nil }
        cg.interpolationQuality = .high

        let gap: CGFloat = settings.borderless ? 0 : round((3.0 / 25.4) * dpi)
        let slots = collageSlots(for: perSheet, in: printableRect, gap: gap)

        for (index, photo) in decodedPhotos.enumerated() where index < slots.count {
            let slotRect = slots[index]
            cg.saveGState()
            cg.clip(to: slotRect)

            let photoSize = CGSize(width: photo.width, height: photo.height)
            let drawRect = computeDrawRect(
                contentSize: photoSize,
                in: slotRect,
                scalingMode: settings.scalingMode,
                customScale: settings.customScale
            )
            cg.draw(photo, in: drawRect)
            cg.restoreGState()
        }

        guard let composed = cg.makeImage() else { return nil }
        return settings.colorMode == .monochrome ? convertToGrayscale(composed) : composed
    }

    private func renderPDFSheet(
        url: URL,
        pageIndex: Int,
        settings: PrintSettings,
        dpi: CGFloat
    ) -> CGImage? {
        guard let document = PDFDocument(url: url),
              pageIndex >= 0,
              pageIndex < document.pageCount,
              let pdfPage = document.page(at: pageIndex) else {
            return nil
        }

        let mediaBox = pdfPage.bounds(for: .mediaBox)
        let rotation = pdfPage.rotation % 360
        let rotatedSize: CGSize = (rotation == 90 || rotation == 270)
            ? CGSize(width: mediaBox.height, height: mediaBox.width)
            : mediaBox.size

        let landscape = settings.isLandscape(forContentSize: rotatedSize)
        let canvasSize = settings.paperSize.pixelSize(dpi: dpi, landscape: landscape)
        let marginPx: CGFloat = settings.borderless ? 0 : round((3.5 / 25.4) * dpi)
        let printableRect = CGRect(origin: .zero, size: canvasSize).insetBy(dx: marginPx, dy: marginPx)

        let drawRect = computeDrawRect(
            contentSize: rotatedSize,
            in: printableRect,
            scalingMode: settings.scalingMode,
            customScale: settings.customScale
        )

        guard let cg = makeWhiteBitmapContext(size: canvasSize) else { return nil }
        cg.interpolationQuality = .high

        cg.saveGState()
        cg.clip(to: printableRect)
        cg.translateBy(x: drawRect.minX, y: drawRect.minY)
        cg.scaleBy(
            x: drawRect.width / max(1, rotatedSize.width),
            y: drawRect.height / max(1, rotatedSize.height)
        )
        cg.concatenate(pdfPage.transform(for: .mediaBox))
        pdfPage.draw(with: .mediaBox, to: cg)
        cg.restoreGState()

        guard let composed = cg.makeImage() else { return nil }
        return settings.colorMode == .monochrome ? convertToGrayscale(composed) : composed
    }

    private func renderTextSheet(
        text: String,
        pageIndex: Int,
        settings: PrintSettings,
        dpi: CGFloat
    ) -> CGImage? {
        let landscape = settings.orientation == .landscape
        let pages = paginatePlainText(text, paperSize: settings.paperSize, landscape: landscape)
        guard !pages.isEmpty else { return nil }
        let safeIndex = min(max(0, pageIndex), pages.count - 1)
        let pageText = pages[safeIndex]

        let canvasSize = settings.paperSize.pixelSize(dpi: dpi, landscape: landscape)
        let marginPx = round((14.0 / 25.4) * dpi)
        let textRect = CGRect(origin: .zero, size: canvasSize).insetBy(dx: marginPx, dy: marginPx)
        let fontSize = max(10, round((11.5 / 72.0) * dpi * CGFloat(settings.scalingMode == .custom ? settings.customScale : 1.0)))

        guard let cg = makeWhiteBitmapContext(size: canvasSize) else { return nil }

        let font = CTFontCreateWithName("HelveticaNeue" as CFString, fontSize, nil)
        let blackColor = CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [0, 0, 0, 1])

        var lineSpacing = fontSize * 0.25
        let paragraphStyle: CTParagraphStyle = withUnsafePointer(to: &lineSpacing) { ptr in
            var setting = CTParagraphStyleSetting(
                spec: .lineSpacingAdjustment,
                valueSize: MemoryLayout<CGFloat>.size,
                value: ptr
            )
            return CTParagraphStyleCreate(&setting, 1)
        }

        var attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraphStyle
        ]
        if let blackColor {
            attributes[NSAttributedString.Key(kCTForegroundColorAttributeName as String)] = blackColor
        }

        let attributed = NSAttributedString(string: pageText, attributes: attributes)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed as CFAttributedString)
        let path = CGPath(rect: textRect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)

        cg.textMatrix = .identity
        CTFrameDraw(frame, cg)

        guard let composed = cg.makeImage() else { return nil }
        return settings.colorMode == .monochrome ? convertToGrayscale(composed) : composed
    }

    // MARK: - CoreGraphics / ImageIO Helpers

    private func makeWhiteBitmapContext(size: CGSize) -> CGContext? {
        let width = max(1, Int(size.width.rounded()))
        let height = max(1, Int(size.height.rounded()))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.noneSkipLast.rawValue

        guard let cg = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        cg.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        cg.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return cg
    }

    private func decodeOrientedCGImage(from data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
            return thumb
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private func encodeJPEG(cgImage: CGImage, quality: CGFloat) -> Data? {
        guard let mutableData = CFDataCreateMutable(kCFAllocatorDefault, 0),
              let destination = CGImageDestinationCreateWithData(
                  mutableData,
                  UTType.jpeg.identifier as CFString,
                  1,
                  nil
              ) else {
            return nil
        }

        let options: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: min(1.0, max(0.1, quality))
        ]
        CGImageDestinationAddImage(destination, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return nil
        }
        return mutableData as Data
    }

    // MARK: - Layout & Color Helpers

    /// Computes collage slot rects in CoreGraphics bottom-left coordinates (top-to-bottom reading order).
    private func collageSlots(for count: Int, in rect: CGRect, gap: CGFloat) -> [CGRect] {
        switch count {
        case 2:
            if rect.width >= rect.height {
                let slotW = (rect.width - gap) / 2.0
                return [
                    CGRect(x: rect.minX, y: rect.minY, width: slotW, height: rect.height),
                    CGRect(x: rect.minX + slotW + gap, y: rect.minY, width: slotW, height: rect.height)
                ]
            } else {
                let slotH = (rect.height - gap) / 2.0
                return [
                    CGRect(x: rect.minX, y: rect.minY + slotH + gap, width: rect.width, height: slotH),
                    CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: slotH)
                ]
            }
        case 4:
            let slotW = (rect.width - gap) / 2.0
            let slotH = (rect.height - gap) / 2.0
            return [
                CGRect(x: rect.minX, y: rect.minY + slotH + gap, width: slotW, height: slotH),
                CGRect(x: rect.minX + slotW + gap, y: rect.minY + slotH + gap, width: slotW, height: slotH),
                CGRect(x: rect.minX, y: rect.minY, width: slotW, height: slotH),
                CGRect(x: rect.minX + slotW + gap, y: rect.minY, width: slotW, height: slotH)
            ]
        default:
            return [rect]
        }
    }

    private func computeDrawRect(
        contentSize: CGSize,
        in targetRect: CGRect,
        scalingMode: ScalingMode,
        customScale: Double
    ) -> CGRect {
        guard contentSize.width > 0, contentSize.height > 0 else {
            return targetRect
        }

        let widthRatio = targetRect.width / contentSize.width
        let heightRatio = targetRect.height / contentSize.height

        let scaleFactor: CGFloat
        switch scalingMode {
        case .fit:
            scaleFactor = min(widthRatio, heightRatio)
        case .fill:
            scaleFactor = max(widthRatio, heightRatio)
        case .custom:
            let fitScale = min(widthRatio, heightRatio)
            scaleFactor = fitScale * CGFloat(max(0.5, min(2.0, customScale)))
        }

        let drawW = contentSize.width * scaleFactor
        let drawH = contentSize.height * scaleFactor
        let drawX = targetRect.midX - (drawW / 2.0)
        let drawY = targetRect.midY - (drawH / 2.0)
        return CGRect(x: drawX, y: drawY, width: drawW, height: drawH)
    }

    private func convertToGrayscale(_ cgImage: CGImage) -> CGImage {
        let ciInput = CIImage(cgImage: cgImage)
        guard let filter = CIFilter(name: "CIColorControls") else {
            return cgImage
        }
        filter.setValue(ciInput, forKey: kCIInputImageKey)
        filter.setValue(0.0, forKey: kCIInputSaturationKey)
        filter.setValue(1.04, forKey: kCIInputContrastKey)

        guard let output = filter.outputImage,
              let grayCG = SendableCIContext.shared.context.createCGImage(output, from: output.extent) else {
            return cgImage
        }
        return grayCG
    }

    private func paginatePlainText(_ text: String, paperSize: PaperSize, landscape: Bool) -> [String] {
        let charsPerPage = paperSize == .a4 || paperSize == .letter ? (landscape ? 2400 : 2800) : 1200
        let cleaned = text.isEmpty ? " " : text
        var pages: [String] = []
        var startIndex = cleaned.startIndex

        while startIndex < cleaned.endIndex {
            let endIndex = cleaned.index(startIndex, offsetBy: charsPerPage, limitedBy: cleaned.endIndex) ?? cleaned.endIndex
            pages.append(String(cleaned[startIndex..<endIndex]))
            startIndex = endIndex
        }
        return pages
    }
}

import CoreImage
import Foundation
import PDFKit
import UIKit

public struct RenderedPage: Sendable {
    public let pageIndex: Int
    public let jpegData: Data
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let isLandscape: Bool
}

public enum PrintRenderInput: Sendable {
    case images([UIImage])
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

/// Renders photos, collages (1/2/4 per sheet), multi-page PDFs, and text at exact target DPI for Epson L3250.
public struct PrintRenderer: Sendable {
    public init() {}

    /// Computes total printable sheet count for the given input and settings.
    public func totalSheetCount(for input: PrintRenderInput, settings: PrintSettings) -> Int {
        switch input {
        case .images(let images):
            guard !images.isEmpty else { return 0 }
            let perSheet = max(1, settings.photosPerSheet.rawValue)
            return Int(ceil(Double(images.count) / Double(perSheet)))
        case .pdfFile(let url):
            guard let doc = PDFDocument(url: url) else { return 0 }
            return doc.pageCount
        case .plainText(let text):
            let pages = paginatePlainText(text, paperSize: settings.paperSize, landscape: settings.orientation == .landscape)
            return max(1, pages.count)
        }
    }

    /// Renders a single lightweight WYSIWYG preview UIImage (~960px long edge) for instant canvas updates.
    public func renderPreviewSheet(
        input: PrintRenderInput,
        sheetIndex: Int,
        settings: PrintSettings
    ) -> UIImage? {
        let previewDPI: CGFloat = 110.0
        guard let image = renderSheetImage(
            input: input,
            sheetIndex: sheetIndex,
            settings: settings,
            dpi: previewDPI
        ) else {
            return nil
        }
        return image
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
        case .images:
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

            guard let sheetImage = renderSheetImage(
                input: input,
                sheetIndex: sheetIdx,
                settings: settings,
                dpi: dpi
            ) else {
                throw PrintRenderError.encodingFailed
            }

            guard let jpegData = sheetImage.jpegData(compressionQuality: settings.quality.jpegCompressionQuality) else {
                throw PrintRenderError.encodingFailed
            }

            let pixelW = Int((sheetImage.size.width * sheetImage.scale).rounded())
            let pixelH = Int((sheetImage.size.height * sheetImage.scale).rounded())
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

    // MARK: - Core Sheet Composition

    private func renderSheetImage(
        input: PrintRenderInput,
        sheetIndex: Int,
        settings: PrintSettings,
        dpi: CGFloat
    ) -> UIImage? {
        switch input {
        case .images(let images):
            return renderImagesSheet(images: images, sheetIndex: sheetIndex, settings: settings, dpi: dpi)
        case .pdfFile(let url):
            return renderPDFSheet(url: url, pageIndex: sheetIndex, settings: settings, dpi: dpi)
        case .plainText(let text):
            return renderTextSheet(text: text, pageIndex: sheetIndex, settings: settings, dpi: dpi)
        }
    }

    private func renderImagesSheet(
        images: [UIImage],
        sheetIndex: Int,
        settings: PrintSettings,
        dpi: CGFloat
    ) -> UIImage? {
        guard !images.isEmpty else { return nil }
        let perSheet = max(1, settings.photosPerSheet.rawValue)
        let start = sheetIndex * perSheet
        guard start < images.count else { return nil }
        let end = min(images.count, start + perSheet)
        let slice = Array(images[start..<end])

        let referenceSize = perSheet == 1 ? slice.first?.size : nil
        let landscape = settings.isLandscape(forContentSize: referenceSize)
        let canvasSize = settings.paperSize.pixelSize(dpi: dpi, landscape: landscape)
        let marginPx: CGFloat = settings.borderless ? 0 : round((4.0 / 25.4) * dpi)
        let printableRect = CGRect(origin: .zero, size: canvasSize).insetBy(dx: marginPx, dy: marginPx)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)

        let composed = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: canvasSize))

            let slots = collageSlots(for: perSheet, in: printableRect, gap: settings.borderless ? 0 : round((3.0 / 25.4) * dpi))

            for (index, photo) in slice.enumerated() where index < slots.count {
                let slotRect = slots[index]
                ctx.cgContext.saveGState()
                ctx.cgContext.clip(to: slotRect)

                let drawRect = computeDrawRect(
                    contentSize: photo.size,
                    in: slotRect,
                    scalingMode: settings.scalingMode,
                    customScale: settings.customScale
                )
                photo.draw(in: drawRect)
                ctx.cgContext.restoreGState()
            }
        }

        return settings.colorMode == .monochrome ? convertToGrayscale(composed) : composed
    }

    private func renderPDFSheet(
        url: URL,
        pageIndex: Int,
        settings: PrintSettings,
        dpi: CGFloat
    ) -> UIImage? {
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

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)

        let composed = renderer.image { ctx in
            let cg = ctx.cgContext
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: canvasSize))

            cg.saveGState()
            cg.clip(to: printableRect)

            // Flip UIKit coordinate system to PDF CoreGraphics bottom-left coordinates.
            cg.translateBy(x: drawRect.minX, y: drawRect.maxY)
            cg.scaleBy(x: drawRect.width / max(1, rotatedSize.width), y: -(drawRect.height / max(1, rotatedSize.height)))

            // Apply page transform matching PDF mediaBox & rotation.
            let pageTransform = pdfPage.transform(for: .mediaBox)
            cg.concatenate(pageTransform)
            pdfPage.draw(with: .mediaBox, to: cg)
            cg.restoreGState()
        }

        return settings.colorMode == .monochrome ? convertToGrayscale(composed) : composed
    }

    private func renderTextSheet(
        text: String,
        pageIndex: Int,
        settings: PrintSettings,
        dpi: CGFloat
    ) -> UIImage? {
        let landscape = settings.orientation == .landscape
        let pages = paginatePlainText(text, paperSize: settings.paperSize, landscape: landscape)
        guard !pages.isEmpty else { return nil }
        let safeIndex = min(max(0, pageIndex), pages.count - 1)
        let pageText = pages[safeIndex]

        let canvasSize = settings.paperSize.pixelSize(dpi: dpi, landscape: landscape)
        let marginPx = round((14.0 / 25.4) * dpi)
        let textRect = CGRect(origin: .zero, size: canvasSize).insetBy(dx: marginPx, dy: marginPx)
        let fontSize = round((11.5 / 72.0) * dpi * CGFloat(settings.scalingMode == .custom ? settings.customScale : 1.0))

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: canvasSize, format: format)

        let composed = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: canvasSize))

            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = fontSize * 0.25

            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: max(10, fontSize)),
                .foregroundColor: UIColor.black,
                .paragraphStyle: paragraph
            ]
            NSString(string: pageText).draw(in: textRect, withAttributes: attributes)
        }

        return settings.colorMode == .monochrome ? convertToGrayscale(composed) : composed
    }

    // MARK: - Layout & Color Helpers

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
                    CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: slotH),
                    CGRect(x: rect.minX, y: rect.minY + slotH + gap, width: rect.width, height: slotH)
                ]
            }
        case 4:
            let slotW = (rect.width - gap) / 2.0
            let slotH = (rect.height - gap) / 2.0
            return [
                CGRect(x: rect.minX, y: rect.minY, width: slotW, height: slotH),
                CGRect(x: rect.minX + slotW + gap, y: rect.minY, width: slotW, height: slotH),
                CGRect(x: rect.minX, y: rect.minY + slotH + gap, width: slotW, height: slotH),
                CGRect(x: rect.minX + slotW + gap, y: rect.minY + slotH + gap, width: slotW, height: slotH)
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

    private func convertToGrayscale(_ image: UIImage) -> UIImage {
        guard let ciInput = CIImage(image: image),
              let filter = CIFilter(name: "CIColorControls") else {
            return image
        }
        filter.setValue(ciInput, forKey: kCIInputImageKey)
        filter.setValue(0.0, forKey: kCIInputSaturationKey)
        filter.setValue(1.04, forKey: kCIInputContrastKey)

        guard let output = filter.outputImage,
              let cgImage = SendableCIContext.shared.context.createCGImage(output, from: output.extent) else {
            return image
        }
        return UIImage(cgImage: cgImage, scale: image.scale, orientation: .up)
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

import Foundation
import Observation
import PDFKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

private struct UncheckedSendableBox<Value>: @unchecked Sendable {
    let value: Value
}

@Observable
@MainActor
public final class PrintComposerViewModel {
    // MARK: - Loaded Document State

    public var sourceKind: PrintSourceKind = .photo
    public var sourceTitle: String = ""
    public var images: [UIImage] = []
    public var imageDataList: [Data] = []
    public var pdfURL: URL?
    public var pdfPageCount: Int = 0
    public var plainText: String?

    // MARK: - Print Configuration & Preview State

    public var settings: PrintSettings = PrintSettings()
    public var currentPreviewSheetIndex: Int = 0
    public var previewImage: UIImage?
    public var isRenderingPreview: Bool = false

    // MARK: - Execution State

    public var isPrinting: Bool = false
    public var printErrorMessage: String?
    public var printSuccessMessage: String?
    public var importErrorMessage: String?

    // MARK: - Services

    @ObservationIgnored
    private let renderer = PrintRenderer()
    @ObservationIgnored
    private let ippClient = IPPClient()
    @ObservationIgnored
    private let escprEngine = ESCPREngine()
    @ObservationIgnored
    private var previewTask: Task<Void, Never>?
    @ObservationIgnored
    private var printTask: Task<Void, Never>?

    public init() {}

    // MARK: - Computed Properties

    public var hasContent: Bool {
        !imageDataList.isEmpty || pdfURL != nil || (plainText != nil && !(plainText?.isEmpty ?? true))
    }

    public var currentRenderInput: PrintRenderInput? {
        if let pdfURL {
            return .pdfFile(pdfURL)
        }
        if !imageDataList.isEmpty {
            return .imageData(imageDataList)
        }
        if let plainText, !plainText.isEmpty {
            return .plainText(plainText)
        }
        return nil
    }

    public var totalSheetCount: Int {
        guard let input = currentRenderInput else { return 0 }
        return renderer.totalSheetCount(for: input, settings: settings)
    }

    public var effectivePrintPageCount: Int {
        let total = totalSheetCount
        guard total > 0 else { return 0 }
        switch sourceKind {
        case .pdf, .text:
            return settings.resolvedPageIndices(totalPages: total).count
        case .photo, .collage, .scan:
            return total
        }
    }

    public var currentSheetIsLandscape: Bool {
        switch currentRenderInput {
        case .imageData:
            if settings.photosPerSheet == .one, let first = images.first {
                return settings.isLandscape(forContentSize: first.size)
            }
            return settings.orientation == .landscape
        case .pdfFile(let url):
            if let doc = PDFDocument(url: url),
               let page = doc.page(at: min(max(0, currentPreviewSheetIndex), max(0, doc.pageCount - 1))) {
                let bounds = page.bounds(for: .mediaBox)
                let rot = page.rotation % 360
                let size = (rot == 90 || rot == 270)
                    ? CGSize(width: bounds.height, height: bounds.width)
                    : bounds.size
                return settings.isLandscape(forContentSize: size)
            }
            return settings.orientation == .landscape
        case .plainText, .none:
            return settings.orientation == .landscape
        }
    }

    // MARK: - Content Loading Workflows

    public func loadPhotos(_ pickerItems: [PhotosPickerItem]) async {
        guard !pickerItems.isEmpty else { return }
        importErrorMessage = nil

        let itemsBox = UncheckedSendableBox(value: pickerItems)
        let loadedData: [Data] = await Task.detached(priority: .userInitiated) {
            var rawItems: [Data] = []
            rawItems.reserveCapacity(itemsBox.value.count)
            for item in itemsBox.value {
                if let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty {
                    rawItems.append(data)
                }
            }
            return rawItems
        }.value

        var validData: [Data] = []
        var loadedImages: [UIImage] = []
        for data in loadedData {
            if let image = UIImage(data: data) {
                validData.append(data)
                loadedImages.append(image)
            }
        }

        guard !loadedImages.isEmpty else {
            importErrorMessage = "Не удалось загрузить выбранные фотографии."
            return
        }

        clearLoadedContent(keepSettings: true)
        imageDataList = validData
        images = loadedImages
        sourceKind = loadedImages.count > 1 && settings.photosPerSheet != .one ? .collage : .photo
        sourceTitle = loadedImages.count == 1 ? "Фотография" : "Фотографии (\(loadedImages.count) шт.)"
        currentPreviewSheetIndex = 0
        settings.pageRangeMode = .all
        refreshPreview()
    }

    public func loadScannedImageData(_ scannedData: [Data]) {
        guard !scannedData.isEmpty else { return }
        var validData: [Data] = []
        var decodedImages: [UIImage] = []
        for data in scannedData {
            if let image = UIImage(data: data) {
                validData.append(data)
                decodedImages.append(image)
            }
        }
        guard !decodedImages.isEmpty else { return }

        clearLoadedContent(keepSettings: true)
        imageDataList = validData
        images = decodedImages
        sourceKind = .scan
        sourceTitle = decodedImages.count == 1 ? "Скан документа" : "Скан документа (\(decodedImages.count) стр.)"
        settings.photosPerSheet = .one
        settings.pageRangeMode = .all
        currentPreviewSheetIndex = 0
        refreshPreview()
    }

    public func importFile(url: URL) async {
        importErrorMessage = nil
        let didStartAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let localCopyURL = try copyToTemporaryInbox(from: url)
            let ext = localCopyURL.pathExtension.lowercased()
            let utType = UTType(filenameExtension: ext)

            if utType == .pdf || ext == "pdf" {
                guard let pdf = PDFDocument(url: localCopyURL), pdf.pageCount > 0 else {
                    importErrorMessage = "PDF-файл повреждён или защищён паролем."
                    return
                }
                clearLoadedContent(keepSettings: true)
                pdfURL = localCopyURL
                pdfPageCount = pdf.pageCount
                sourceKind = .pdf
                sourceTitle = url.deletingPathExtension().lastPathComponent
                settings.pageRangeMode = .all
                settings.rangeStart = 1
                settings.rangeEnd = pdf.pageCount
                currentPreviewSheetIndex = 0
                refreshPreview()
            } else if utType?.conforms(to: .image) == true || ["jpg", "jpeg", "png", "heic", "heif", "webp"].contains(ext) {
                let data = try Data(contentsOf: localCopyURL)
                guard let image = UIImage(data: data) else {
                    importErrorMessage = "Не удалось декодировать изображение."
                    return
                }
                clearLoadedContent(keepSettings: true)
                imageDataList = [data]
                images = [image]
                sourceKind = .photo
                sourceTitle = url.deletingPathExtension().lastPathComponent
                settings.photosPerSheet = .one
                currentPreviewSheetIndex = 0
                refreshPreview()
            } else if utType?.conforms(to: .plainText) == true || ["txt", "md", "log", "csv"].contains(ext) {
                let text = try String(contentsOf: localCopyURL, encoding: .utf8)
                clearLoadedContent(keepSettings: true)
                plainText = text
                sourceKind = .text
                sourceTitle = url.deletingPathExtension().lastPathComponent
                let sheetCount = totalSheetCount
                settings.pageRangeMode = .all
                settings.rangeStart = 1
                settings.rangeEnd = max(1, sheetCount)
                currentPreviewSheetIndex = 0
                refreshPreview()
            } else {
                importErrorMessage = "Формат .\(ext) не поддерживается. Выберите PDF, фото (JPEG/PNG/HEIC) или текст."
            }
        } catch {
            importErrorMessage = "Не удалось открыть файл: \(error.localizedDescription)"
        }
    }

    public func clearLoadedContent(keepSettings: Bool = true) {
        images = []
        imageDataList = []
        pdfURL = nil
        pdfPageCount = 0
        plainText = nil
        previewImage = nil
        sourceTitle = ""
        currentPreviewSheetIndex = 0
        printErrorMessage = nil
        printSuccessMessage = nil
        if !keepSettings {
            settings = PrintSettings()
        }
    }

    // MARK: - Live WYSIWYG Preview

    public func refreshPreview() {
        previewTask?.cancel()

        guard let input = currentRenderInput else {
            previewImage = nil
            isRenderingPreview = false
            return
        }

        if sourceKind == .photo || sourceKind == .collage {
            sourceKind = (images.count > 1 && settings.photosPerSheet != .one) ? .collage : .photo
        }

        let total = renderer.totalSheetCount(for: input, settings: settings)
        if total == 0 {
            previewImage = nil
            return
        }

        let clampedIndex = min(max(0, currentPreviewSheetIndex), total - 1)
        if clampedIndex != currentPreviewSheetIndex {
            currentPreviewSheetIndex = clampedIndex
        }

        let capturedSettings = settings
        let capturedRenderer = renderer
        isRenderingPreview = true

        previewTask = Task { [weak self] in
            // Light debounce so dragging sliders or rapid taps stay silky smooth.
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled else { return }

            let renderedData = await Task.detached(priority: .userInitiated) {
                capturedRenderer.renderPreviewSheetData(
                    input: input,
                    sheetIndex: clampedIndex,
                    settings: capturedSettings
                )
            }.value

            guard !Task.isCancelled, let self else { return }
            self.previewImage = renderedData.flatMap { UIImage(data: $0) }
            self.isRenderingPreview = false
        }
    }

    // MARK: - Direct Print Execution (IPP 631 -> ESC/P-R 9100)

    public func startPrint(using manager: PrinterManager) {
        guard !isPrinting else { return }
        guard let printer = manager.selectedPrinter else {
            printErrorMessage = "Сначала выберите принтер Epson L3250 во вкладке «Принтер»."
            return
        }
        guard let input = currentRenderInput else {
            printErrorMessage = "Добавьте фото, PDF или скан документа для печати."
            return
        }

        printErrorMessage = nil
        printSuccessMessage = nil
        isPrinting = true

        let jobID = UUID()
        let jobTitle = sourceTitle.isEmpty ? "Документ EcoPrint" : sourceTitle
        let capturedSettings = settings
        let capturedSourceKind = sourceKind
        let capturedRenderer = renderer

        manager.cancelActivePrintHandler = { [weak self] in
            self?.cancelPrint(using: manager)
        }

        manager.activeProgress = ActivePrintProgress(
            jobID: jobID,
            title: jobTitle,
            phase: "Рендеринг страниц...",
            protocolLabel: capturedSettings.transportProtocol.shortLabel,
            progress: 0.04,
            bytesSent: 0,
            totalBytes: 0,
            currentPage: 1,
            totalPages: max(1, effectivePrintPageCount)
        )

        printTask = Task { [weak self] in
            guard let self else { return }
            var usedProtocolName = capturedSettings.transportProtocol.shortLabel
            var renderedPageCount = 0

            do {
                // 1. Render all selected pages at print DPI off the main actor.
                let pages = try await Task.detached(priority: .userInitiated) {
                    try capturedRenderer.renderPrintPages(
                        input: input,
                        settings: capturedSettings,
                        onPageRendered: { done, total in
                            Task { @MainActor in
                                let prepProgress = 0.05 + (Double(done) / Double(max(1, total))) * 0.25
                                manager.activeProgress = ActivePrintProgress(
                                    jobID: jobID,
                                    title: jobTitle,
                                    phase: "Подготовка страницы \(done) из \(total)...",
                                    protocolLabel: capturedSettings.transportProtocol.shortLabel,
                                    progress: prepProgress,
                                    bytesSent: 0,
                                    totalBytes: 0,
                                    currentPage: done,
                                    totalPages: total
                                )
                            }
                        }
                    )
                }.value

                try Task.checkCancellation()
                renderedPageCount = pages.count

                // 2. Dispatch over chosen transport (Auto = direct ESC/P-R 9100 first, with seamless IPPS/IPP 631 fallback).
                switch capturedSettings.transportProtocol {
                case .ipp:
                    usedProtocolName = "IPPS/IPP (631)"
                    try await sendPagesViaIPP(
                        pages: pages,
                        printer: printer,
                        jobID: jobID,
                        jobTitle: jobTitle,
                        settings: capturedSettings,
                        manager: manager
                    )

                case .escpr:
                    usedProtocolName = "ESC/P-R (9100)"
                    try await sendPagesViaESCPR(
                        pages: pages,
                        printer: printer,
                        jobID: jobID,
                        jobTitle: jobTitle,
                        settings: capturedSettings,
                        manager: manager
                    )

                case .auto:
                    do {
                        usedProtocolName = "ESC/P-R (9100)"
                        try await sendPagesViaESCPR(
                            pages: pages,
                            printer: printer,
                            jobID: jobID,
                            jobTitle: jobTitle,
                            settings: capturedSettings,
                            manager: manager
                        )
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let escprErr as ESCPRError {
                        if case .cancelled = escprErr {
                            throw CancellationError()
                        }
                        // Seamless fallback to IPPS/IPP over port 631 (with automatic HTTP 426 -> TLS upgrade)
                        usedProtocolName = "IPPS/IPP (631)"
                        manager.activeProgress = ActivePrintProgress(
                            jobID: jobID,
                            title: jobTitle,
                            phase: "Переключение на IPPS/IPP (631)...",
                            protocolLabel: usedProtocolName,
                            progress: 0.32,
                            bytesSent: 0,
                            totalBytes: 0,
                            currentPage: 1,
                            totalPages: pages.count
                        )
                        try await sendPagesViaIPP(
                            pages: pages,
                            printer: printer,
                            jobID: jobID,
                            jobTitle: jobTitle,
                            settings: capturedSettings,
                            manager: manager
                        )
                    }
                }

                // 3. Record success
                let record = PrintJobRecord(
                    id: jobID,
                    title: jobTitle,
                    sourceKind: capturedSourceKind,
                    printerName: printer.displayTitle,
                    printerIP: printer.ipAddress,
                    pageCount: renderedPageCount,
                    copies: capturedSettings.copies,
                    paperSize: capturedSettings.paperSize,
                    colorMode: capturedSettings.colorMode,
                    protocolUsed: usedProtocolName,
                    status: .completed
                )
                manager.recordJob(record)
                manager.activeProgress = nil
                manager.cancelActivePrintHandler = nil
                self.isPrinting = false
                self.printSuccessMessage = "Отправлено на \(printer.displayTitle) (\(renderedPageCount) стр., \(usedProtocolName))."
            } catch is CancellationError {
                let record = PrintJobRecord(
                    id: jobID,
                    title: jobTitle,
                    sourceKind: capturedSourceKind,
                    printerName: printer.displayTitle,
                    printerIP: printer.ipAddress,
                    pageCount: max(1, renderedPageCount),
                    copies: capturedSettings.copies,
                    paperSize: capturedSettings.paperSize,
                    colorMode: capturedSettings.colorMode,
                    protocolUsed: usedProtocolName,
                    status: .cancelled
                )
                manager.recordJob(record)
                manager.activeProgress = nil
                manager.cancelActivePrintHandler = nil
                self.isPrinting = false
            } catch {
                let errorMsg = error.localizedDescription
                let record = PrintJobRecord(
                    id: jobID,
                    title: jobTitle,
                    sourceKind: capturedSourceKind,
                    printerName: printer.displayTitle,
                    printerIP: printer.ipAddress,
                    pageCount: max(1, renderedPageCount),
                    copies: capturedSettings.copies,
                    paperSize: capturedSettings.paperSize,
                    colorMode: capturedSettings.colorMode,
                    protocolUsed: usedProtocolName,
                    status: .failed,
                    errorMessage: errorMsg
                )
                manager.recordJob(record)
                manager.activeProgress = nil
                manager.cancelActivePrintHandler = nil
                self.isPrinting = false
                self.printErrorMessage = errorMsg
            }
        }
    }

    public func cancelPrint(using manager: PrinterManager) {
        printTask?.cancel()
        printTask = nil
        manager.activeProgress = nil
        manager.cancelActivePrintHandler = nil
        isPrinting = false
    }

    // MARK: - iOS System Print Fallback (AirPrint)

    public func presentSystemPrintFallback() {
        guard UIPrintInteractionController.isPrintingAvailable else {
            printErrorMessage = "Системная печать iOS недоступна на этом устройстве."
            return
        }

        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = sourceKind == .photo || sourceKind == .collage ? .photo : .general
        info.jobName = sourceTitle.isEmpty ? "EcoPrint L3250" : sourceTitle
        info.orientation = currentSheetIsLandscape ? .landscape : .portrait
        controller.printInfo = info

        if let pdfURL {
            controller.printingItem = pdfURL
        } else if let previewImage {
            controller.printingItem = previewImage
        } else if !images.isEmpty {
            controller.printingItems = images
        } else {
            return
        }

        controller.present(animated: true, completionHandler: nil)
    }

    // MARK: - Private Transport Helpers

    private func sendPagesViaIPP(
        pages: [RenderedPage],
        printer: PrinterDevice,
        jobID: UUID,
        jobTitle: String,
        settings: PrintSettings,
        manager: PrinterManager
    ) async throws {
        let totalPages = pages.count
        let totalAllBytes = pages.reduce(Int64(0)) { $0 + Int64($1.jpegData.count) }
        var sentBeforeCurrentPage: Int64 = 0

        for (index, page) in pages.enumerated() {
            try Task.checkCancellation()
            let pageNumber = index + 1
            let pageJobName = totalPages > 1 ? "\(jobTitle) (\(pageNumber)/\(totalPages))" : jobTitle
            let accumulatedOffset = sentBeforeCurrentPage

            _ = try await ippClient.sendPrintJob(
                to: printer,
                documentData: page.jpegData,
                mimeType: "image/jpeg",
                jobName: pageJobName,
                settings: settings,
                landscape: page.isLandscape,
                onProgress: { pageFraction, pageBytesSent, _ in
                    Task { @MainActor in
                        let overallPageFraction = (Double(index) + pageFraction) / Double(max(1, totalPages))
                        let combinedProgress = 0.30 + overallPageFraction * 0.70
                        manager.activeProgress = ActivePrintProgress(
                            jobID: jobID,
                            title: jobTitle,
                            phase: "Отправка по IPP (стр. \(pageNumber) из \(totalPages))...",
                            protocolLabel: "IPP (631)",
                            progress: combinedProgress,
                            bytesSent: min(totalAllBytes, accumulatedOffset + pageBytesSent),
                            totalBytes: totalAllBytes,
                            currentPage: pageNumber,
                            totalPages: totalPages
                        )
                    }
                }
            )
            sentBeforeCurrentPage += Int64(page.jpegData.count)
        }
    }

    private func sendPagesViaESCPR(
        pages: [RenderedPage],
        printer: PrinterDevice,
        jobID: UUID,
        jobTitle: String,
        settings: PrintSettings,
        manager: PrinterManager
    ) async throws {
        let totalPages = pages.count
        try await escprEngine.sendJob(
            to: printer,
            pages: pages,
            settings: settings,
            onProgress: { fraction, sent, total, currentPage in
                Task { @MainActor in
                    let combinedProgress = 0.30 + fraction * 0.70
                    manager.activeProgress = ActivePrintProgress(
                        jobID: jobID,
                        title: jobTitle,
                        phase: "Передача ESC/P-R (стр. \(currentPage) из \(totalPages))...",
                        protocolLabel: "ESC/P-R (9100)",
                        progress: combinedProgress,
                        bytesSent: sent,
                        totalBytes: total,
                        currentPage: currentPage,
                        totalPages: totalPages
                    )
                }
            }
        )
    }

    private func copyToTemporaryInbox(from sourceURL: URL) throws -> URL {
        let inboxDir = FileManager.default.temporaryDirectory.appendingPathComponent("EcoPrintInbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inboxDir, withIntermediateDirectories: true)

        let ext = sourceURL.pathExtension
        let safeBase = sourceURL.deletingPathExtension().lastPathComponent
        let uniqueName = "\(safeBase)_\(UUID().uuidString.prefix(8))\(ext.isEmpty ? "" : ".\(ext)")"
        let destination = inboxDir.appendingPathComponent(uniqueName)

        if FileManager.default.fileExists(atPath: destination.path) {
            try FileManager.default.removeItem(at: destination)
        }
        try FileManager.default.copyItem(at: sourceURL, to: destination)
        return destination
    }
}

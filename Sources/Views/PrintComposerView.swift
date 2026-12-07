import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

public struct PrintComposerView: View {
    @Bindable public var printerManager: PrinterManager
    @Bindable public var viewModel: PrintComposerViewModel

    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showPhotoPicker: Bool = false
    @State private var showFileImporter: Bool = false
    @State private var showDocumentScanner: Bool = false
    @State private var showSettingsSheet: Bool = false
    @State private var showDiscoverySheet: Bool = false
    @State private var printHapticTrigger: Int = 0

    public init(printerManager: PrinterManager, viewModel: PrintComposerViewModel) {
        self.printerManager = printerManager
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AmbientMeshBackground()

                ScrollView {
                    VStack(spacing: 16) {
                        if viewModel.hasContent {
                            documentHeaderStrip
                            PrintPreviewCanvas(viewModel: viewModel)
                            quickSettingsStrip
                            primaryPrintActionDock
                        } else {
                            emptySourcePickerView
                        }

                        if let error = viewModel.printErrorMessage ?? viewModel.importErrorMessage {
                            feedbackBanner(message: error, isError: true)
                        } else if let success = viewModel.printSuccessMessage {
                            feedbackBanner(message: success, isError: false)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 110)
                }
            }
            .navigationTitle("Печать")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button {
                            showPhotoPicker = true
                        } label: {
                            Label("Выбрать фотографии", systemImage: "photo.on.rectangle.angled")
                        }
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("Открыть PDF / Файл", systemImage: "doc.richtext")
                        }
                        Button {
                            showDocumentScanner = true
                        } label: {
                            Label("Сканировать камерой", systemImage: "doc.viewfinder")
                        }
                        if viewModel.hasContent {
                            Divider()
                            Button(role: .destructive) {
                                viewModel.clearLoadedContent(keepSettings: true)
                            } label: {
                                Label("Очистить документ", systemImage: "trash")
                            }
                        }
                    } label: {
                        Label("Источник", systemImage: "plus.circle.fill")
                    }
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showSettingsSheet = true
                    } label: {
                        Label("Настройки", systemImage: "slider.horizontal.3")
                    }
                    .disabled(!viewModel.hasContent)
                }
            }
            .photosPicker(
                isPresented: $showPhotoPicker,
                selection: $selectedPhotoItems,
                maxSelectionCount: 24,
                matching: .images
            )
            .sheet(isPresented: $showSettingsSheet) {
                PrintSettingsSheet(viewModel: viewModel)
                    .presentationDetents([.large, .medium])
                    .presentationDragIndicator(.visible)
            }
            .sheet(isPresented: $showDiscoverySheet) {
                PrinterDiscoverySheet(printerManager: printerManager)
            }
            .sheet(isPresented: $showDocumentScanner) {
                DocumentScannerView { scannedData in
                    viewModel.loadScannedImageData(scannedData)
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.pdf, .jpeg, .png, .heic, .image, .plainText],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    Task {
                        await viewModel.importFile(url: url)
                    }
                }
            }
            .onChange(of: selectedPhotoItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                Task {
                    await viewModel.loadPhotos(newItems)
                    selectedPhotoItems = []
                }
            }
            .sensoryFeedback(.impact(weight: .medium), trigger: printHapticTrigger)
        }
    }

    // MARK: - Empty State Picker

    private var emptySourcePickerView: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(Color.blue.opacity(0.14))
                    .frame(width: 78, height: 78)
                Image(systemName: "doc.badge.plus")
                    .font(.system(size: 34, weight: .semibold))
                    .foregroundStyle(.blue)
            }
            .padding(.top, 16)

            VStack(spacing: 6) {
                Text("Выберите документ или фото")
                    .font(.title3.weight(.bold))
                Text("Поддерживаются PDF, фотографии (JPEG, PNG, HEIC), коллажи 2/4 на лист и сканирование камерой.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(spacing: 12) {
                PhotosPicker(
                    selection: $selectedPhotoItems,
                    maxSelectionCount: 24,
                    matching: .images
                ) {
                    sourceOptionRow(
                        title: "Фотографии из галереи",
                        subtitle: "Одиночная печать, пакетная или коллаж 2/4 фото на лист",
                        symbol: "photo.on.rectangle.angled",
                        tint: .blue
                    )
                }
                .buttonStyle(.plain)

                Button {
                    showFileImporter = true
                } label: {
                    sourceOptionRow(
                        title: "Файлы iOS (PDF, JPEG, PNG, TXT)",
                        subtitle: "Также доступно через «Поделиться» из Telegram, WhatsApp и Safari",
                        symbol: "doc.richtext",
                        tint: .indigo
                    )
                }
                .buttonStyle(.plain)

                Button {
                    showDocumentScanner = true
                } label: {
                    sourceOptionRow(
                        title: "Сканер документов камерой",
                        subtitle: "Автообрезка краёв и выравнивание перспективы VisionKit",
                        symbol: "doc.viewfinder",
                        tint: .teal
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(18)
        .liquidGlassSurface(cornerRadius: 28)
    }

    private func sourceOptionRow(title: String, subtitle: String, symbol: String, tint: Color) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(tint.opacity(0.16))
                    .frame(width: 46, height: 46)
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Loaded Document Header

    private var documentHeaderStrip: some View {
        HStack(spacing: 10) {
            Image(systemName: viewModel.sourceKind.symbolName)
                .font(.headline)
                .foregroundStyle(.blue)

            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.sourceTitle.isEmpty ? "Документ" : viewModel.sourceTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)

                Text("\(viewModel.effectivePrintPageCount) стр. к печати • \(viewModel.settings.copies) копий • \(viewModel.settings.quality.shortName)")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button {
                showDiscoverySheet = true
            } label: {
                HStack(spacing: 5) {
                    Circle()
                        .fill(printerManager.selectedPrinter != nil ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(printerManager.selectedPrinter?.isEpsonL3250 == true ? "L3250" : (printerManager.selectedPrinter?.ipAddress ?? "Нет принтера"))
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .liquidGlassSurface(cornerRadius: 18)
    }

    // MARK: - Quick Settings Strip

    private var quickSettingsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                Menu {
                    ForEach(PaperSize.allCases) { size in
                        Button {
                            viewModel.settings.paperSize = size
                            viewModel.refreshPreview()
                        } label: {
                            if viewModel.settings.paperSize == size {
                                Label(size.displayName, systemImage: "checkmark")
                            } else {
                                Text(size.displayName)
                            }
                        }
                    }
                } label: {
                    quickChip(
                        icon: "doc",
                        text: viewModel.settings.paperSize.shortName,
                        isActive: true
                    )
                }

                Button {
                    viewModel.settings.colorMode = viewModel.settings.colorMode == .color ? .monochrome : .color
                    viewModel.refreshPreview()
                } label: {
                    quickChip(
                        icon: viewModel.settings.colorMode == .color ? "paintpalette.fill" : "circle.lefthalf.filled",
                        text: viewModel.settings.colorMode.displayName,
                        isActive: viewModel.settings.colorMode == .monochrome
                    )
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.settings.borderless.toggle()
                    viewModel.refreshPreview()
                } label: {
                    quickChip(
                        icon: "rectangle.dashed",
                        text: viewModel.settings.borderless ? "Без полей" : "С полями",
                        isActive: viewModel.settings.borderless
                    )
                }
                .buttonStyle(.plain)

                if viewModel.images.count > 1 && (viewModel.sourceKind == .photo || viewModel.sourceKind == .collage) {
                    Menu {
                        ForEach(PhotosPerSheet.allCases) { layout in
                            Button {
                                viewModel.settings.photosPerSheet = layout
                                viewModel.refreshPreview()
                            } label: {
                                Text(layout.displayName)
                            }
                        }
                    } label: {
                        quickChip(
                            icon: "square.grid.2x2",
                            text: viewModel.settings.photosPerSheet.displayName,
                            isActive: viewModel.settings.photosPerSheet != .one
                        )
                    }
                }

                Button {
                    showSettingsSheet = true
                } label: {
                    quickChip(
                        icon: "slider.horizontal.3",
                        text: "Все настройки",
                        isActive: false
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 2)
        }
    }

    private func quickChip(icon: String, text: String, isActive: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
            Text(text)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(isActive ? Color.blue : Color.primary)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .liquidGlassSurface(cornerRadius: 16, interactive: true, tint: isActive ? .blue : nil)
    }

    // MARK: - Primary Print Action Dock

    private var primaryPrintActionDock: some View {
        VStack(spacing: 10) {
            if printerManager.selectedPrinter == nil {
                Button {
                    showDiscoverySheet = true
                } label: {
                    Label("Выбрать Epson L3250 для печати", systemImage: "wifi")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
            } else {
                Button {
                    printHapticTrigger += 1
                    viewModel.startPrint(using: printerManager)
                } label: {
                    HStack(spacing: 10) {
                        if viewModel.isPrinting {
                            ProgressView()
                                .tint(.white)
                                .controlSize(.small)
                            Text("Отправка на принтер…")
                        } else {
                            Image(systemName: "printer.filled.and.paper")
                            Text("Печать (\(viewModel.effectivePrintPageCount) стр. × \(viewModel.settings.copies))")
                        }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .disabled(viewModel.isPrinting || !viewModel.hasContent)
            }

            HStack(spacing: 10) {
                Button {
                    viewModel.presentSystemPrintFallback()
                } label: {
                    Label("Системная печать iOS", systemImage: "airplayaudio")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.bordered)

                Button {
                    showSettingsSheet = true
                } label: {
                    Label(viewModel.settings.transportProtocol.shortLabel, systemImage: "network")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(14)
        .liquidGlassSurface(cornerRadius: 24)
    }

    // MARK: - Feedback Banner

    private func feedbackBanner(message: String, isError: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? Color.red : Color.green)
            Text(message)
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer()
            Button {
                viewModel.printErrorMessage = nil
                viewModel.printSuccessMessage = nil
                viewModel.importErrorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .liquidGlassSurface(cornerRadius: 16, tint: isError ? .red : .green)
    }
}

import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

public struct PrinterDashboardView: View {
    @Bindable public var printerManager: PrinterManager
    @Bindable public var composerViewModel: PrintComposerViewModel
    public let onOpenComposerTab: () -> Void

    @State private var showDiscoverySheet: Bool = false
    @State private var showPhotoPicker: Bool = false
    @State private var showFileImporter: Bool = false
    @State private var showDocumentScanner: Bool = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var hapticTrigger: Int = 0

    public init(
        printerManager: PrinterManager,
        composerViewModel: PrintComposerViewModel,
        onOpenComposerTab: @escaping () -> Void
    ) {
        self.printerManager = printerManager
        self.composerViewModel = composerViewModel
        self.onOpenComposerTab = onOpenComposerTab
    }

    public var body: some View {
        NavigationStack {
            ZStack {
                AmbientMeshBackground()

                ScrollView {
                    VStack(spacing: 18) {
                        printerHeroCard
                        quickWorkflowSection
                        inkLevelsSection
                        if !printerManager.jobHistory.isEmpty {
                            recentJobsPreviewSection
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 10)
                    .padding(.bottom, 104)
                }
                .refreshable {
                    await printerManager.refreshStatus()
                }
            }
            .navigationTitle("EcoPrint L3250")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showDiscoverySheet = true
                    } label: {
                        Image(systemName: "wifi.circle.fill")
                            .font(.title3)
                    }
                    .accessibilityLabel("Поиск принтера")
                }
            }
            .photosPicker(
                isPresented: $showPhotoPicker,
                selection: $selectedPhotoItems,
                maxSelectionCount: 24,
                matching: .images
            )
            .sheet(isPresented: $showDiscoverySheet) {
                PrinterDiscoverySheet(printerManager: printerManager)
            }
            .sheet(isPresented: $showDocumentScanner) {
                DocumentScannerView { scannedData in
                    composerViewModel.loadScannedImageData(scannedData)
                    hapticTrigger += 1
                    onOpenComposerTab()
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.pdf, .jpeg, .png, .heic, .image, .plainText],
                allowsMultipleSelection: false
            ) { result in
                if case .success(let urls) = result, let url = urls.first {
                    Task {
                        await composerViewModel.importFile(url: url)
                        if composerViewModel.hasContent {
                            hapticTrigger += 1
                            onOpenComposerTab()
                        }
                    }
                }
            }
            .onChange(of: selectedPhotoItems) { _, newItems in
                guard !newItems.isEmpty else { return }
                Task {
                    await composerViewModel.loadPhotos(newItems)
                    selectedPhotoItems = []
                    if composerViewModel.hasContent {
                        hapticTrigger += 1
                        onOpenComposerTab()
                    }
                }
            }
            .task {
                if printerManager.selectedPrinter != nil && printerManager.statusSnapshot == nil {
                    await printerManager.refreshStatus()
                }
            }
            .sensoryFeedback(.impact(flexibility: .soft), trigger: hapticTrigger)
        }
    }

    // MARK: - Hero Printer Connection Card

    private var printerHeroCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let printer = printerManager.selectedPrinter {
                HStack(alignment: .top, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [Color.blue.opacity(0.24), Color.cyan.opacity(0.14)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 58, height: 58)
                        Image(systemName: "printer.filled.and.paper")
                            .font(.system(size: 26, weight: .semibold))
                            .foregroundStyle(.blue)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(printer.displayTitle)
                                .font(.headline)
                                .lineLimit(1)

                            if printer.isWiFiDirect {
                                Text("Wi-Fi Direct")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.teal.opacity(0.18), in: Capsule())
                                    .foregroundStyle(.teal)
                            } else if printer.isEpsonL3250 {
                                Text("L3250")
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Color.blue.opacity(0.18), in: Capsule())
                                    .foregroundStyle(.blue)
                            }
                        }

                        Text(printer.isWiFiDirect ? "Прямой Wi-Fi L3250: \(printer.ipAddress)" : "Wi-Fi IP: \(printer.ipAddress)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)

                        statusPillView
                            .padding(.top, 2)
                    }

                    Spacer(minLength: 0)
                }

                if let snapshot = printerManager.statusSnapshot {
                    Text(snapshot.stateMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    Button {
                        hapticTrigger += 1
                        Task { await printerManager.refreshStatus() }
                    } label: {
                        HStack(spacing: 6) {
                            if printerManager.isCheckingStatus {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text("Проверить связь")
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(printerManager.isCheckingStatus)

                    Button {
                        showDiscoverySheet = true
                    } label: {
                        Text("Сменить")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                }
            } else {
                VStack(spacing: 14) {
                    ZStack {
                        Circle()
                            .fill(Color.blue.opacity(0.14))
                            .frame(width: 64, height: 64)
                        Image(systemName: "wifi.router")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(.blue)
                    }

                    VStack(spacing: 5) {
                        Text("Подключите Epson EcoTank L3250")
                            .font(.headline)
                            .multilineTextAlignment(.center)
                        Text("Работает напрямую через Wi-Fi Direct принтера (192.168.223.1) или через ваш Wi-Fi роутер — AirPrint не требуется.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }

                    HStack(spacing: 10) {
                        Button {
                            Task {
                                let found = await printerManager.autoDetectWiFiDirectIfAvailable(forceSelect: true)
                                if !found {
                                    showDiscoverySheet = true
                                } else {
                                    hapticTrigger += 1
                                }
                            }
                        } label: {
                            Label("Wi-Fi Direct", systemImage: "dot.radiowaves.left.and.right")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.teal)

                        Button {
                            showDiscoverySheet = true
                        } label: {
                            Label("Найти", systemImage: "magnifyingglass")
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 11)
                        }
                        .buttonStyle(.bordered)
                    }

                    if !printerManager.lastSavedIPAddress.isEmpty {
                        Button {
                            Task { await printerManager.reconnectLastPrinter() }
                        } label: {
                            Label("Повторить \(printerManager.lastSavedIPAddress)", systemImage: "bolt.fill")
                                .font(.caption.weight(.semibold).monospacedDigit())
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
        }
        .padding(18)
        .liquidGlassSurface(cornerRadius: 26, tint: .blue)
    }

    private var statusPillView: some View {
        let state = printerManager.statusSnapshot?.state ?? .unknown
        return HStack(spacing: 5) {
            Image(systemName: state.symbolName)
                .font(.caption2.weight(.bold))
            Text(state.title)
                .font(.caption2.weight(.semibold))
            if let source = printerManager.statusSnapshot?.source {
                Text("(\(source))")
                    .font(.caption2)
                    .opacity(0.8)
            }
        }
        .foregroundStyle(state.tintColor)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(state.tintColor.opacity(0.14), in: Capsule())
    }

    // MARK: - Quick Start Workflows

    private var quickWorkflowSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Быстрая печать")
                .font(.headline)
                .padding(.horizontal, 4)

            HStack(spacing: 12) {
                Button {
                    showPhotoPicker = true
                } label: {
                    quickActionCardContent(
                        title: "Фотографии",
                        subtitle: "1, 2 или 4 на лист",
                        symbol: "photo.on.rectangle.angled",
                        tint: .blue
                    )
                }
                .buttonStyle(.plain)

                Button {
                    showFileImporter = true
                } label: {
                    quickActionCardContent(
                        title: "PDF / Файл",
                        subtitle: "Документы и текст",
                        symbol: "doc.richtext",
                        tint: .indigo
                    )
                }
                .buttonStyle(.plain)

                Button {
                    showDocumentScanner = true
                } label: {
                    quickActionCardContent(
                        title: "Скан камеры",
                        subtitle: "VisionKit HDR",
                        symbol: "doc.viewfinder",
                        tint: .teal
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func quickActionCardContent(
        title: String,
        subtitle: String,
        symbol: String,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(tint.opacity(0.16))
                    .frame(width: 40, height: 40)
                Image(systemName: symbol)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(tint)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .liquidGlassSurface(cornerRadius: 22, interactive: true)
    }

    // MARK: - EcoTank C/M/Y/K Ink Levels

    private var inkLevelsSection: some View {
        let tanks = printerManager.statusSnapshot?.inkLevels ?? PrinterStatusSnapshot.defaultUnknownTanks()
        let isVisualOnly = printerManager.statusSnapshot?.isVisualTankOnly ?? true

        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Чернила EcoTank (103)")
                        .font(.headline)
                    Text(isVisualOnly
                         ? "У L3250 уровень виден на передних ёмкостях СНПЧ"
                         : "Данные получены напрямую с принтера")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "drop.fill")
                    .foregroundStyle(.cyan)
            }

            HStack(spacing: 12) {
                ForEach(tanks) { tank in
                    InkTankGaugeView(tank: tank)
                }
            }
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 24)
    }

    // MARK: - Recent Jobs Preview

    private var recentJobsPreviewSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Недавние задания")
                .font(.headline)

            ForEach(printerManager.jobHistory.prefix(3)) { job in
                HStack(spacing: 12) {
                    Image(systemName: job.status.symbolName)
                        .font(.title3)
                        .foregroundStyle(job.status == .completed ? Color.green : (job.status == .failed ? Color.red : Color.secondary))

                    VStack(alignment: .leading, spacing: 2) {
                        Text(job.title)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                        Text("\(job.paperSize.shortName) • \(job.pageCount) стр. × \(job.copies) • \(job.protocolUsed)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text(job.createdAt, style: .time)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
            }
        }
        .padding(16)
        .liquidGlassSurface(cornerRadius: 24)
    }
}

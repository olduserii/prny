import SwiftUI

public enum AppTab: Hashable, Sendable {
    case printer
    case compose
    case history
}

public struct MainTabView: View {
    @Bindable public var printerManager: PrinterManager
    @Bindable public var composerViewModel: PrintComposerViewModel
    @Binding public var selectedTab: AppTab

    public init(
        printerManager: PrinterManager,
        composerViewModel: PrintComposerViewModel,
        selectedTab: Binding<AppTab>
    ) {
        self.printerManager = printerManager
        self.composerViewModel = composerViewModel
        self._selectedTab = selectedTab
    }

    public var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                Tab("Принтер", systemImage: "printer.filled.and.paper", value: AppTab.printer) {
                    PrinterDashboardView(
                        printerManager: printerManager,
                        composerViewModel: composerViewModel,
                        onOpenComposerTab: {
                            selectedTab = .compose
                        }
                    )
                }

                Tab("Печать", systemImage: "doc.richtext", value: AppTab.compose) {
                    PrintComposerView(
                        printerManager: printerManager,
                        viewModel: composerViewModel
                    )
                }

                Tab("История", systemImage: "clock.arrow.circlepath", value: AppTab.history) {
                    PrintHistoryView(printerManager: printerManager)
                }
            }

            if let progress = printerManager.activeProgress {
                ActivePrintProgressBanner(
                    progress: progress,
                    onCancel: {
                        printerManager.cancelActivePrint()
                    }
                )
                .padding(.horizontal, 16)
                .padding(.bottom, 64)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.85), value: printerManager.activeProgress != nil)
    }
}

private struct PrintHistoryView: View {
    @Bindable var printerManager: PrinterManager
    @State private var showClearConfirm: Bool = false

    var body: some View {
        NavigationStack {
            ZStack {
                AmbientMeshBackground()

                if printerManager.jobHistory.isEmpty {
                    ContentUnavailableView(
                        "История печати пуста",
                        systemImage: "clock.arrow.circlepath",
                        description: Text("Здесь будут отображаться все задания, отправленные на Epson EcoTank L3250.")
                    )
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(printerManager.jobHistory) { job in
                                historyRow(job: job)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .padding(.bottom, 96)
                    }
                }
            }
            .navigationTitle("История печати")
            .toolbar {
                if !printerManager.jobHistory.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Очистить", role: .destructive) {
                            showClearConfirm = true
                        }
                    }
                }
            }
            .confirmationDialog(
                "Очистить историю заданий печати?",
                isPresented: $showClearConfirm,
                titleVisibility: .visible
            ) {
                Button("Очистить историю", role: .destructive) {
                    printerManager.clearHistory()
                }
                Button("Отмена", role: .cancel) {}
            }
        }
    }

    private func historyRow(job: PrintJobRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(statusColor(for: job.status).opacity(0.15))
                        .frame(width: 42, height: 42)
                    Image(systemName: job.sourceKind.symbolName)
                        .font(.headline)
                        .foregroundStyle(statusColor(for: job.status))
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(job.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    Text("\(job.printerName) (\(job.printerIP))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 3) {
                    Label(job.status.displayName, systemImage: job.status.symbolName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(statusColor(for: job.status))

                    Text(job.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }

            HStack(spacing: 10) {
                metaTag(job.paperSize.shortName)
                metaTag("\(job.pageCount) стр. × \(job.copies)")
                metaTag(job.colorMode.shortName)
                metaTag(job.protocolUsed)
            }

            if let errorMessage = job.errorMessage, !errorMessage.isEmpty {
                Text(errorMessage)
                    .font(.caption2)
                    .foregroundStyle(.red)
            }
        }
        .padding(14)
        .liquidGlassSurface(cornerRadius: 20)
    }

    private func metaTag(_ text: String) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.06), in: Capsule())
    }

    private func statusColor(for status: PrintJobStatus) -> Color {
        switch status {
        case .completed: return .green
        case .failed: return .red
        case .cancelled: return .orange
        case .preparing, .sending: return .blue
        }
    }
}

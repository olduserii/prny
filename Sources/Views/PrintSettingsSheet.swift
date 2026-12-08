import SwiftUI

public struct PrintSettingsSheet: View {
    @Bindable public var viewModel: PrintComposerViewModel
    @Environment(\.dismiss) private var dismiss

    public init(viewModel: PrintComposerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        NavigationStack {
            Form {
                paperSection
                qualityAndColorSection
                layoutSection
                copiesAndPagesSection
                transportSection
            }
            .navigationTitle("Настройки печати")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") {
                        viewModel.refreshPreview()
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
            .onChange(of: viewModel.settings) { _, _ in
                viewModel.refreshPreview()
            }
        }
    }

    // MARK: - Бумага и формат

    private var paperSection: some View {
        Section {
            Picker("Формат бумаги", selection: $viewModel.settings.paperSize) {
                ForEach(PaperSize.allCases) { size in
                    Text(size.displayName).tag(size)
                }
            }

            Picker("Тип бумаги", selection: $viewModel.settings.mediaType) {
                ForEach(MediaType.allCases) { media in
                    Text(media.displayName).tag(media)
                }
            }

            Toggle("Печать без полей (Borderless)", isOn: $viewModel.settings.borderless)
        } header: {
            Text("Бумага")
        } footer: {
            if viewModel.settings.borderless && !viewModel.settings.paperSize.nativeBorderlessSupportedOnL3250 {
                Text("Примечание для Epson L3250: аппаратная печать без полей поддерживается до формата 10×15 см (4×6\"). Для \(viewModel.settings.paperSize.shortName) принтер может оставить минимальное поле 3 мм.")
            }
        }
    }

    // MARK: - Качество и цвет

    private var qualityAndColorSection: some View {
        Section("Качество и цветность") {
            Picker("Качество печати", selection: $viewModel.settings.quality) {
                ForEach(PrintQuality.allCases) { quality in
                    Text(quality.displayName).tag(quality)
                }
            }

            Picker("Цветность", selection: $viewModel.settings.colorMode) {
                ForEach(ColorMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    // MARK: - Масштабирование и размещение

    private var layoutSection: some View {
        Section("Размещение и масштаб") {
            Picker("Ориентация", selection: $viewModel.settings.orientation) {
                ForEach(PageOrientation.allCases) { orient in
                    Text(orient.displayName).tag(orient)
                }
            }
            .pickerStyle(.segmented)

            Picker("Масштабирование", selection: $viewModel.settings.scalingMode) {
                ForEach(ScalingMode.allCases) { scale in
                    Text(scale.displayName).tag(scale)
                }
            }
            .pickerStyle(.segmented)

            if viewModel.settings.scalingMode == .custom {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Ручной масштаб")
                        Spacer()
                        Text("\(Int((viewModel.settings.customScale * 100).rounded()))%")
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.blue)
                    }
                    Slider(value: $viewModel.settings.customScale, in: 0.5...2.0, step: 0.05)
                }
            }

            if viewModel.images.count > 1 && (viewModel.sourceKind == .photo || viewModel.sourceKind == .collage) {
                Picker("Фотографий на листе", selection: $viewModel.settings.photosPerSheet) {
                    ForEach(PhotosPerSheet.allCases) { layout in
                        Text(layout.displayName).tag(layout)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
    }

    // MARK: - Копии и страницы (включая ручную двустороннюю печать на L3250)

    private var copiesAndPagesSection: some View {
        Section {
            Stepper(
                value: $viewModel.settings.copies,
                in: 1...99
            ) {
                HStack {
                    Text("Количество копий")
                    Spacer()
                    Text("\(viewModel.settings.copies)")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.blue)
                }
            }

            if viewModel.totalSheetCount > 1 && (viewModel.sourceKind == .pdf || viewModel.sourceKind == .text) {
                Picker("Страницы", selection: $viewModel.settings.pageRangeMode) {
                    ForEach(PageRangeMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                if viewModel.settings.pageRangeMode == .range {
                    let maxPages = max(1, viewModel.totalSheetCount)
                    Stepper("С страницы: \(viewModel.settings.rangeStart)", value: $viewModel.settings.rangeStart, in: 1...maxPages)
                        .onChange(of: viewModel.settings.rangeStart) { _, newStart in
                            if viewModel.settings.rangeEnd < newStart {
                                viewModel.settings.rangeEnd = newStart
                            }
                        }
                    Stepper("По страницу: \(viewModel.settings.rangeEnd)", value: $viewModel.settings.rangeEnd, in: min(viewModel.settings.rangeStart, maxPages)...maxPages)
                }
            }
        } header: {
            Text("Копии и страницы")
        } footer: {
            if viewModel.settings.pageRangeMode == .oddOnly || viewModel.settings.pageRangeMode == .evenOnly {
                Text("Ручная двусторонняя печать на Epson L3250: сначала напечатайте нечётные страницы, затем переверните стопку напечатанной стороной вниз (верхним краем вперёд) и напечатайте чётные.")
            }
        }
    }

    // MARK: - Протокол отправки

    private var transportSection: some View {
        Section {
            Picker("Протокол отправки", selection: $viewModel.settings.transportProtocol) {
                ForEach(ConnectionProtocol.allCases) { proto in
                    Text(proto.displayName).tag(proto)
                }
            }
        } header: {
            Text("Сетевой протокол L3250")
        } footer: {
            Text("Режим «Авто» сначала отправляет задание напрямую через аппаратный ESC/P-R (порт 9100), а при необходимости автоматически переключается на защищённый IPPS/IPP (порт 631).")
        }
    }
}

import SwiftUI

/// Live WYSIWYG paper sheet preview reflecting exact paper aspect ratio, margins vs borderless,
/// orientation, grayscale, scaling, collage layout, pinch-to-zoom, and multi-page scrubber.
public struct PrintPreviewCanvas: View {
    @Bindable public var viewModel: PrintComposerViewModel

    @State private var zoomScale: CGFloat = 1.0
    @GestureState private var gestureZoom: CGFloat = 1.0

    public init(viewModel: PrintComposerViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 12) {
            GeometryReader { geo in
                let sheetAspect = paperAspectRatio
                let maxWidth = max(120, geo.size.width - 28)
                let maxHeight = max(160, geo.size.height - 20)
                let fittedSize = fittedSheetSize(aspectRatio: sheetAspect, maxWidth: maxWidth, maxHeight: maxHeight)

                ZStack {
                    // Subtle print bed mat
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .fill(Color.primary.opacity(0.04))

                    // Realistic paper sheet
                    ZStack {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.white)
                            .shadow(color: .black.opacity(0.18), radius: 14, x: 0, y: 8)

                        if let preview = viewModel.previewImage {
                            Image(uiImage: preview)
                                .resizable()
                                .interpolation(.high)
                                .aspectRatio(contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        } else if viewModel.isRenderingPreview {
                            ProgressView("Подготовка листа…")
                                .font(.caption)
                                .tint(.blue)
                        }

                        // Visual printable margin guide when Borderless is OFF
                        if !viewModel.settings.borderless {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .strokeBorder(
                                    Color.blue.opacity(0.28),
                                    style: StrokeStyle(lineWidth: 0.8, dash: [4, 4])
                                )
                                .padding(fittedSize.width * 0.025)
                        }
                    }
                    .frame(width: fittedSize.width, height: fittedSize.height)
                    .scaleEffect(max(1.0, min(3.0, zoomScale * gestureZoom)))
                    .animation(.spring(response: 0.32, dampingFraction: 0.84), value: sheetAspect)
                    .animation(.spring(response: 0.28, dampingFraction: 0.85), value: viewModel.settings.borderless)
                    .gesture(
                        MagnifyGesture()
                            .updating($gestureZoom) { value, state, _ in
                                state = value.magnification
                            }
                            .onEnded { value in
                                zoomScale = max(1.0, min(3.0, zoomScale * value.magnification))
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                            zoomScale = zoomScale > 1.1 ? 1.0 : 1.9
                        }
                    }

                    // Corner paper badge overlay
                    VStack {
                        HStack {
                            paperMetaBadge
                            Spacer()
                            if zoomScale > 1.05 {
                                Button {
                                    withAnimation(.spring()) { zoomScale = 1.0 }
                                } label: {
                                    Text("\(Int(zoomScale * 100))% ✕")
                                        .font(.caption2.weight(.semibold).monospacedDigit())
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                }
                                .liquidGlassSurface(cornerRadius: 12, interactive: true)
                            }
                        }
                        Spacer()
                    }
                    .padding(10)
                }
                .clipped()
            }
            .frame(minHeight: 280, maxHeight: 420)

            if viewModel.totalSheetCount > 1 {
                pageScrubberBar
            }
        }
    }

    private var paperAspectRatio: CGFloat {
        let dims = viewModel.settings.paperSize.dimensionsMM
        let isLandscape = viewModel.currentSheetIsLandscape
        let w = isLandscape ? dims.height : dims.width
        let h = isLandscape ? dims.width : dims.height
        return max(0.3, w / max(1, h))
    }

    private func fittedSheetSize(aspectRatio: CGFloat, maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        let widthByHeight = maxHeight * aspectRatio
        if widthByHeight <= maxWidth {
            return CGSize(width: widthByHeight, height: maxHeight)
        } else {
            return CGSize(width: maxWidth, height: maxWidth / aspectRatio)
        }
    }

    private var paperMetaBadge: some View {
        HStack(spacing: 6) {
            Text(viewModel.settings.paperSize.shortName)
                .font(.caption2.weight(.bold))
            Text("•")
                .foregroundStyle(.tertiary)
            Text(viewModel.settings.colorMode.shortName)
                .font(.caption2.weight(.medium))
            if viewModel.settings.borderless {
                Text("• Без полей")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.blue)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .liquidGlassSurface(cornerRadius: 12)
    }

    private var pageScrubberBar: some View {
        let total = viewModel.totalSheetCount
        let current = viewModel.currentPreviewSheetIndex + 1

        return HStack(spacing: 12) {
            Button {
                guard viewModel.currentPreviewSheetIndex > 0 else { return }
                viewModel.currentPreviewSheetIndex -= 1
                viewModel.refreshPreview()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 32, height: 32)
            }
            .disabled(viewModel.currentPreviewSheetIndex <= 0)

            VStack(spacing: 2) {
                Text("Лист \(current) из \(total)")
                    .font(.caption.weight(.semibold).monospacedDigit())

                if total > 2 {
                    Slider(
                        value: Binding(
                            get: { Double(viewModel.currentPreviewSheetIndex) },
                            set: { newVal in
                                let intVal = Int(newVal.rounded())
                                if intVal != viewModel.currentPreviewSheetIndex {
                                    viewModel.currentPreviewSheetIndex = intVal
                                    viewModel.refreshPreview()
                                }
                            }
                        ),
                        in: 0...Double(max(1, total - 1)),
                        step: 1
                    )
                    .controlSize(.mini)
                }
            }

            Button {
                guard viewModel.currentPreviewSheetIndex < total - 1 else { return }
                viewModel.currentPreviewSheetIndex += 1
                viewModel.refreshPreview()
            } label: {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 32, height: 32)
            }
            .disabled(viewModel.currentPreviewSheetIndex >= total - 1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .liquidGlassSurface(cornerRadius: 18)
    }
}

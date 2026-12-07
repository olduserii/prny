import SwiftUI

/// iOS 26 / iOS 27 Liquid Glass surface modifier with automatic compile-time & runtime fallback
/// to specular ultraThinMaterial on Xcode 16 / iOS 18–25 SDKs so GitHub Actions always builds cleanly.
public struct GlassSurfaceModifier: ViewModifier {
    public let cornerRadius: CGFloat
    public let isInteractive: Bool
    public let tintColor: Color?

    @Environment(\.colorScheme) private var colorScheme

    public init(cornerRadius: CGFloat = 24, isInteractive: Bool = false, tintColor: Color? = nil) {
        self.cornerRadius = cornerRadius
        self.isInteractive = isInteractive
        self.tintColor = tintColor
    }

    @ViewBuilder
    public func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            let baseGlass: Glass = isInteractive ? Glass.regular.interactive() : Glass.regular
            let styledGlass: Glass = tintColor.map { baseGlass.tint($0.opacity(0.22)) } ?? baseGlass
            content
                .glassEffect(styledGlass, in: shape)
        } else {
            fallbackGlass(content)
        }
        #else
        fallbackGlass(content)
        #endif
    }

    @ViewBuilder
    private func fallbackGlass(_ content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background {
                ZStack {
                    shape.fill(.ultraThinMaterial)
                    if let tintColor {
                        shape.fill(tintColor.opacity(colorScheme == .dark ? 0.16 : 0.08))
                    }
                    shape.strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(colorScheme == .dark ? 0.34 : 0.78),
                                Color.white.opacity(colorScheme == .dark ? 0.08 : 0.18),
                                Color.white.opacity(colorScheme == .dark ? 0.16 : 0.42)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.0
                    )
                }
            }
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.32 : 0.07),
                radius: 16,
                x: 0,
                y: 8
            )
    }
}

public extension View {
    func liquidGlassSurface(
        cornerRadius: CGFloat = 24,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(GlassSurfaceModifier(cornerRadius: cornerRadius, isInteractive: interactive, tintColor: tint))
    }
}

/// Soft atmospheric backdrop designed to give Liquid Glass surfaces depth and refraction.
public struct AmbientMeshBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    public init() {}

    public var body: some View {
        ZStack {
            (colorScheme == .dark
                ? Color(red: 0.06, green: 0.08, blue: 0.12)
                : Color(red: 0.94, green: 0.96, blue: 0.99))
                .ignoresSafeArea()

            RadialGradient(
                colors: [
                    Color.blue.opacity(colorScheme == .dark ? 0.24 : 0.14),
                    Color.clear
                ],
                center: .topLeading,
                startRadius: 20,
                endRadius: 420
            )
            .ignoresSafeArea()

            RadialGradient(
                colors: [
                    Color.cyan.opacity(colorScheme == .dark ? 0.18 : 0.12),
                    Color.clear
                ],
                center: .bottomTrailing,
                startRadius: 20,
                endRadius: 380
            )
            .ignoresSafeArea()
        }
    }
}

/// Visual EcoTank vertical ink bottle/tank indicator matching Epson L3250's front C/M/Y/K tanks.
public struct InkTankGaugeView: View {
    public let tank: InkTankLevel

    public init(tank: InkTankLevel) {
        self.tank = tank
    }

    public var body: some View {
        VStack(spacing: 8) {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                    )

                if let level = tank.level {
                    GeometryReader { geo in
                        let fillHeight = max(8, geo.size.height * (CGFloat(level) / 100.0))
                        VStack {
                            Spacer(minLength: 0)
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            tank.color.swiftUIColor.opacity(0.82),
                                            tank.color.swiftUIColor
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .frame(height: fillHeight)
                                .padding(2)
                        }
                    }
                } else {
                    // EcoTank visual-only subtle indicator bar
                    VStack {
                        Spacer()
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(tank.color.swiftUIColor.opacity(0.28))
                            .frame(height: 22)
                            .padding(2)
                    }
                }

                // Glass tube vertical specular highlight
                HStack {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.white.opacity(0.28))
                        .frame(width: 4)
                        .padding(.vertical, 6)
                        .padding(.leading, 5)
                    Spacer()
                }
            }
            .frame(height: 76)

            VStack(spacing: 2) {
                Text(tank.color.shortCode)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)

                Text(tank.formattedPercentage)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(tank.isLow ? Color.orange : Color.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// Floating Liquid Glass live print progress pill shown while streaming pages to Epson L3250.
public struct ActivePrintProgressBanner: View {
    public let progress: ActivePrintProgress
    public let onCancel: () -> Void

    public init(progress: ActivePrintProgress, onCancel: @escaping () -> Void) {
        self.progress = progress
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "printer.filled.and.paper")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.blue)
                    .symbolEffect(.pulse, isActive: true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(progress.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    Text("\(progress.phase) • \(progress.protocolLabel)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Text(progress.percentageText)
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .contentTransition(.numericText())

                Button(role: .destructive, action: onCancel) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Отменить печать")
            }

            ProgressView(value: progress.progress)
                .tint(.blue)

            if progress.totalBytes > 0 {
                HStack {
                    Text("Передано: \(progress.formattedBytes)")
                    Spacer()
                    Text("Стр. \(progress.currentPage) из \(progress.totalPages)")
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .liquidGlassSurface(cornerRadius: 20, interactive: false, tint: .blue)
    }
}

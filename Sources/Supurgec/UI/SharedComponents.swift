import SwiftUI
import AppKit

/// macOS yerel cam/derinlik katmanı (NSVisualEffectView).
struct WindowVisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = material
        v.blendingMode = blendingMode
        v.state = .active
        v.appearance = NSAppearance(named: .darkAqua)
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
    }
}

/// Semantik Pro ikon rozeti (%12 opaklıkta yumuşak zemin kutusu ile).
struct SemanticIconBadge: View {
    let symbol: String
    let tint: Color
    var boxSize: CGFloat = 26
    var iconSize: CGFloat = 13
    var cornerRadius: CGFloat = 7

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(tint.opacity(0.12))
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(tint)
        }
        .frame(width: boxSize, height: boxSize)
    }
}

/// Uygulama içi marka logosu (yeni AppIcon.icns ile birebir uyumlu mini rozet).
struct AppBrandLogo: View {
    var size: CGFloat = 28

    var body: some View {
        if let appIcon = NSApp.applicationIconImage {
            Image(nsImage: appIcon)
                .resizable()
                .interpolation(.high)
                .frame(width: size, height: size)
        } else {
            SemanticIconBadge(
                symbol: "paintbrush.pointed.fill",
                tint: Theme.skyBlue,
                boxSize: size,
                iconSize: size * 0.5,
                cornerRadius: size * 0.25
            )
        }
    }
}

/// Birincil butonlar için derin macOS Pro mavisi (#0A84FF) + çok hafif üst parlaklık katmanı (gölgesiz).
struct ProPrimaryFill<S: InsettableShape>: View {
    let shape: S
    var isDisabled: Bool = false
    var isHovered: Bool = false

    var body: some View {
        shape
            .fill(isDisabled ? Theme.cardHoverFill : (isHovered ? Theme.accentBlueHover : Theme.primaryBtnBg))
            .overlay(
                shape.fill(
                    LinearGradient(
                        colors: [Color.white.opacity(isDisabled ? 0.0 : 0.11), Color.clear],
                        startPoint: .top,
                        endPoint: .center
                    )
                )
            )
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(isDisabled ? 0.08 : 0.24),
                            Color.white.opacity(isDisabled ? 0.05 : 0.06)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            )
    }
}

/// Hover durumunda #25252C'ye yükselen Raycast / macOS Pro kart yüzeyi (12px köşe, üst parlama kenarlık).
struct ProCardSurface: View {
    var cornerRadius: CGFloat = 12
    var isHovered: Bool = false
    var isSelected: Bool = false
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let fill: Color = isSelected
            ? Theme.selectedFill
            : (isHovered ? Theme.cardHoverFill : (reduceTransparency ? Theme.cardSolid : Theme.cardFill))

        shape
            .fill(fill)
            .overlay(
                Group {
                    if isSelected {
                        shape.strokeBorder(Theme.selectedStroke, lineWidth: 1)
                    } else {
                        shape.strokeBorder(Theme.cardRimGradient, lineWidth: 1)
                    }
                }
            )
    }
}

/// Yuvarlak birincil aksiyon butonu (#0A84FF + hafif üst parlaklık, gölgesiz, boştayken sıfır GPU tüketir).
struct OrbActionButton: View {
    let title: String
    var colors: [Color]
    var isBusy: Bool = false
    var isDisabled: Bool = false
    let action: () -> Void

    @ViewState private var spin = false
    @ViewState private var hovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .strokeBorder(Theme.skyBlue.opacity(isBusy ? 0.75 : 0.32), lineWidth: isBusy ? 1.8 : 1.0)
                    .frame(width: 92, height: 92)
                    .rotationEffect(.degrees(isBusy && spin ? 360 : 0))
                    .opacity(isDisabled ? 0.25 : 0.9)

                ProPrimaryFill(shape: Circle(), isDisabled: isDisabled, isHovered: hovered)
                    .frame(width: 78, height: 78)

                if isBusy {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .controlSize(.regular)
                        .tint(Theme.primaryBtnFg)
                } else {
                    Text(title)
                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                        .foregroundStyle(isDisabled ? Theme.subtleText : Theme.primaryBtnFg)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 6)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled || isBusy)
        .onHover { h in
            withAnimation(.easeOut(duration: 0.15)) { hovered = h }
        }
        .onChange(of: isBusy) { _, busy in
            if busy {
                spin = false
                withAnimation(.linear(duration: 1.8).repeatForever(autoreverses: false)) {
                    spin = true
                }
            } else {
                withAnimation(.easeOut(duration: 0.2)) { spin = false }
            }
        }
        .onAppear {
            if isBusy {
                withAnimation(.linear(duration: 1.8).repeatForever(autoreverses: false)) {
                    spin = true
                }
            }
        }
    }
}

/// Dengeli Pro ikon madalyonu (semantik %12 yumuşak zemin, sıfır neon gradyan, boştayken sıfır GPU harcar).
struct HeroMedallion: View {
    let symbol: String
    let colors: [Color]
    var scanning: Bool = false
    var size: CGFloat = 196

    @ViewState private var orbit = false

    var body: some View {
        let plate = size * 0.54
        let corner = plate * 0.26
        let tint = colors.first ?? Theme.skyBlue
        ZStack {
            Circle()
                .strokeBorder(tint.opacity(scanning ? 0.65 : 0.25), lineWidth: scanning ? 1.8 : 1.0)
                .frame(width: size * 0.75, height: size * 0.75)
                .rotationEffect(.degrees(scanning && orbit ? 360 : 0))

            Circle()
                .strokeBorder(Theme.cardStroke, style: StrokeStyle(lineWidth: 1, dash: [5, 7]))
                .frame(width: size * 0.88, height: size * 0.88)

            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(Theme.cardSolid)
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .fill(tint.opacity(0.12))
                )
                .frame(width: plate, height: plate)
                .overlay(
                    RoundedRectangle(cornerRadius: corner, style: .continuous)
                        .strokeBorder(Theme.cardRimGradient, lineWidth: 1)
                )

            Image(systemName: symbol)
                .font(.system(size: plate * 0.42, weight: .medium))
                .foregroundStyle(tint)
        }
        .frame(width: size, height: size)
        .onChange(of: scanning) { _, active in
            if active {
                orbit = false
                withAnimation(.linear(duration: 2.0).repeatForever(autoreverses: false)) {
                    orbit = true
                }
            } else {
                withAnimation(.easeOut(duration: 0.2)) { orbit = false }
            }
        }
        .onAppear {
            if scanning {
                withAnimation(.linear(duration: 2.0).repeatForever(autoreverses: false)) {
                    orbit = true
                }
            }
        }
    }
}

/// Saydamlığı Azalt ayarına uyumlu 12px köşeli, üst parlamalı Pro kart kapsayıcısı.
struct GlassCard<Content: View>: View {
    var padding: CGFloat = 16
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .background(ProCardSurface(cornerRadius: 12))
    }
}

/// Modül özellik satırı (%12 semantik zemin kutulu Pro ikon).
struct FeatureRow: View {
    let icon: String
    let color: Color
    let title: String
    let subtitle: String

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            SemanticIconBadge(symbol: icon, tint: color, boxSize: 32, iconSize: 15, cornerRadius: 8)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Theme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.system(size: 12.5))
                    .foregroundStyle(Theme.subtleText)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Özel onay kutusu (#0A84FF vurgu + net beyaz tik).
struct RoundCheckbox: View {
    @Binding var isOn: Bool
    var accent: Color = Theme.primaryBtnBg

    var body: some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) { isOn.toggle() }
        } label: {
            ZStack {
                Circle()
                    .fill(isOn ? Theme.primaryBtnBg : Color.white.opacity(0.06))
                    .frame(width: 20, height: 20)
                    .overlay(
                        Circle()
                            .strokeBorder(isOn ? Theme.skyBlue.opacity(0.55) : Color.white.opacity(0.18), lineWidth: 1.2)
                    )
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(Theme.primaryBtnFg)
                }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }
}

/// Dosyayı Finder'da gösterme ikonu.
struct RevealInFinderButton: View {
    let url: URL

    var body: some View {
        Button {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } label: {
            Image(systemName: "magnifyingglass.circle.fill")
                .font(.system(size: 15))
                .foregroundStyle(Theme.subtleText)
        }
        .buttonStyle(.plain)
        .help("Finder'da Göster")
    }
}

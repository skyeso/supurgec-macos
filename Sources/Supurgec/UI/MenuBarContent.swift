import AppKit
import CoreText

struct MenuBarContent: Equatable {
    /// Önbellek anahtarına her yönün yalnızca görünen metni ve nokta durumu girer.
    struct NetworkRate: Equatable {
        let text: String
        let isActive: Bool

        init(bytesPerSecond: Double) {
            let kb = max(0, bytesPerSecond) / 1024
            isActive = kb >= 1
            // Tam KB gösterimi, 1 KB/s altını yukarı yuvarlamaz.
            guard kb >= 1000 else {
                text = "\(Int(kb)) KB/s"
                return
            }

            // Birimi 1000 KB/s'de değiştir, MB hesabını ayrıntı görünümüyle aynı tut.
            let mb = kb / 1024
            if mb >= 1000 {
                text = String(format: "%.1f GB/s", mb / 1000)
            } else if (mb * 10).rounded() < 100 {
                text = String(format: "%.1f MB/s", mb)
            } else {
                text = String(format: "%.0f MB/s", mb)
            }
        }
    }

    enum Metric: Equatable {
        case cpu(String)
        case ram(String)
        case network(upload: NetworkRate, download: NetworkRate)
        case temperature(String)
        case disk(String)

        static func rates(upload: Double, download: Double) -> Self {
            .network(upload: NetworkRate(bytesPerSecond: upload), download: NetworkRate(bytesPerSecond: download))
        }

        var width: CGFloat {
            switch self {
            case .cpu: return Layout.cpu
            case .ram: return Layout.ram
            case .network: return Layout.network
            case .temperature: return Layout.temperature
            case .disk: return Layout.disk
            }
        }

        var description: String {
            switch self {
            case .cpu(let value): return "CPU \(value)"
            case .ram(let value): return "RAM \(value)"
            case .network(let up, let down): return "Yükleme \(up.text), indirme \(down.text)"
            case .temperature(let value): return "Sıcaklık \(value)"
            case .disk(let value): return "Boş disk \(value)"
            }
        }
    }

    let symbol: String?
    let metrics: [Metric]
    var showLabels = true
    static let standardWidth = Layout.cpu + Layout.gap + Layout.ram + Layout.ramNetworkGap + Layout.network

    private enum Layout {
        static let height: CGFloat = 24
        static let gap: CGFloat = 6
        static let ramNetworkGap: CGFloat = 8
        static let dot: CGFloat = 5
        static let dotGap: CGFloat = 3
        static let labelFont = NSFont.systemFont(ofSize: 7.5, weight: .bold)
        static let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .bold)
        // CPU ve RAM glifleri arasındaki boşluğu sütunları genişletmeden azalt.
        static let stackedTextScale: CGFloat = 1.15
        static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        static let unitFont = NSFont.systemFont(ofSize: 8.5, weight: .medium)
        static let singleFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)

        // 1× ekranda da tam piksellere sığan sütunları tüm ekranlarda aynı genişlikte tut.
        static let cpu = max(Line("CPU", font: labelFont).width, Line("%100", font: valueFont).width)
        static let ram = max(Line("RAM", font: labelFont).width, Line("99.9G", font: valueFont).width)
        static let network = dot + dotGap + ["999 KB/s", "108 MB/s", "999 MB/s", "9.9 MB/s", "1.0 GB/s", "9.9 GB/s"]
            .reduce(CGFloat.zero) { max($0, Line(rate: $1, color: .black).width) }
        static let temperature = Line("118°C", font: singleFont).width
        static let disk = Line("9999G", font: singleFont).width
    }

    private struct Line {
        let text: CTLine
        let bounds: CGRect
        var width: CGFloat { bounds.integral.width }

        init(_ string: String, font: NSFont) {
            self.init(NSAttributedString(
                string: string, attributes: [
                    .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
                ]
            ))
        }

        init(rate: String, color: NSColor) {
            let split = rate.firstIndex(of: " ") ?? rate.endIndex
            let string = NSMutableAttributedString(
                string: String(rate[..<split]), attributes: [.font: Layout.numberFont, .foregroundColor: color]
            )
            string.append(NSAttributedString(
                string: String(rate[split...]),
                attributes: [.font: Layout.unitFont, .foregroundColor: color.withAlphaComponent(0.70)]
            ))
            self.init(string)
        }

        private init(_ string: NSAttributedString) {
            text = CTLineCreateWithAttributedString(string)
            bounds = CTLineGetBoundsWithOptions(text, .useGlyphPathBounds)
        }

        func draw(in context: CGContext, color: NSColor, frame: CGRect,
                  verticalScale: CGFloat = 1, rightAligned: Bool = false) {
            let scale = context.ctm.a
            let fit = min(1, frame.width / width)
            let x = rightAligned ? frame.maxX - bounds.maxX * fit : frame.midX - bounds.midX * fit
            let y = frame.midY - bounds.midY * verticalScale
            // Metnin başlangıcını ve taban çizgisini ekranın piksel ızgarasına oturt.
            let originX = (x * scale).rounded(rightAligned ? .down : .toNearestOrAwayFromZero) / scale
            let originY = (y * scale).rounded() / scale
            context.saveGState()
            context.clip(to: frame)
            context.translateBy(x: originX, y: originY)
            context.scaleBy(x: fit, y: verticalScale)
            context.textPosition = .zero
            context.setFillColor(color.cgColor)
            CTLineDraw(text, context)
            context.restoreGState()
        }
    }

    private func draw(_ metric: Metric, in context: CGContext, column: CGRect, color: NSColor) {
        func value(_ text: String, label: String) {
            var valueFrame = column
            if showLabels {
                let stack = column.insetBy(dx: 0, dy: 1)
                let labelFrame = stack.divided(atDistance: 9, from: .maxYEdge).slice
                valueFrame = stack.divided(atDistance: 12.5, from: .minYEdge).slice
                Line(label, font: Layout.labelFont).draw(
                    in: context, color: color.withAlphaComponent(0.8), frame: labelFrame,
                    verticalScale: Layout.stackedTextScale
                )
            }
            Line(text, font: Layout.valueFont).draw(
                in: context, color: color, frame: valueFrame, verticalScale: showLabels ? Layout.stackedTextScale : 1
            )
        }

        switch metric {
        case .cpu(let text): value(text, label: "CPU")
        case .ram(let text): value(text, label: "RAM")
        case .temperature(let text), .disk(let text):
            Line(text, font: Layout.singleFont).draw(in: context, color: color, frame: column)
        case .network(let upload, let download):
            // Küçük birimlerin sağ kenarında ek kalınlaştırma olmasın.
            context.saveGState()
            defer { context.restoreGState() }
            context.setShouldSmoothFonts(false)

            func rate(_ speed: NetworkRate, row: CGRect, dotColor: NSColor) {
                let fill = speed.isActive ? dotColor : color.withAlphaComponent(0.28)
                context.setFillColor(fill.cgColor)
                // Noktayı sütunun soluna sabitle, /s uzantısı yerine rakamların merkezine hizala.
                context.fillEllipse(in: CGRect(x: row.minX, y: row.midY + 1 - Layout.dot / 2,
                                               width: Layout.dot, height: Layout.dot))
                let frame = row.divided(atDistance: Layout.dot + Layout.dotGap, from: .minXEdge).remainder
                Line(rate: speed.text, color: color).draw(
                    in: context, color: color, frame: frame, verticalScale: 1.1, rightAligned: true
                )
            }

            let block = column.insetBy(dx: 0, dy: 1)
            let rows = block.divided(atDistance: block.height / 2, from: .maxYEdge)
            rate(upload, row: rows.slice, dotColor: NSColor(srgbRed: 1, green: 0.23, blue: 0.19, alpha: 1))
            rate(download, row: rows.remainder, dotColor: NSColor(srgbRed: 0.05, green: 0.49, blue: 1, alpha: 1))
        }
    }

    @MainActor
    func makeImage(dark: Bool, scale: CGFloat) -> NSImage {
        let color: NSColor = dark ? .white : .black
        let iconName = symbol ?? (metrics.isEmpty ? MenuBarIconChoice.broom.symbolName : nil)
        let icon = iconName.flatMap {
            NSImage(systemSymbolName: $0, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .medium).applying(.init(paletteColors: [color])))
        }

        let start = (icon?.size.width ?? 0) + (icon != nil && !metrics.isEmpty ? 4 : 0)
        func gap(before index: Int) -> CGFloat {
            guard index > 0 else { return 0 }
            if case .ram = metrics[index - 1], case .network = metrics[index] { return Layout.ramNetworkGap }
            return Layout.gap
        }
        let width = metrics.indices.reduce(start) { $0 + gap(before: $1) + metrics[$1].width }
        let size = NSSize(width: width, height: Layout.height)
        let image = NSImage(size: size)
        image.isTemplate = false
        image.accessibilityDescription = (["Süpürgeç"] + metrics.map(\.description)).joined(separator: ", ")

        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int((size.width * scale).rounded()), pixelsHigh: Int((size.height * scale).rounded()),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return image }
        bitmap.size = size
        guard let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return image }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = graphics
        if let icon {
            icon.draw(at: NSPoint(x: 0, y: (size.height - icon.size.height) / 2), from: .zero,
                      operation: .sourceOver, fraction: 1)
        }
        var x = start
        for (index, metric) in metrics.enumerated() {
            let column = CGRect(x: x + gap(before: index), y: 0, width: metric.width, height: size.height)
            draw(metric, in: graphics.cgContext, column: column, color: color)
            x = column.maxX
        }
        image.addRepresentation(bitmap)
        return image
    }
}

/// Metin, trafik noktaları, ekran ölçeği veya tema değiştiğinde yeniden çiz.
@MainActor
final class MenuBarImageCache {
    private var last: (content: MenuBarContent, dark: Bool, scale: CGFloat, image: NSImage)?

    func image(for content: MenuBarContent, dark: Bool, scale: CGFloat) -> NSImage {
        if let last, last.content == content, last.dark == dark, last.scale == scale { return last.image }
        let image = content.makeImage(dark: dark, scale: scale)
        last = (content, dark, scale, image)
        return image
    }
}

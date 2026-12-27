import AppKit
import Testing
@testable import Supurgec

struct MenuBarContentTests {
    private let kb = 1024.0
    private let mb = 1_048_576.0

    @Test func networkFormat() {
        let cases: [(Double, String)] = [
            (-1, "0 KB/s"), (0, "0 KB/s"), (kb - 1, "0 KB/s"), (kb, "1 KB/s"),
            (24 * kb, "24 KB/s"), (571 * kb, "571 KB/s"), (999 * kb, "999 KB/s"),
            (1000 * kb - 1, "999 KB/s"), (1000 * kb, "1.0 MB/s"), (mb, "1.0 MB/s"),
            (5.5 * mb, "5.5 MB/s"), (9.9 * mb, "9.9 MB/s"), (9.99 * mb, "10 MB/s"),
            (10 * mb, "10 MB/s"), (96.8 * mb, "97 MB/s"), (108 * mb, "108 MB/s"),
            (999 * mb, "999 MB/s"), (1000 * mb, "1.0 GB/s"), (1200 * mb, "1.2 GB/s")
        ]
        for (bytes, expected) in cases {
            let rate = MenuBarContent.NetworkRate(bytesPerSecond: bytes)
            #expect(rate.text == expected)
            #expect(rate.isActive == (expected != "0 KB/s"))
        }
        let metric = MenuBarContent.Metric.rates(upload: 571 * kb, download: 108 * mb)
        #expect(metric.description == "Yükleme 571 KB/s, indirme 108 MB/s")
    }

    @Test func activityStartsAtOneKilobytePerSecond() {
        for bytes in [kb - 0.1, kb, kb + 0.1] {
            let rate = MenuBarContent.NetworkRate(bytesPerSecond: bytes)
            #expect(rate.isActive == (bytes >= kb))
            #expect(rate.text == (rate.isActive ? "1 KB/s" : "0 KB/s"))
        }
    }

    @Test @MainActor func fixedColumnsWithoutOuterPadding() throws {
        let cases: [[MenuBarContent.Metric]] = [
            [.cpu("%9"), .ram("9.9G"), .rates(upload: 0, download: kb)],
            [.cpu("%10"), .ram("10.4G"), .rates(upload: 999 * kb, download: 5.5 * mb)],
            [.cpu("%100"), .ram("99.9G"), .rates(upload: 9.99 * mb, download: 12 * mb)],
            [.cpu("%11"), .ram("10.4G"), .rates(upload: 108 * mb, download: 999 * mb)],
            [.cpu("%11"), .ram("119.4G"), .rates(upload: 1024 * mb, download: 9999 * mb)]
        ]
        let widths = cases[0].map(\.width)
        for metrics in cases {
            #expect(metrics.map(\.width) == widths)
            let image = MenuBarContent(symbol: nil, metrics: metrics).makeImage(dark: true, scale: 2)
            #expect(image.size.width == MenuBarContent.standardWidth)
            #expect(image.size.width == widths.reduce(0, +) + 6 + 8)
            #expect(image.size.height == 24)
            #expect(!image.isTemplate)
            let bitmap = try #require(image.representations.first as? NSBitmapImageRep)
            #expect(bitmap.pixelsHigh == 48)
            #expect(CGFloat(bitmap.pixelsWide) == image.size.width * 2)
            for (x, spacing) in [(widths[0], 6), (widths[0] + 6 + widths[1], 8)] {
                let gap = Int(x * 2)..<Int((x + CGFloat(spacing)) * 2)
                #expect(ink(bitmap, x: gap, y: 0..<bitmap.pixelsHigh).isNull)
            }
            let pixels = ink(bitmap, x: 0..<bitmap.pixelsWide, y: 0..<bitmap.pixelsHigh)
            #expect(pixels.minY > 0 && pixels.maxY < CGFloat(bitmap.pixelsHigh))
            #expect(CGFloat(bitmap.pixelsWide) - pixels.maxX <= 1)
            if metrics[0] == .cpu("%100") { #expect(pixels.minX <= 1) }
        }
    }

    @Test @MainActor func networkRowsAreCenteredAndRightAligned() throws {
        let metric = MenuBarContent.Metric.rates(upload: kb, download: 108 * mb)
        for scale in [1, 2] {
            let image = MenuBarContent(symbol: nil, metrics: [metric]).makeImage(dark: false, scale: CGFloat(scale))
            let bitmap = try #require(image.representations.first as? NSBitmapImageRep)
            let rowHeight = 12 * scale
            let dotWidth = 5 * scale
            let text = (8 * scale)..<bitmap.pixelsWide
            let top = ink(bitmap, x: text, y: 0..<rowHeight)
            let bottom = ink(bitmap, x: text, y: rowHeight..<bitmap.pixelsHigh)
            try #require(!top.isNull && !bottom.isNull)
            let gap = bottom.minY - top.maxY
            #expect(gap >= 0 && gap <= CGFloat(scale))
            #expect(top.minY > 0 && top.minY <= CGFloat(scale))
            let bottomMargin = CGFloat(bitmap.pixelsHigh) - bottom.maxY
            #expect(bottomMargin > 0 && bottomMargin <= CGFloat(scale))
            #expect(top.width < bottom.width)
            #expect(top.maxX == bottom.maxX)
            #expect(top.maxX == CGFloat(bitmap.pixelsWide))
            for (index, line) in [top, bottom].enumerated() {
                let start = index * rowHeight
                let rows = start..<(start + rowHeight)
                let dot = ink(bitmap, x: 0..<(8 * scale), y: rows)
                let digits = ink(bitmap, x: text.lowerBound..<(bitmap.pixelsWide - 20 * scale), y: rows)
                #expect(dot.minX == 0)
                #expect(dot.width == CGFloat(dotWidth) && dot.height == CGFloat(dotWidth))
                #expect(abs(dot.midY - digits.midY) <= 0.5)
                #expect(line.height >= CGFloat(10 * scale))
            }
        }
    }

    @Test @MainActor func networkTextContrastAndFixedDots() throws {
        for dark in [false, true] {
            for speed in [0, 10 * kb, 523 * kb, 999 * kb, 5.5 * mb, 108 * mb, 999 * mb, 1000 * mb] {
                let metric = MenuBarContent.Metric.rates(upload: speed, download: speed)
                let image = MenuBarContent(symbol: nil, metrics: [metric]).makeImage(dark: dark, scale: 2)
                let bitmap = try #require(image.representations.first as? NSBitmapImageRep)
                let row = 0..<24
                let dotEnd = 10
                for y in [0..<24, 24..<48] {
                    let dot = ink(bitmap, x: 0..<16, y: y)
                    #expect(dot.minX == 0 && dot.maxX == CGFloat(dotEnd))
                }
                let text = ink(bitmap, x: dotEnd..<bitmap.pixelsWide, y: row)
                #expect(text.minX - CGFloat(dotEnd) >= 6)
                if speed == 999 * mb { #expect(text.minX - CGFloat(dotEnd) <= 8) }
                #expect(text.maxX == CGFloat(bitmap.pixelsWide))

                // Son 18 pt yalnızca birim içerir. Sayı ve birimin en koyu piksellerini karşılaştır.
                let unitStart = bitmap.pixelsWide - 36
                func peakAlpha(_ columns: Range<Int>) -> CGFloat {
                    var peak: CGFloat = 0
                    for x in columns {
                        for y in row {
                            peak = max(peak, bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0)
                        }
                    }
                    return peak
                }
                #expect(peakAlpha(dotEnd..<unitStart) > 0.98)
                #expect((0.68...0.72).contains(peakAlpha(unitStart..<bitmap.pixelsWide)))
            }
        }
    }

    @Test @MainActor func displayScaleChangesPixelsWithoutChangingLayout() throws {
        let content = MenuBarContent(symbol: nil, metrics: [
            .cpu("%100"), .ram("99.9G"), .rates(upload: 999 * kb, download: 999 * mb)
        ])
        let cache = MenuBarImageCache()
        let original = cache.image(for: content, dark: true, scale: 1)
        for scale in [1, 2] {
            let image = cache.image(for: content, dark: true, scale: CGFloat(scale))
            #expect((image === original) == (scale == 1))
            #expect(image.size == original.size)
            let bitmap = try #require(image.representations.first as? NSBitmapImageRep)
            #expect(bitmap.pixelsWide == Int(MenuBarContent.standardWidth) * scale)
            #expect(bitmap.pixelsHigh == 24 * scale)
            var x = 0
            for metric in content.metrics.prefix(2) {
                let end = x + Int(metric.width) * scale
                let label = ink(bitmap, x: x..<end, y: 0..<(10 * scale))
                let value = ink(bitmap, x: x..<end, y: (10 * scale)..<bitmap.pixelsHigh)
                #expect(label.minY > 0 && label.minY <= CGFloat(2 * scale) + 1)
                #expect(value.maxY < CGFloat(bitmap.pixelsHigh))
                #expect(CGFloat(bitmap.pixelsHigh) - value.maxY <= CGFloat(2 * scale) + 1)
                #expect(value.height >= CGFloat(9 * scale))
                #expect(label.maxY < value.minY)
                #expect(value.minY - label.maxY <= CGFloat(3 * scale))
                x = end + 6 * scale
            }
        }
    }

    @Test @MainActor func colorsAndLabels() throws {
        let content = MenuBarContent(symbol: nil, metrics: [.cpu("%9"), .ram("10.4G"), .rates(upload: 108 * mb, download: 999 * mb)])
        for dark in [true, false] {
            let image = content.makeImage(dark: dark, scale: 2)
            let bitmap = try #require(image.representations.first as? NSBitmapImageRep)
            let dotX = bitmap.pixelsWide - Int(content.metrics[2].width * 2) + 5
            let red = try #require(bitmap.colorAt(x: dotX, y: 11))
            let blue = try #require(bitmap.colorAt(x: dotX, y: 33))
            #expect(red.redComponent > 0.9 && red.blueComponent < 0.3)
            #expect(blue.blueComponent > 0.9 && blue.redComponent < 0.3)

            var x = 0
            for metric in content.metrics.prefix(2) {
                let end = x + Int(metric.width * 2)
                var labelAlpha: CGFloat = 0
                var valueAlpha: CGFloat = 0
                var textColor: NSColor?
                for y in 0..<bitmap.pixelsHigh {
                    for pixel in x..<end {
                        guard let color = bitmap.colorAt(x: pixel, y: y) else { continue }
                        if y < 20 {
                            labelAlpha = max(labelAlpha, color.alphaComponent)
                        } else if color.alphaComponent > valueAlpha {
                            valueAlpha = color.alphaComponent
                            textColor = color
                        }
                    }
                }
                #expect(labelAlpha >= 0.75 && labelAlpha <= 0.81)
                #expect(valueAlpha > 0.95)
                let color = try #require(textColor)
                #expect(abs(color.redComponent - (dark ? 1 : 0)) < 0.05)
                x = end + 12
            }
        }
    }

    @Test @MainActor func dotsChangeIndependentlyAtOneKilobytePerSecond() throws {
        for dark in [false, true] {
            let cache = MenuBarImageCache()
            func image(_ upload: Double, _ download: Double) -> NSImage {
                let content = MenuBarContent(symbol: nil, metrics: [.rates(upload: upload, download: download)])
                return cache.image(for: content, dark: dark, scale: 2)
            }
            let idle = image(0, 0)
            #expect(idle === image(kb - 1, kb - 1))
            let uploading = image(kb, 0)
            #expect(uploading !== idle)
            #expect(uploading === image(kb + 1, 0))
            let both = image(kb, kb)
            #expect(both !== uploading)
            let downloading = image(0, kb)
            #expect(downloading !== both)
            #expect(image(0, 0) !== downloading)

            for (rendered, up, down) in [(idle, false, false), (uploading, true, false),
                                         (both, true, true), (downloading, false, true)] {
                let bitmap = try #require(rendered.representations.first as? NSBitmapImageRep)
                let dotX = 5
                for (y, active) in [(11, up), (33, down)] {
                    let dot = try #require(bitmap.colorAt(x: dotX, y: y))
                    if active {
                        #expect(dot.alphaComponent > 0.95)
                        if y == 11 {
                            #expect(dot.redComponent > 0.9 && dot.blueComponent < 0.3)
                        } else {
                            #expect(dot.blueComponent > 0.9 && dot.redComponent < 0.3)
                        }
                    } else {
                        #expect((0.25...0.30).contains(dot.alphaComponent))
                        #expect(abs(dot.redComponent - (dark ? 1 : 0)) < 0.05)
                        #expect(dot.redComponent == dot.blueComponent && dot.redComponent == dot.greenComponent)
                    }
                }
            }
        }
    }

    private func ink(_ bitmap: NSBitmapImageRep, x: Range<Int>, y: Range<Int>) -> CGRect {
        var bounds = CGRect.null
        for row in y {
            for col in x where (bitmap.colorAt(x: col, y: row)?.alphaComponent ?? 0) > 0 {
                bounds = bounds.union(CGRect(x: col, y: row, width: 1, height: 1))
            }
        }
        return bounds
    }
}

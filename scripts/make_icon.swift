import AppKit
import CoreGraphics

let outPath = CommandLine.arguments[1]
let outURL = URL(fileURLWithPath: outPath)
try? FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)

let chunks: [(String, Int, Int)] = [
    ("icp4", 16, 1), ("ic11", 16, 2),
    ("icp5", 32, 1), ("ic12", 32, 2),
    ("ic07", 128, 1), ("ic13", 128, 2),
    ("ic08", 256, 1), ("ic14", 256, 2),
    ("ic09", 512, 1), ("ic10", 512, 2),
]

/// Apple macOS uygulama ikonu oranlarında sürekli-eğri (squircle) yol üretir.
func squirclePath(in rect: NSRect, radiusRatio: CGFloat = 0.226) -> NSBezierPath {
    let r = min(rect.width, rect.height) * radiusRatio
    let path = NSBezierPath()
    let minX = rect.minX, maxX = rect.maxX
    let minY = rect.minY, maxY = rect.maxY
    let c = r * 0.62

    path.move(to: NSPoint(x: minX + r, y: maxY))
    path.line(to: NSPoint(x: maxX - r, y: maxY))
    path.curve(to: NSPoint(x: maxX, y: maxY - r),
               controlPoint1: NSPoint(x: maxX - r + c, y: maxY),
               controlPoint2: NSPoint(x: maxX, y: maxY - r + c))
    path.line(to: NSPoint(x: maxX, y: minY + r))
    path.curve(to: NSPoint(x: maxX - r, y: minY),
               controlPoint1: NSPoint(x: maxX, y: minY + r - c),
               controlPoint2: NSPoint(x: maxX - r + c, y: minY))
    path.line(to: NSPoint(x: minX + r, y: minY))
    path.curve(to: NSPoint(x: minX, y: minY + r),
               controlPoint1: NSPoint(x: minX + r - c, y: minY),
               controlPoint2: NSPoint(x: minX, y: minY + r - c))
    path.line(to: NSPoint(x: minX, y: maxY - r))
    path.curve(to: NSPoint(x: minX + r, y: maxY),
               controlPoint1: NSPoint(x: minX, y: maxY - r + c),
               controlPoint2: NSPoint(x: minX + r - c, y: maxY))
    path.close()
    return path
}

func renderPNG(pt: Int, scale: Int) -> Data {
    let px = pt * scale
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: px, height: px)

    NSGraphicsContext.saveGraphicsState()
    let nsCtx = NSGraphicsContext(bitmapImageRep: rep)!
    nsCtx.imageInterpolation = .high
    NSGraphicsContext.current = nsCtx
    let cg = nsCtx.cgContext
    let cs = CGColorSpaceCreateDeviceRGB()

    // 1. Resmi macOS Dock ızgarası (%9.765 kenar boşluğu: 1024 içinde 824px squircle)
    let inset = s * 0.09765
    let bodyRect = NSRect(x: inset, y: inset, width: s - 2 * inset, height: s - 2 * inset)
    let bodyPath = squirclePath(in: bodyRect, radiusRatio: 0.226)

    // Dock uyumlu yumuşak alt gölge
    NSGraphicsContext.saveGraphicsState()
    let dropShadow = NSShadow()
    dropShadow.shadowOffset = NSSize(width: 0, height: -s * 0.013)
    dropShadow.shadowBlurRadius = s * 0.027
    dropShadow.shadowColor = NSColor(deviceWhite: 0.0, alpha: 0.44)
    dropShadow.set()
    NSColor(deviceRed: 18 / 255, green: 18 / 255, blue: 21 / 255, alpha: 1.0).setFill()
    bodyPath.fill()
    NSGraphicsContext.restoreGraphicsState()

    // 2. Gövde içi katmanlar (squircle içine kırpılmış)
    NSGraphicsContext.saveGraphicsState()
    bodyPath.addClip()

    // Derin Pro Grafit Zemin (#20222A -> #14151A -> #0D0E12)
    let bgGrad = NSGradient(colors: [
        NSColor(deviceRed: 32 / 255, green: 34 / 255, blue: 42 / 255, alpha: 1.0),
        NSColor(deviceRed: 20 / 255, green: 21 / 255, blue: 26 / 255, alpha: 1.0),
        NSColor(deviceRed: 13 / 255, green: 14 / 255, blue: 18 / 255, alpha: 1.0),
    ], atLocations: [0.0, 0.54, 1.0], colorSpace: .deviceRGB)!
    bgGrad.draw(in: bodyRect, angle: -90)

    // Üst-merkez sakin macOS Pro mavisi (#0A84FF / #38BDF8) ortam ışığı
    let glowCenter = CGPoint(x: s * 0.50, y: s * 0.72)
    if let radial = CGGradient(
        colorsSpace: cs,
        colors: [
            CGColor(red: 10 / 255, green: 132 / 255, blue: 255 / 255, alpha: 0.24),
            CGColor(red: 56 / 255, green: 189 / 255, blue: 248 / 255, alpha: 0.07),
            CGColor(red: 18 / 255, green: 18 / 255, blue: 21 / 255, alpha: 0.0),
        ] as CFArray,
        locations: [0.0, 0.50, 1.0]
    ) {
        cg.drawRadialGradient(
            radial,
            startCenter: glowCenter,
            startRadius: 0,
            endCenter: glowCenter,
            endRadius: bodyRect.width * 0.68,
            options: [.drawsAfterEndLocation]
        )
    }

    // 3. Orta Yükseltilmiş Pro Kadran Plakası (#24262E -> #17181E)
    let center = CGPoint(x: s * 0.5, y: s * 0.5)
    let dialRadius = bodyRect.width * 0.328
    let dialRect = NSRect(
        x: center.x - dialRadius,
        y: center.y - dialRadius,
        width: dialRadius * 2,
        height: dialRadius * 2
    )
    let dialPath = NSBezierPath(ovalIn: dialRect)

    NSGraphicsContext.saveGraphicsState()
    let dialShadow = NSShadow()
    dialShadow.shadowOffset = NSSize(width: 0, height: -s * 0.011)
    dialShadow.shadowBlurRadius = s * 0.024
    dialShadow.shadowColor = NSColor(deviceWhite: 0.0, alpha: 0.52)
    dialShadow.set()
    NSColor(deviceRed: 24 / 255, green: 25 / 255, blue: 31 / 255, alpha: 1.0).setFill()
    dialPath.fill()
    NSGraphicsContext.restoreGraphicsState()

    let dialGrad = NSGradient(colors: [
        NSColor(deviceRed: 37 / 255, green: 39 / 255, blue: 47 / 255, alpha: 1.0),
        NSColor(deviceRed: 22 / 255, green: 23 / 255, blue: 29 / 255, alpha: 1.0),
    ], atLocations: [0.0, 1.0], colorSpace: .deviceRGB)!
    dialGrad.draw(in: dialPath, angle: -90)

    // Kadran üst-parlamalı ince iç çerçevesi
    cg.saveGState()
    cg.addEllipse(in: dialRect.insetBy(dx: max(0.5, s * 0.003), dy: max(0.5, s * 0.003)))
    cg.setLineWidth(max(1.0, s * 0.006))
    cg.replacePathWithStrokedPath()
    cg.clip()
    if let dialRimGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.16),
            CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.04),
        ] as CFArray,
        locations: [0.0, 1.0]
    ) {
        cg.drawLinearGradient(
            dialRimGrad,
            start: CGPoint(x: center.x, y: dialRect.maxY),
            end: CGPoint(x: center.x, y: dialRect.minY),
            options: []
        )
    }
    cg.restoreGState()

    // 4. Hassas Sistem/Performans Halkası (#0A84FF -> #38BDF8)
    let ringRadius = bodyRect.width * 0.386
    let ringWidth = max(1.6, s * 0.025)

    // Pasif iz halkası
    cg.saveGState()
    cg.setStrokeColor(CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.055))
    cg.setLineWidth(ringWidth)
    cg.setLineCap(.round)
    cg.addArc(center: center, radius: ringRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
    cg.strokePath()
    cg.restoreGState()

    // Aktif buz mavisi süpürme yayı (232° akıcı yay)
    let startAng = CGFloat(216.0 * .pi / 180.0)
    let endAng = CGFloat(-36.0 * .pi / 180.0)
    cg.saveGState()
    cg.addArc(center: center, radius: ringRadius, startAngle: startAng, endAngle: endAng, clockwise: true)
    cg.setLineWidth(ringWidth)
    cg.setLineCap(.round)
    cg.replacePathWithStrokedPath()
    cg.clip()

    if let arcGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            CGColor(red: 10 / 255, green: 132 / 255, blue: 255 / 255, alpha: 0.30),
            CGColor(red: 10 / 255, green: 132 / 255, blue: 255 / 255, alpha: 0.96),
            CGColor(red: 56 / 255, green: 189 / 255, blue: 248 / 255, alpha: 1.0),
        ] as CFArray,
        locations: [0.0, 0.52, 1.0]
    ) {
        cg.drawLinearGradient(
            arcGrad,
            start: CGPoint(x: center.x - ringRadius, y: center.y - ringRadius * 0.5),
            end: CGPoint(x: center.x + ringRadius, y: center.y + ringRadius * 0.5),
            options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        )
    }
    cg.restoreGState()

    // Yay ucunda parlak odak noktası
    if px >= 64 {
        let tipX = center.x + cos(endAng) * ringRadius
        let tipY = center.y + sin(endAng) * ringRadius
        let dotR = ringWidth * 0.32
        cg.saveGState()
        cg.setFillColor(CGColor(red: 245 / 255, green: 251 / 255, blue: 255 / 255, alpha: 0.96))
        cg.fillEllipse(in: CGRect(x: tipX - dotR, y: tipY - dotR, width: dotR * 2, height: dotR * 2))
        cg.restoreGState()
    }

    // 5. Merkez Sembol: Yumuşak 3B gölgeli Net Beyaz -> Buz Mavisi Fırça
    if let base = NSImage(systemSymbolName: "paintbrush.pointed.fill", accessibilityDescription: nil),
       let sym = base.withSymbolConfiguration(.init(pointSize: s * 0.315, weight: .semibold)) {
        let symSize = sym.size
        let drawRect = NSRect(
            x: center.x - symSize.width * 0.49,
            y: center.y - symSize.height * 0.50,
            width: symSize.width,
            height: symSize.height
        )

        let tinted = NSImage(size: symSize, flipped: false) { r in
            sym.draw(in: r)
            let g = NSGradient(colors: [
                NSColor(deviceRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
                NSColor(deviceRed: 222 / 255, green: 242 / 255, blue: 255 / 255, alpha: 1.0),
            ], atLocations: [0.0, 1.0], colorSpace: .deviceRGB)!
            g.draw(in: r, angle: -90)
            return true
        }
        let finalGlyph = NSImage(size: symSize, flipped: false) { r in
            sym.draw(in: r)
            tinted.draw(in: r, from: .zero, operation: .sourceIn, fraction: 1.0)
            return true
        }

        NSGraphicsContext.saveGraphicsState()
        let glyphShadow = NSShadow()
        glyphShadow.shadowOffset = NSSize(width: 0, height: -s * 0.011)
        glyphShadow.shadowBlurRadius = s * 0.022
        glyphShadow.shadowColor = NSColor(deviceWhite: 0.0, alpha: 0.48)
        glyphShadow.set()
        finalGlyph.draw(in: drawRect)
        NSGraphicsContext.restoreGraphicsState()
    }

    // Sol üst boş kadranda zarif buz mavisi ışıltı yıldızı (fırçayla asla çakışmaz)
    if px >= 64,
       let spBase = NSImage(systemSymbolName: "sparkle", accessibilityDescription: nil),
       let spSym = spBase.withSymbolConfiguration(.init(pointSize: s * 0.072, weight: .bold)) {
        let spSize = spSym.size
        let spImg = NSImage(size: spSize, flipped: false) { r in
            spSym.draw(in: r)
            NSColor(deviceRed: 56 / 255, green: 189 / 255, blue: 248 / 255, alpha: 0.92).set()
            r.fill(using: .sourceAtop)
            return true
        }
        let spRect = NSRect(
            x: center.x - dialRadius * 0.40 - spSize.width / 2,
            y: center.y + dialRadius * 0.36 - spSize.height / 2,
            width: spSize.width,
            height: spSize.height
        )
        spImg.draw(in: spRect)
    }

    // 6. Sıfır boşluklu dış Squircle cam kenar parlaması (tam sınıra oturan iç stroke)
    cg.saveGState()
    cg.addPath(bodyPath.cgPath)
    cg.setLineWidth(max(1.5, s * 0.015))
    cg.replacePathWithStrokedPath()
    cg.clip()
    if let rimGrad = CGGradient(
        colorsSpace: cs,
        colors: [
            CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.24),
            CGColor(red: 56 / 255, green: 189 / 255, blue: 248 / 255, alpha: 0.09),
            CGColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.05),
        ] as CFArray,
        locations: [0.0, 0.45, 1.0]
    ) {
        cg.drawLinearGradient(
            rimGrad,
            start: CGPoint(x: s * 0.5, y: bodyRect.maxY),
            end: CGPoint(x: s * 0.5, y: bodyRect.minY),
            options: []
        )
    }
    cg.restoreGState()

    NSGraphicsContext.restoreGraphicsState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

func appendUInt32BE(_ v: UInt32, to data: inout Data) {
    var be = v.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

var body = Data()
for (tag, pt, scale) in chunks {
    let png = renderPNG(pt: pt, scale: scale)
    body.append(contentsOf: tag.utf8)
    appendUInt32BE(UInt32(8 + png.count), to: &body)
    body.append(png)
    if tag == "ic09" && CommandLine.arguments.count > 2 {
        try? png.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    }
}

var icns = Data("icns".utf8)
appendUInt32BE(UInt32(8 + body.count), to: &icns)
icns.append(body)
try! icns.write(to: outURL)
print("icns ok (\(icns.count) bayt)")

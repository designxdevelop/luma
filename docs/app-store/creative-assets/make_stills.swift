// Generates Luma promo stills at 1080x1920 from real demo-mode screenshots and official Apple bezels.
// Usage: swift make_stills.swift <assets_dir> <screens_dir> <bezel_dir>

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let W = 1080
let H = 1920
let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

let assetsDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "."
let screensDir = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "."
let bezelDir = CommandLine.arguments.count > 3 ? NSString(string: CommandLine.arguments[3]).expandingTildeInPath : NSString(string: "~/Library/Caches/luma-apple-bezels").expandingTildeInPath

func cgColor(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: srgb, components: [
        CGFloat((hex >> 16) & 255) / 255.0,
        CGFloat((hex >> 8) & 255) / 255.0,
        CGFloat(hex & 255) / 255.0,
        alpha,
    ])!
}

func nsColor(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255.0,
            green: CGFloat((hex >> 8) & 255) / 255.0,
            blue: CGFloat(hex & 255) / 255.0,
            alpha: alpha)
}

func loadCGImage(_ path: String) -> CGImage {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        fatalError("failed to load image: \(path)")
    }
    return img
}

func savePNG(_ image: CGImage, to path: String) {
    guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        fatalError("could not create image destination: \(path)")
    }
    CGImageDestinationAddImage(dest, image, nil)
    guard CGImageDestinationFinalize(dest) else { fatalError("failed to save: \(path)") }
}

/// Official Apple product bezel with pixel-exact interior screen cutout.
struct BezelTemplate {
    let image: CGImage
    let width: Int
    let height: Int
    let screenRect: CGRect
    let interiorMask: CGImage

    init(path: String) {
        let img = loadCGImage(path)
        self.image = img
        let w = img.width
        let h = img.height
        self.width = w
        self.height = h

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                            space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))

        let total = w * h
        var inside = [UInt8](repeating: 0, count: total)
        var queue = [Int]()
        queue.reserveCapacity(total / 2)
        let startIdx = (h / 2) * w + (w / 2)
        inside[startIdx] = 1
        queue.append(startIdx)
        var minX = w, maxX = 0, minY = h, maxY = 0
        var head = 0
        while head < queue.count {
            let idx = queue[head]
            head += 1
            let x = idx % w
            let y = idx / w
            if x < minX { minX = x }
            if x > maxX { maxX = x }
            if y < minY { minY = y }
            if y > maxY { maxY = y }
            if x > 0 {
                let n = idx - 1
                if inside[n] == 0 && rgba[n * 4 + 3] < 245 { inside[n] = 1; queue.append(n) }
            }
            if x + 1 < w {
                let n = idx + 1
                if inside[n] == 0 && rgba[n * 4 + 3] < 245 { inside[n] = 1; queue.append(n) }
            }
            if y > 0 {
                let n = idx - w
                if inside[n] == 0 && rgba[n * 4 + 3] < 245 { inside[n] = 1; queue.append(n) }
            }
            if y + 1 < h {
                let n = idx + w
                if inside[n] == 0 && rgba[n * 4 + 3] < 245 { inside[n] = 1; queue.append(n) }
            }
        }

        let radius = 14
        var hDil = [UInt8](repeating: 0, count: total)
        for y in 0..<h {
            let row = y * w
            var run = 0
            for x in 0..<min(radius, w) { run += Int(inside[row + x]) }
            for x in 0..<w {
                if x + radius < w { run += Int(inside[row + x + radius]) }
                if x - radius - 1 >= 0 { run -= Int(inside[row + x - radius - 1]) }
                if run > 0 { hDil[row + x] = 1 }
            }
        }
        var maskBytes = [UInt8](repeating: 0, count: total)
        for x in 0..<w {
            var run = 0
            for y in 0..<min(radius, h) { run += Int(hDil[y * w + x]) }
            for y in 0..<h {
                if y + radius < h { run += Int(hDil[(y + radius) * w + x]) }
                if y - radius - 1 >= 0 { run -= Int(hDil[(y - radius - 1) * w + x]) }
                if run > 0 { maskBytes[y * w + x] = 255 }
            }
        }
        let provider = CGDataProvider(data: Data(maskBytes) as CFData)!
        self.interiorMask = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!
        self.screenRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    func compose(screenshotPath: String) -> CGImage {
        let shot = loadCGImage(screenshotPath)
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: srgb, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: width, height: height), mask: interiorMask)
        let cgScreenY = CGFloat(height) - screenRect.origin.y - screenRect.height
        let drawRect = CGRect(x: screenRect.origin.x - 2, y: cgScreenY - 2, width: screenRect.width + 4, height: screenRect.height + 4)
        ctx.draw(shot, in: drawRect)
        ctx.restoreGState()
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }
}

// MARK: - Drawing helpers

func makeCanvas() -> CGContext {
    let ctx = CGContext(data: nil, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4,
                        space: srgb, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    ctx.interpolationQuality = .high
    let grad = CGGradient(colorsSpace: srgb,
                          colors: [cgColor(0xFCF7F1), cgColor(0xF6E5D2), cgColor(0xF1D8BC)] as CFArray,
                          locations: [0.0, 0.56, 1.0])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: CGFloat(H)), end: CGPoint(x: CGFloat(W), y: 0), options: [])
    return ctx
}

func radialGlow(_ ctx: CGContext, x: CGFloat, yTop: CGFloat, radius: CGFloat, hex: Int, alpha: CGFloat) {
    let center = CGPoint(x: x, y: CGFloat(H) - yTop)
    let grad = CGGradient(colorsSpace: srgb,
                          colors: [cgColor(hex, alpha), cgColor(hex, alpha * 0.42), cgColor(hex, 0)] as CFArray,
                          locations: [0.0, 0.45, 1.0])!
    ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
}

func font(_ name: String, _ size: CGFloat) -> NSFont {
    if let f = NSFont(name: name, size: size) { return f }
    return NSFont.systemFont(ofSize: size, weight: name.contains("Black") ? .black : name.contains("Bold") ? .bold : name.contains("Medium") ? .medium : .semibold)
}

func rich(_ text: String, fontName: String, size: CGFloat, color: Int, alpha: CGFloat = 1, align: NSTextAlignment = .left,
          tracking: CGFloat = 0, lineSpacing: CGFloat = 0, lineHeight: CGFloat = 1) -> NSMutableAttributedString {
    let p = NSMutableParagraphStyle()
    p.alignment = align
    p.lineSpacing = lineSpacing
    p.lineHeightMultiple = lineHeight
    return NSMutableAttributedString(string: text, attributes: [
        .font: font(fontName, size),
        .foregroundColor: nsColor(color, alpha),
        .paragraphStyle: p,
        .kern: tracking,
    ])
}

func tint(_ s: NSMutableAttributedString, _ substring: String, hex: Int, alpha: CGFloat = 1) {
    let r = (s.string as NSString).range(of: substring)
    if r.location != NSNotFound { s.addAttribute(.foregroundColor, value: nsColor(hex, alpha), range: r) }
}

func measure(_ s: NSAttributedString, width: CGFloat) -> CGRect {
    s.boundingRect(with: NSSize(width: width, height: 20000), options: [.usesLineFragmentOrigin, .usesFontLeading])
}

func drawText(_ ctx: CGContext, _ s: NSAttributedString, x: CGFloat, yTop: CGFloat, width: CGFloat, height: CGFloat? = nil) {
    let box = measure(s, width: width)
    let hh = height ?? ceil(box.height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
    s.draw(with: NSRect(x: x, y: CGFloat(H) - yTop - hh, width: width, height: hh),
           options: [.usesLineFragmentOrigin, .usesFontLeading])
    NSGraphicsContext.restoreGraphicsState()
}

@discardableResult
func drawPill(_ ctx: CGContext, _ text: String, x: CGFloat? = nil, centered: Bool = false, yTop: CGFloat,
              fill: Int = 0xA84C00, fillAlpha: CGFloat = 0.10, fg: Int = 0xA84C00, size: CGFloat = 25,
              tracking: CGFloat = 2.0) -> CGFloat {
    let s = rich(text, fontName: "GeistMono-SemiBold", size: size, color: fg, align: .center, tracking: tracking)
    let box = measure(s, width: 2000)
    let pillH: CGFloat = 64
    let pillW = ceil(box.width) + 68
    let px = centered ? (CGFloat(W) - pillW) / 2 : (x ?? 80)
    let rect = CGRect(x: px, y: CGFloat(H) - yTop - pillH, width: pillW, height: pillH)
    let path = CGPath(roundedRect: rect, cornerWidth: pillH / 2, cornerHeight: pillH / 2, transform: nil)
    ctx.saveGState()
    ctx.setFillColor(cgColor(fill, fillAlpha))
    ctx.addPath(path); ctx.fillPath()
    ctx.setStrokeColor(cgColor(fill, 0.24))
    ctx.setLineWidth(1.5)
    ctx.addPath(path); ctx.strokePath()
    ctx.restoreGState()
    drawText(ctx, s, x: px, yTop: yTop + (pillH - ceil(box.height)) / 2 - 1, width: pillW)
    return pillH
}

func drawMockup(_ ctx: CGContext, _ img: CGImage, x: CGFloat, yTop: CGFloat, height: CGFloat, angle: CGFloat = 0, shadowStrength: CGFloat = 1.0) {
    let width = height * CGFloat(img.width) / CGFloat(img.height)
    let cx = x + width / 2
    let cyTop = yTop + height / 2
    ctx.saveGState()
    ctx.translateBy(x: cx, y: CGFloat(H) - cyTop)
    ctx.rotate(by: angle * .pi / 180)
    ctx.interpolationQuality = .high
    let rect = CGRect(x: -width / 2, y: -height / 2, width: width, height: height)
    ctx.setShadow(offset: CGSize(width: 0, height: -34), blur: 86, color: cgColor(0x4E2800, 0.20 * shadowStrength))
    ctx.draw(img, in: rect)
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: cgColor(0x2B1500, 0.16 * shadowStrength))
    ctx.draw(img, in: rect)
    ctx.setShadow(offset: .zero, blur: 0, color: nil)
    ctx.draw(img, in: rect)
    ctx.restoreGState()
}

func drawGlowDot(_ ctx: CGContext, x: CGFloat, yTop: CGFloat, r: CGFloat, hex: Int) {
    let center = CGPoint(x: x, y: CGFloat(H) - yTop)
    let outer = CGGradient(colorsSpace: srgb,
                           colors: [cgColor(hex, 0.55), cgColor(hex, 0.18), cgColor(hex, 0)] as CFArray,
                           locations: [0.0, 0.45, 1.0])!
    ctx.drawRadialGradient(outer, startCenter: center, startRadius: 0, endCenter: center, endRadius: r * 3.0, options: [])
    ctx.setFillColor(cgColor(hex, 1))
    ctx.addEllipse(in: CGRect(x: x - r, y: CGFloat(H) - yTop - r, width: r * 2, height: r * 2))
    ctx.fillPath()
    ctx.setFillColor(cgColor(0xFFFFFF, 0.45))
    ctx.addEllipse(in: CGRect(x: x - r * 0.38, y: CGFloat(H) - yTop - r * 0.55, width: r * 0.55, height: r * 0.55))
    ctx.fillPath()
}

func drawScreenPanel(_ ctx: CGContext, x: CGFloat, yTop: CGFloat, w: CGFloat, h: CGFloat) {
    let outer = CGRect(x: x, y: CGFloat(H) - yTop - h, width: w, height: h)
    let outerPath = CGPath(roundedRect: outer, cornerWidth: 56, cornerHeight: 56, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -40), blur: 110, color: cgColor(0x7A3A00, 0.28))
    ctx.setFillColor(cgColor(0x171217))
    ctx.addPath(outerPath); ctx.fillPath()
    ctx.restoreGState()

    let inset: CGFloat = 20
    let inner = outer.insetBy(dx: inset, dy: inset)
    let innerPath = CGPath(roundedRect: inner, cornerWidth: 38, cornerHeight: 38, transform: nil)
    ctx.saveGState()
    ctx.addPath(innerPath); ctx.clip()
    let grad = CGGradient(colorsSpace: srgb,
                          colors: [cgColor(0xFF9E3D), cgColor(0xF07A63), cgColor(0xC98BFF), cgColor(0x53CDE5)] as CFArray,
                          locations: [0.0, 0.34, 0.68, 1.0])!
    ctx.drawLinearGradient(grad, start: CGPoint(x: inner.minX, y: inner.maxY), end: CGPoint(x: inner.maxX, y: inner.minY), options: [])
    let blobs: [(CGFloat, CGFloat, CGFloat, Int, CGFloat)] = [
        (inner.minX + inner.width * 0.22, inner.maxY - inner.height * 0.24, 190, 0xFFE3B0, 0.55),
        (inner.minX + inner.width * 0.72, inner.maxY - inner.height * 0.68, 230, 0x8E75FF, 0.48),
        (inner.minX + inner.width * 0.50, inner.minY + inner.height * 0.18, 180, 0x6FE6F2, 0.42),
    ]
    for (bx, by, r, hex, a) in blobs {
        let g = CGGradient(colorsSpace: srgb, colors: [cgColor(hex, a), cgColor(hex, 0)] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: bx, y: by), startRadius: 0, endCenter: CGPoint(x: bx, y: by), endRadius: r, options: [])
    }
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(innerPath)
    ctx.setStrokeColor(cgColor(0xFFFFFF, 0.32))
    ctx.setLineWidth(2)
    ctx.strokePath()
    ctx.restoreGState()
}

// MARK: - Build mockups

let outMockups = (assetsDir as NSString).appendingPathComponent("mockups")
try? FileManager.default.createDirectory(atPath: outMockups, withIntermediateDirectories: true)

let iphone = BezelTemplate(path: (bezelDir as NSString).appendingPathComponent("iPhone 18 Pro Max - Black - Portrait.png"))
let ipad = BezelTemplate(path: (bezelDir as NSString).appendingPathComponent("iPad Pro (M5) 13\" - Space Black - Portrait.png"))

let phoneHome = iphone.compose(screenshotPath: (screensDir as NSString).appendingPathComponent("iphone-6.9/1-home.jpg"))
let phoneScenes = iphone.compose(screenshotPath: (screensDir as NSString).appendingPathComponent("iphone-6.9/2-scenes.jpg"))
let phoneFloorplan = iphone.compose(screenshotPath: (screensDir as NSString).appendingPathComponent("iphone-6.9/3-floorplan.jpg"))
let phoneControls = iphone.compose(screenshotPath: (screensDir as NSString).appendingPathComponent("iphone-6.9/4-controls.jpg"))
let phoneAutomations = iphone.compose(screenshotPath: (screensDir as NSString).appendingPathComponent("iphone-6.9/5-automations.jpg"))
let ipadHome = ipad.compose(screenshotPath: (screensDir as NSString).appendingPathComponent("ipad-13/1-home.jpg"))
let ipadAutomations = ipad.compose(screenshotPath: (screensDir as NSString).appendingPathComponent("ipad-13/5-automations.jpg"))

savePNG(phoneHome, to: (outMockups as NSString).appendingPathComponent("phone-home.png"))
savePNG(phoneScenes, to: (outMockups as NSString).appendingPathComponent("phone-scenes.png"))
savePNG(phoneFloorplan, to: (outMockups as NSString).appendingPathComponent("phone-floorplan.png"))
savePNG(phoneControls, to: (outMockups as NSString).appendingPathComponent("phone-controls.png"))
savePNG(phoneAutomations, to: (outMockups as NSString).appendingPathComponent("phone-automations.png"))
savePNG(ipadHome, to: (outMockups as NSString).appendingPathComponent("ipad-home.png"))
savePNG(ipadAutomations, to: (outMockups as NSString).appendingPathComponent("ipad-automations.png"))

// MARK: - Stills

// 1. Hero: brand + both phones
do {
    let ctx = makeCanvas()
    radialGlow(ctx, x: 880, yTop: 940, radius: 680, hex: 0xFFA347, alpha: 0.42)
    radialGlow(ctx, x: 130, yTop: 1520, radius: 600, hex: 0xC98BFF, alpha: 0.30)
    radialGlow(ctx, x: 260, yTop: 380, radius: 540, hex: 0xFFD9B0, alpha: 0.30)
    radialGlow(ctx, x: 540, yTop: 1760, radius: 640, hex: 0xFFA347, alpha: 0.18)

    drawPill(ctx, "OPEN SOURCE FOR GOVEE LIGHTS", centered: true, yTop: 108)

    let word = rich("Luma", fontName: "Geist-Black", size: 258, color: 0x1D1D1F, align: .center, tracking: -11)
    drawText(ctx, word, x: 0, yTop: 215, width: CGFloat(W))

    let tag = rich("Your lights,\nbeautifully simple.", fontName: "Geist-SemiBold", size: 64, color: 0x1D1D1F,
                   align: .center, tracking: -1.8, lineSpacing: 2, lineHeight: 1.04)
    tint(tag, "beautifully simple.", hex: 0xA84C00)
    drawText(ctx, tag, x: 0, yTop: 545, width: CGFloat(W))

    drawMockup(ctx, phoneHome, x: 86, yTop: 930, height: 1080, angle: -4.2, shadowStrength: 0.9)
    drawMockup(ctx, phoneControls, x: 468, yTop: 862, height: 1200, angle: 3.0, shadowStrength: 1.05)
    savePNG(ctx.makeImage()!, to: (assetsDir as NSString).appendingPathComponent("hero.png"))
}

// 2. Controls
do {
    let ctx = makeCanvas()
    radialGlow(ctx, x: 870, yTop: 980, radius: 720, hex: 0xFFA347, alpha: 0.44)
    radialGlow(ctx, x: 110, yTop: 1600, radius: 560, hex: 0xC98BFF, alpha: 0.28)
    radialGlow(ctx, x: 240, yTop: 260, radius: 520, hex: 0xFFD9B0, alpha: 0.26)

    drawPill(ctx, "CONTROLS", x: 80, yTop: 110)

    let head = rich("Brightness.\nColor.\nWhite.", fontName: "Geist-Black", size: 122, color: 0x1D1D1F,
                    tracking: -5, lineHeight: 0.92)
    tint(head, "Color.", hex: 0xA84C00)
    drawText(ctx, head, x: 72, yTop: 205, width: 940)

    let headBottom = 205 + ceil(measure(head, width: 940).height)
    let sub = rich("Power, brightness, color, and white temperature.", fontName: "Geist-Medium", size: 33,
                   color: 0x1D1D1F, alpha: 0.64, tracking: -0.4)
    drawText(ctx, sub, x: 80, yTop: headBottom + 10, width: 900)

    drawMockup(ctx, phoneControls, x: 228, yTop: 780, height: 1260, angle: -1.8)
    savePNG(ctx.makeImage()!, to: (assetsDir as NSString).appendingPathComponent("controls.png"))
}

// 3. Rooms
do {
    let ctx = makeCanvas()
    radialGlow(ctx, x: 240, yTop: 760, radius: 620, hex: 0xFFA347, alpha: 0.42)
    radialGlow(ctx, x: 880, yTop: 1240, radius: 620, hex: 0xC98BFF, alpha: 0.32)
    radialGlow(ctx, x: 140, yTop: 1660, radius: 500, hex: 0x62D7E8, alpha: 0.20)
    radialGlow(ctx, x: 880, yTop: 380, radius: 480, hex: 0xFFD9B0, alpha: 0.28)

    drawPill(ctx, "ROOMS", x: 80, yTop: 108)

    let head = rich("Set the mood\nin every room.", fontName: "Geist-Black", size: 114, color: 0x1D1D1F,
                    tracking: -4.7, lineHeight: 0.94)
    tint(head, "in every room.", hex: 0xA84C00)
    drawText(ctx, head, x: 72, yTop: 198, width: 960)

    // Room chips
    let chips: [(String, Int, CGFloat)] = [("Bedroom", 0x1D1D1F, 0.07), ("Living room", 0xA84C00, 0.12), ("Office", 0x5B3A8C, 0.10)]
    var chipX: CGFloat = 80
    for (label, tintHex, alpha) in chips {
        let s = rich(label, fontName: "Geist-SemiBold", size: 30, color: tintHex, align: .center, tracking: -0.3)
        let bw = ceil(measure(s, width: 1000).width) + 44
        let rect = CGRect(x: chipX, y: CGFloat(H) - 520 - 58, width: bw, height: 58)
        let path = CGPath(roundedRect: rect, cornerWidth: 29, cornerHeight: 29, transform: nil)
        ctx.setFillColor(cgColor(tintHex == 0x1D1D1F ? 0x1D1D1F : tintHex, alpha))
        ctx.addPath(path); ctx.fillPath()
        drawText(ctx, s, x: chipX + 22, yTop: 520 + 10, width: bw)
        chipX += bw + 16
    }

    drawMockup(ctx, phoneHome, x: 212, yTop: 700, height: 1330, angle: 1.4)
    savePNG(ctx.makeImage()!, to: (assetsDir as NSString).appendingPathComponent("rooms.png"))
}

// 4. Scenes
do {
    let ctx = makeCanvas()
    radialGlow(ctx, x: 300, yTop: 900, radius: 640, hex: 0xFFA347, alpha: 0.40)
    radialGlow(ctx, x: 860, yTop: 1460, radius: 620, hex: 0xC98BFF, alpha: 0.30)
    radialGlow(ctx, x: 890, yTop: 360, radius: 500, hex: 0xFFD9B0, alpha: 0.30)

    drawPill(ctx, "SCENES", x: 80, yTop: 108)

    let head = rich("Save the look.\nRun it in one tap.", fontName: "Geist-Black", size: 108, color: 0x1D1D1F,
                    tracking: -4.4, lineHeight: 0.94)
    tint(head, "Run it in one tap.", hex: 0xA84C00)
    drawText(ctx, head, x: 72, yTop: 198, width: 960)

    let headBottom = 198 + ceil(measure(head, width: 960).height)
    let sub = rich("Bring the whole room back together, instantly.", fontName: "Geist-Medium", size: 33,
                   color: 0x1D1D1F, alpha: 0.64, tracking: -0.4)
    drawText(ctx, sub, x: 80, yTop: headBottom + 12, width: 900)

    drawMockup(ctx, phoneScenes, x: 232, yTop: 720, height: 1340, angle: -1.8)
    savePNG(ctx.makeImage()!, to: (assetsDir as NSString).appendingPathComponent("scenes.png"))
}

// 5. Screen Sync local sampling
do {
    let ctx = makeCanvas()
    radialGlow(ctx, x: 190, yTop: 1320, radius: 600, hex: 0xFFA347, alpha: 0.34)
    radialGlow(ctx, x: 860, yTop: 1120, radius: 650, hex: 0xC98BFF, alpha: 0.34)
    radialGlow(ctx, x: 600, yTop: 1700, radius: 520, hex: 0x62D7E8, alpha: 0.24)
    radialGlow(ctx, x: 200, yTop: 280, radius: 500, hex: 0xFFD9B0, alpha: 0.28)

    drawPill(ctx, "SCREEN SYNC", x: 80, yTop: 108)

    let head = rich("Colors sampled\non device.", fontName: "Geist-Black", size: 120, color: 0x1D1D1F,
                    tracking: -5, lineHeight: 0.93)
    tint(head, "on device.", hex: 0xA84C00)
    drawText(ctx, head, x: 72, yTop: 198, width: 960)

    let headBottom = 198 + ceil(measure(head, width: 960).height)
    let sub = rich("Matches compatible lights to what's playing\non your screen. Sent over your local network.", fontName: "Geist-Medium", size: 31,
                   color: 0x1D1D1F, alpha: 0.64, tracking: -0.3, lineSpacing: 4)
    drawText(ctx, sub, x: 80, yTop: headBottom + 12, width: 920)

    drawScreenPanel(ctx, x: 360, yTop: 720, w: 640, h: 430)
    drawGlowDot(ctx, x: 904, yTop: 1212, r: 22, hex: 0xFFA347)
    drawGlowDot(ctx, x: 962, yTop: 1262, r: 22, hex: 0xC98BFF)
    drawGlowDot(ctx, x: 1020, yTop: 1312, r: 22, hex: 0x5FD5E8)
    drawMockup(ctx, phoneControls, x: 78, yTop: 974, height: 1040, angle: -4.0)
    savePNG(ctx.makeImage()!, to: (assetsDir as NSString).appendingPathComponent("screen-sync-local.png"))
}

// 6. iPad + automations
do {
    let ctx = makeCanvas()
    radialGlow(ctx, x: 850, yTop: 900, radius: 690, hex: 0xFFA347, alpha: 0.34)
    radialGlow(ctx, x: 160, yTop: 1420, radius: 620, hex: 0xC98BFF, alpha: 0.30)
    radialGlow(ctx, x: 880, yTop: 320, radius: 460, hex: 0xFFD9B0, alpha: 0.28)

    drawPill(ctx, "IPAD · AUTOMATIONS", x: 80, yTop: 108)

    let head = rich("Schedules and\nwebhooks, built in.", fontName: "Geist-Black", size: 102, color: 0x1D1D1F,
                    tracking: -4.2, lineHeight: 0.94)
    tint(head, "webhooks, built in.", hex: 0xA84C00)
    drawText(ctx, head, x: 72, yTop: 198, width: 960)

    drawMockup(ctx, ipadAutomations, x: 62, yTop: 620, height: 1230, angle: -0.8)
    drawMockup(ctx, phoneHome, x: 772, yTop: 1218, height: 700, angle: 5.5, shadowStrength: 0.95)
    savePNG(ctx.makeImage()!, to: (assetsDir as NSString).appendingPathComponent("ipad-automations.png"))
}

// 7. End card
do {
    let ctx = makeCanvas()
    radialGlow(ctx, x: 820, yTop: 400, radius: 680, hex: 0xFFA347, alpha: 0.42)
    radialGlow(ctx, x: 180, yTop: 1320, radius: 680, hex: 0xC98BFF, alpha: 0.30)
    radialGlow(ctx, x: 400, yTop: 1740, radius: 620, hex: 0xFFA347, alpha: 0.22)
    radialGlow(ctx, x: 230, yTop: 330, radius: 460, hex: 0xFFD9B0, alpha: 0.28)

    drawGlowDot(ctx, x: 472, yTop: 205, r: 17, hex: 0xFFA347)
    drawGlowDot(ctx, x: 540, yTop: 205, r: 17, hex: 0xC98BFF)
    drawGlowDot(ctx, x: 608, yTop: 205, r: 17, hex: 0x5FD5E8)

    let word = rich("Luma", fontName: "Geist-Black", size: 286, color: 0x1D1D1F, align: .center, tracking: -12)
    drawText(ctx, word, x: 0, yTop: 288, width: CGFloat(W))

    let tag = rich("Your lights,\nbeautifully simple.", fontName: "Geist-SemiBold", size: 76, color: 0x1D1D1F,
                   align: .center, tracking: -2.2, lineSpacing: 2, lineHeight: 1.02)
    tint(tag, "beautifully simple.", hex: 0xA84C00)
    drawText(ctx, tag, x: 0, yTop: 650, width: CGFloat(W))

    // CTA button
    let cta = rich("Download on the App Store", fontName: "Geist-SemiBold", size: 48, color: 0xFCF7F1, align: .center, tracking: -0.8)
    let ctaBox = measure(cta, width: 2000)
    let ctaW = ceil(ctaBox.width) + 112
    let ctaH: CGFloat = 122
    let ctaRect = CGRect(x: (CGFloat(W) - ctaW) / 2, y: CGFloat(H) - 1052 - ctaH, width: ctaW, height: ctaH)
    let ctaPath = CGPath(roundedRect: ctaRect, cornerWidth: ctaH / 2, cornerHeight: ctaH / 2, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -16), blur: 42, color: cgColor(0x1D1D1F, 0.26))
    ctx.setFillColor(cgColor(0x1D1D1F))
    ctx.addPath(ctaPath); ctx.fillPath()
    ctx.restoreGState()
    drawText(ctx, cta, x: ctaRect.minX, yTop: 1052 + (ctaH - ceil(ctaBox.height)) / 2 - 2, width: ctaW)

    let url = rich("luma.designxdevelop.com", fontName: "Geist-SemiBold", size: 42, color: 0xA84C00, align: .center, tracking: -0.5)
    drawText(ctx, url, x: 0, yTop: 1230, width: CGFloat(W))

    let facts = rich("Open source  ·  No account  ·  No ads  ·  No tracking", fontName: "Geist-Medium", size: 31,
                     color: 0x1D1D1F, alpha: 0.66, align: .center, tracking: -0.4)
    drawText(ctx, facts, x: 0, yTop: 1338, width: CGFloat(W))

    // Footer note
    let ruleW: CGFloat = 180
    ctx.setFillColor(cgColor(0xA84C00, 0.35))
    ctx.fill(CGRect(x: (CGFloat(W) - ruleW) / 2, y: CGFloat(H) - 1640, width: ruleW, height: 2))

    let note = rich("An independent, open-source project by Design X Develop.\nNot affiliated with or endorsed by Govee.", fontName: "Geist-Medium", size: 25,
                    color: 0x1D1D1F, alpha: 0.52, align: .center, tracking: -0.2, lineSpacing: 4)
    drawText(ctx, note, x: 0, yTop: 1680, width: CGFloat(W))

    savePNG(ctx.makeImage()!, to: (assetsDir as NSString).appendingPathComponent("endcard.png"))
}

print("Rendered Luma stills into \(assetsDir)")

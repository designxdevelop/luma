// Renders App Store Connect creative assets (Header 5244x2950 + Search Results 1920x1280)
// using official Apple iPhone 18 Pro Max product bezels and real demo-mode screenshots.
//
// Prerequisites:
//   Download Apple's official "iPhone 18" Product Bezels from:
//   https://developer.apple.com/design/resources/
//   Mount Bezel-iPhone-18.dmg or copy "iPhone 18 Pro Max - Black - Portrait.png" into
//   ~/Library/Caches/luma-apple-bezels/ (or pass --bezel <path> / LUMA_IPHONE_BEZEL).
//   Do not commit raw Apple Design Resources bezel files into this repository.
//
// Usage:
//   cd docs/app-store/creative-assets && swift compose.swift [--bezel /path/to/bezel.png]

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let fm = FileManager.default
let scriptDir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().path
let workDir = fm.currentDirectoryPath
let shotsDir: String = {
    let relative = (workDir as NSString).appendingPathComponent("../screenshots")
    if fm.fileExists(atPath: relative) { return relative }
    return (scriptDir as NSString).appendingPathComponent("../screenshots")
}()

func resolveBezelPath() -> String {
    let args = CommandLine.arguments
    if let i = args.firstIndex(of: "--bezel"), i + 1 < args.count {
        return NSString(string: args[i + 1]).expandingTildeInPath
    }
    if let env = ProcessInfo.processInfo.environment["LUMA_IPHONE_BEZEL"], !env.isEmpty {
        return NSString(string: env).expandingTildeInPath
    }
    let candidates = [
        "~/Library/Caches/luma-apple-bezels/iPhone 18 Pro Max - Black - Portrait.png",
        "/Volumes/iPhone 18/PNG/iPhone 18 Pro Max/iPhone 18 Pro Max - Black - Portrait.png",
        "/Volumes/Bezel-iPhone-18/PNG/iPhone 18 Pro Max/iPhone 18 Pro Max - Black - Portrait.png",
    ].map { NSString(string: $0).expandingTildeInPath }
    for path in candidates where fm.fileExists(atPath: path) {
        return path
    }
    fputs("""
    error: official Apple iPhone 18 Pro Max bezel PNG not found.
    Download "iPhone 18" Product Bezels from https://developer.apple.com/design/resources/
    and either mount the DMG, copy "iPhone 18 Pro Max - Black - Portrait.png" to:
      ~/Library/Caches/luma-apple-bezels/iPhone 18 Pro Max - Black - Portrait.png
    or pass --bezel /path/to/bezel.png (or set LUMA_IPHONE_BEZEL).
    """, stderr)
    exit(1)
}

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func cgColor(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        colorSpace: srgb,
        components: [
            CGFloat((hex >> 16) & 255) / 255.0,
            CGFloat((hex >> 8) & 255) / 255.0,
            CGFloat(hex & 255) / 255.0,
            alpha,
        ]
    )!
}

func nsColor(_ hex: Int, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 255) / 255.0,
        green: CGFloat((hex >> 8) & 255) / 255.0,
        blue: CGFloat(hex & 255) / 255.0,
        alpha: alpha
    )
}

func loadCGImage(_ path: String) -> CGImage {
    guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let img = CGImageSourceCreateImageAtIndex(src, 0, nil)
    else {
        fputs("error: failed to load image at \(path)\n", stderr)
        exit(1)
    }
    return img
}

/// Official Apple PNG product bezel + pixel-exact interior display cutout mask.
struct BezelTemplate {
    let image: CGImage
    let width: Int
    let height: Int
    let screenRect: CGRect      // top-left pixel coordinates of the transparent screen opening
    let interiorMask: CGImage   // 8-bit grayscale mask dilated into the opaque bezel border

    init(path: String) {
        let img = loadCGImage(path)
        self.image = img
        let w = img.width
        let h = img.height
        self.width = w
        self.height = h

        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))

        // BFS flood-fill from screen center through transparent screen pixels (wraps around Dynamic Island).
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

        // Separable box dilation (radius 14px) tucks the screen edge cleanly inside the opaque bezel
        // border (which is >= 30px thick at corners and 53px on sides), avoiding both corner poke-out
        // and anti-aliased inner-edge seams.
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
        self.interiorMask = CGImage(
            width: w,
            height: h,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: w,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )!
        self.screenRect = CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    func compose(screenshotPath: String) -> CGImage {
        let shot = loadCGImage(screenshotPath)
        let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        ctx.interpolationQuality = .high

        ctx.saveGState()
        ctx.clip(to: CGRect(x: 0, y: 0, width: width, height: height), mask: interiorMask)
        let cgScreenY = CGFloat(height) - screenRect.origin.y - screenRect.height
        let drawRect = CGRect(
            x: screenRect.origin.x - 2,
            y: cgScreenY - 2,
            width: screenRect.width + 4,
            height: screenRect.height + 4
        )
        ctx.draw(shot, in: drawRect)
        ctx.restoreGState()

        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }
}

func makeCanvas(_ w: Int, _ h: Int) -> CGContext {
    let ctx = CGContext(
        data: nil,
        width: w,
        height: h,
        bitsPerComponent: 8,
        bytesPerRow: w * 4,
        space: srgb,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    )!
    ctx.interpolationQuality = .high
    let bgGrad = CGGradient(
        colorsSpace: srgb,
        colors: [cgColor(0xFCF7F1), cgColor(0xF6E5D2), cgColor(0xF1D8BC)] as CFArray,
        locations: [0.0, 0.56, 1.0]
    )!
    ctx.drawLinearGradient(
        bgGrad,
        start: CGPoint(x: 0, y: CGFloat(h)),
        end: CGPoint(x: CGFloat(w), y: 0),
        options: []
    )
    return ctx
}

func drawRadialGlow(_ ctx: CGContext, x: CGFloat, yTop: CGFloat, canvasH: CGFloat, radius: CGFloat, hex: Int, alpha: CGFloat) {
    let center = CGPoint(x: x, y: canvasH - yTop)
    let grad = CGGradient(
        colorsSpace: srgb,
        colors: [cgColor(hex, alpha), cgColor(hex, alpha * 0.42), cgColor(hex, 0)] as CFArray,
        locations: [0.0, 0.45, 1.0]
    )!
    ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
}

func drawPhone(_ ctx: CGContext, mockup: CGImage, x: CGFloat, yTop: CGFloat, height: CGFloat, canvasH: CGFloat, scale: CGFloat) {
    let w = height * CGFloat(mockup.width) / CGFloat(mockup.height)
    let yBottom = canvasH - yTop - height
    let rect = CGRect(x: x, y: yBottom, width: w, height: height)

    // Soft two-pass ambient + contact grounding shadow strictly behind the hardware bezel
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -26 * scale), blur: 72 * scale, color: cgColor(0x4E2800, 0.16))
    ctx.draw(mockup, in: rect)
    ctx.restoreGState()

    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -9 * scale), blur: 22 * scale, color: cgColor(0x2B1500, 0.14))
    ctx.draw(mockup, in: rect)
    ctx.restoreGState()

    // Crisp unshadowed official bezel + screen on top
    ctx.saveGState()
    ctx.interpolationQuality = .high
    ctx.draw(mockup, in: rect)
    ctx.restoreGState()
}

func drawTitleBlock(
    _ ctx: CGContext,
    x: CGFloat,
    yTopCenter: CGFloat,
    canvasH: CGFloat,
    titleSize: CGFloat,
    subSize: CGFloat,
    subLineSpacing: CGFloat,
    gap: CGFloat,
    subtitle: String
) {
    let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = nsCtx

    let titleFont = NSFont.systemFont(ofSize: titleSize, weight: .bold)
    let titleStr = NSAttributedString(
        string: "Luma",
        attributes: [
            .font: titleFont,
            .foregroundColor: nsColor(0x1D1D1F),
            .kern: -titleSize * 0.028,
        ]
    )
    let titleRect = titleStr.boundingRect(with: NSSize(width: 2400, height: 1000), options: [.usesLineFragmentOrigin])

    let para = NSMutableParagraphStyle()
    para.lineSpacing = subLineSpacing
    let subFont = NSFont.systemFont(ofSize: subSize, weight: .medium)
    let subStr = NSAttributedString(
        string: subtitle,
        attributes: [
            .font: subFont,
            .foregroundColor: nsColor(0xA84C00),
            .paragraphStyle: para,
            .kern: -subSize * 0.012,
        ]
    )
    let subRect = subStr.boundingRect(with: NSSize(width: 2400, height: 1000), options: [.usesLineFragmentOrigin])

    let totalH = titleRect.height + gap + subRect.height
    let topY = yTopCenter - totalH / 2.0
    let titleDrawY = canvasH - topY - titleRect.height
    let subDrawY = canvasH - (topY + titleRect.height + gap) - subRect.height

    titleStr.draw(in: NSRect(x: x, y: titleDrawY, width: ceil(titleRect.width) + 24, height: ceil(titleRect.height) + 12))
    subStr.draw(in: NSRect(x: x + titleSize * 0.02, y: subDrawY, width: ceil(subRect.width) + 24, height: ceil(subRect.height) + 12))

    NSGraphicsContext.restoreGraphicsState()
}

/// Writes an sRGB 24-bit opaque PNG or JPEG (no alpha channel, required by App Store Connect).
func saveOpaque(_ ctx: CGContext, to path: String) {
    let w = ctx.width
    let h = ctx.height
    guard let raw = ctx.data else { fatalError("Bitmap context has no pixel buffer") }
    let src = raw.bindMemory(to: UInt8.self, capacity: w * h * 4)

    var rgb = Data(count: w * h * 3)
    rgb.withUnsafeMutableBytes { dstBuf in
        let dst = dstBuf.bindMemory(to: UInt8.self).baseAddress!
        var si = 0
        var di = 0
        let count = w * h
        for _ in 0..<count {
            dst[di] = src[si]
            dst[di + 1] = src[si + 1]
            dst[di + 2] = src[si + 2]
            si += 4
            di += 3
        }
    }

    let provider = CGDataProvider(data: rgb as CFData)!
    let rgbImage = CGImage(
        width: w,
        height: h,
        bitsPerComponent: 8,
        bitsPerPixel: 24,
        bytesPerRow: w * 3,
        space: srgb,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
        provider: provider,
        decode: nil,
        shouldInterpolate: true,
        intent: .defaultIntent
    )!

    let ext = (path as NSString).pathExtension.lowercased()
    let uti = ext == "png" ? UTType.png.identifier : UTType.jpeg.identifier
    guard let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, uti as CFString, 1, nil) else {
        fatalError("Could not create image destination: \(path)")
    }
    let props: [CFString: Any] = ext == "png" ? [:] : [kCGImageDestinationLossyCompressionQuality: 0.92]
    CGImageDestinationAddImage(dest, rgbImage, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else {
        fatalError("Failed to finalize image: \(path)")
    }
}

let bezel = BezelTemplate(path: resolveBezelPath())
let controlsPhone = bezel.compose(screenshotPath: (shotsDir as NSString).appendingPathComponent("iphone-6.9/4-controls.jpg"))
let homePhone = bezel.compose(screenshotPath: (shotsDir as NSString).appendingPathComponent("iphone-6.9/1-home.jpg"))

// 1. Product Page Header — Universal 16:9 (5244x2950, PNG required by Apple; JPG kept as preview)
// Focal composition stays cleanly inside the cross-device visible header band across iPhone,
// iPhone Duo, and iPad (clear of Dynamic Island, top nav chrome, < / Share buttons, and bottom edge).
do {
    let W = 5244, H = 2950
    let ctx = makeCanvas(W, H)

    // Warm Luma light blooms echoing Corner glow (amber), Behind the sofa (soft lavender), and ambient warmth
    drawRadialGlow(ctx, x: 3150, yTop: 1180, canvasH: CGFloat(H), radius: 1750, hex: 0xFFA347, alpha: 0.29)
    drawRadialGlow(ctx, x: 3780, yTop: 1850, canvasH: CGFloat(H), radius: 1350, hex: 0xC98BFF, alpha: 0.11)
    drawRadialGlow(ctx, x: 1620, yTop: 940, canvasH: CGFloat(H), radius: 1400, hex: 0xFFD9B0, alpha: 0.22)
    drawRadialGlow(ctx, x: 2560, yTop: 2650, canvasH: CGFloat(H), radius: 1600, hex: 0xFFA347, alpha: 0.14)

    // Hero block: x = 1564..3680 (exact center 2622), yTop = 560..1750
    drawTitleBlock(
        ctx,
        x: 1564,
        yTopCenter: 1165,
        canvasH: CGFloat(H),
        titleSize: 236,
        subSize: 78,
        subLineSpacing: 8,
        gap: 22,
        subtitle: "Your lights,\nbeautifully simple."
    )

    let phoneH: CGFloat = 1160
    drawPhone(ctx, mockup: controlsPhone, x: 2504, yTop: 590, height: phoneH, canvasH: CGFloat(H), scale: 0.94)
    drawPhone(ctx, mockup: homePhone, x: 3112, yTop: 560, height: phoneH, canvasH: CGFloat(H), scale: 0.94)

    for ext in ["png", "jpg"] {
        saveOpaque(ctx, to: "luma-header-5244x2950.\(ext)")
    }
}

// 2. Search Results — 3:2 (1920x1280, JPEG/PNG accepted by Apple)
do {
    let W = 1920, H = 1280
    let ctx = makeCanvas(W, H)

    drawRadialGlow(ctx, x: 1320, yTop: 620, canvasH: CGFloat(H), radius: 760, hex: 0xFFA347, alpha: 0.28)
    drawRadialGlow(ctx, x: 1600, yTop: 980, canvasH: CGFloat(H), radius: 480, hex: 0xC98BFF, alpha: 0.11)
    drawRadialGlow(ctx, x: 360, yTop: 440, canvasH: CGFloat(H), radius: 520, hex: 0xFFD9B0, alpha: 0.20)

    drawTitleBlock(
        ctx,
        x: 124,
        yTopCenter: 640,
        canvasH: CGFloat(H),
        titleSize: 156,
        subSize: 54,
        subLineSpacing: 7,
        gap: 18,
        subtitle: "Your lights,\nbeautifully simple."
    )

    let phoneH: CGFloat = 1016
    drawPhone(ctx, mockup: controlsPhone, x: 788, yTop: 152, height: phoneH, canvasH: CGFloat(H), scale: 0.44)
    drawPhone(ctx, mockup: homePhone, x: 1322, yTop: 112, height: phoneH, canvasH: CGFloat(H), scale: 0.44)

    for ext in ["png", "jpg"] {
        saveOpaque(ctx, to: "luma-search-1920x1280.\(ext)")
    }
}

print("Rendered App Store creative assets with official iPhone 18 Pro Max bezels.")

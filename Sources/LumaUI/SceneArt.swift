import SwiftUI
import LumaCore

// Scenes as small grainy landscapes. The scene's symbol picks the place and the
// colors it sets pick the light. All of it is code: flat layers on a 180 × 125
// sheet that stretches to the poster.

nonisolated enum Landscape: CaseIterable {
    case dunes, peaks, night, sea, forest, city

    init(symbol: String) {
        self = switch symbol {
        case "sun.max", "sunrise", "cup.and.saucer": .peaks
        case "sparkles", "bed.double", "wand.and.stars": .night
        case "sunset", "music.note", "paintpalette": .sea
        case "leaf", "book": .forest
        case "film", "tv", "gamecontroller", "party.popper", "fork.knife": .city
        default: .dunes
        }
    }

    var scenery: Scenery {
        switch self {
        case .dunes: .dunes
        case .peaks: .peaks
        case .night: .night
        case .sea: .sea
        case .forest: .forest
        case .city: .city
        }
    }

    /// The same place in words, for Image Playground.
    var prompt: String {
        switch self {
        case .dunes: "desert dunes at sunset"
        case .peaks: "snowy mountain peaks with sun rays"
        case .night: "hills under a night sky with a moon and stars"
        case .sea: "the sun setting over a calm sea"
        case .forest: "hills with a pine forest"
        case .city: "a city skyline at dusk"
        }
    }
}

/// A scene's landscape, or the picture made for it. Purely decorative: name the scene next to it.
struct SceneArt: View {
    let landscape: Landscape
    var tints: [Int] = []
    /// Posters are short and carry text, so their sun is smaller and higher.
    var poster = false
    var picture: CGImage?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        ZStack {
            if let picture {
                Color.clear.overlay { Image(decorative: picture, scale: 1).resizable().scaledToFill() }.clipped()
            } else {
                let scenery = landscape.scenery, tints = tints, poster = poster
                // @Sendable: SwiftUI may draw off the main thread during an animation.
                Canvas(opaque: true) { @Sendable context, size in
                    scenery.draw(in: &context, size: size, tints: tints, poster: poster)
                }
            }
        }
        .overlay {
            if let grain { Image(decorative: grain, scale: displayScale).resizable(resizingMode: .tile).interpolation(.none) }
        }
        .accessibilityHidden(true)
    }
}
extension SceneArt {
    init(_ scene: LightScene, poster: Bool = false, picture: CGImage?) {
        self.init(landscape: Landscape(symbol: scene.symbol), tints: scene.artTints, poster: poster, picture: picture)
    }
}

extension LightScene {
    /// Up to two distinct colors the scene sets, in step order, to tint its
    /// artwork. Neutral whites and grays leave the landscape in its own colors.
    var artTints: [Int] {
        var tints: [Int] = []
        for step in steps where tints.count < 2 {
            let value = step.command.value
            let color: Int? = switch step.command.instance {
            case "colorRgb": value.number.flatMap { Int(exactly: $0) }
            case "segmentedColorRgb": value["rgb"]?.number.flatMap { Int(exactly: $0) }
            case "colorTemperatureK": value.number.flatMap { whiteTint($0) }
            default: nil
            }
            if let color, !tints.contains(color), OKLab(color).chroma > 0.04 { tints.append(color) }
        }
        return tints
    }
    private func whiteTint(_ kelvin: Double) -> Int? {
        if kelvin >= 5000 { return 0x8FB8FF }
        return kelvin > 0 && kelvin < 3300 ? 0xFFAE64 : nil
    }
}

// MARK: - Scenery

nonisolated struct Scenery {
    nonisolated enum Sun { case striped, rays, plain, setting, moon }
    nonisolated enum Layer {
        /// SVG path data in a color that turns with the scene's.
        case ground(Int, String)
        /// Snow and lit windows keep their own color.
        case fixed(Int, String)
        /// The sun's broken reflection on water.
        case glitter
    }

    /// The light color these colors were mixed for; a scene in that color shows them as they are.
    let anchor: Int
    let sky: Int
    let sun: Sun
    let layers: [Layer]

    static let dunes = Scenery(anchor: 0xFFAE64, sky: 0xED8964, sun: .striped, layers: [
        .ground(0xB55046, "M0 40Q25 44 52 60T115 53T180 35V125H0Z"),
        .ground(0x803D41, "M0 67Q39 50 87 63T180 51V125H0Z"),
        .ground(0x502D38, "M0 58Q42 60 76 72T180 64V125H0Z"),
        .ground(0x33232F, "M0 79Q52 83 105 75T180 62V125H0Z"),
    ])
    static let peaks = Scenery(anchor: 0x6FC4B4, sky: 0x98BFB6, sun: .rays, layers: [
        .ground(0x5B928A, "M0 59L29 31 54 53 106 17 146 55 180 39V125H0Z"),
        .fixed(0xFFF0C9, "M54 53L106 17 90 42 86 36 70 50 72 44Z"),
        .ground(0x346864, "M106 17L146 55 180 39V125H42L88 63 100 45 95 46Z"),
        .ground(0x214C48, "M0 43L35 59 51 56 94 75 180 49V125H0Z"),
        .ground(0x153C39, "M0 58Q42 60 76 72T180 64V125H0Z"),
        .ground(0x102E2B, "M0 79Q52 83 105 75T180 62V125H0Z"),
    ])
    static let night = Scenery(anchor: 0x7F9BFF, sky: 0x3B4F86, sun: .moon, layers: [
        .ground(0x2F3F72, "M0 58Q30 40 62 54T128 50T180 60V125H0Z"),
        .ground(0x26335F, "M0 66Q48 50 92 64T180 54V125H0Z"),
        .ground(0x1D274B, "M0 58Q42 60 76 72T180 64V125H0Z"),
        .ground(0x141B38, "M0 79Q52 83 105 75T180 62V125H0Z"),
    ])
    static let sea = Scenery(anchor: 0x6FB7D6, sky: 0x8FBFCB, sun: .setting, layers: [
        .ground(0x3F7F95, "M0 53H180V125H0Z"),
        .glitter,
        .ground(0x2C657D, "M0 66Q22 61 45 66T90 66T135 66T180 66V125H0Z"),
        .ground(0x1F4D63, "M0 74Q30 68 60 74T120 74T180 74V125H0Z"),
        .ground(0x163A4D, "M0 84Q40 77 80 84T160 84T240 84V125H0Z"),
    ])
    static let forest = Scenery(anchor: 0x9CCB7A, sky: 0xC6D2A4, sun: .plain, layers: [
        .ground(0x8DAC79, "M0 48Q40 30 84 46T180 34V125H0Z"),
        .ground(0x5F8A5E, "M0 62Q52 46 104 58T180 50V125H0Z"),
        .ground(0x35644A, pines + "M0 72Q50 78 100 75T180 66V125H0Z"),
        .ground(0x214936, "M0 80Q52 83 105 75T180 62V125H0Z"),
        .ground(0x173529, "M0 90Q52 94 105 86T180 74V125H0Z"),
    ])
    static let city = Scenery(anchor: 0xFF8FA8, sky: 0xDB8F96, sun: .plain, layers: [
        .ground(0xA9627A, "M0 60H9V46H22V54H33V36H45V50H57V42H69V56H84V30H89V24H92V30H97V52H110V44H123V58H135V38H149V50H161V45H172V58H180V125H0Z"),
        .ground(0x6E4062, "M0 76H13V62H28V70H42V54H58V72H75V64H91V78H109V60H125V74H141V66H157V80H168V70H180V125H0Z"),
        .fixed(0xFFE2A0, windows),
        .ground(0x42284A, "M0 81Q52 83 105 75T180 62V125H0Z"),
        .ground(0x2C1B36, "M0 90Q52 94 105 86T180 74V125H0Z"),
    ])

    /// Nine pines: x, foot, height.
    private static let pines: String = {
        let trees: [(Double, Double, Double)] = [(8, 74, 30), (24, 76, 24), (40, 76, 34), (58, 78, 26), (112, 76, 28), (130, 74, 38), (147, 72, 28), (164, 70, 34), (178, 68, 26)]
        return trees.map { x, foot, height in
            let w = height * 0.3, low = foot - height * 0.4, high = foot - height * 0.7
            return "M\(x - w) \(foot)L\(x - w * 0.42) \(low)H\(x - w * 0.72)L\(x - w * 0.28) \(high)H\(x - w * 0.45)L\(x) \(foot - height)"
                + "L\(x + w * 0.45) \(high)H\(x + w * 0.28)L\(x + w * 0.72) \(low)H\(x + w * 0.42)L\(x + w) \(foot)Z"
        }.joined()
    }()
    private static let windows: String = {
        let corners: [(Double, Double)] = [(17, 65.5), (22, 65.5), (46, 57.5), (51, 57.5), (46, 62.5), (79, 67.5), (84, 67.5), (113, 63.5), (118, 63.5), (118, 68.5), (145, 69.5), (150, 69.5)]
        return corners.map { x, y in "M\(x) \(y)H\(x + 2.4)V\(y + 2.8)H\(x)Z" }.joined()
    }()
    /// Where the stars sit, as parts of the poster.
    private static let stars: [(x: CGFloat, y: CGFloat)] = [(0.08, 0.12), (0.17, 0.3), (0.25, 0.09), (0.3, 0.38), (0.56, 0.1), (0.63, 0.3), (0.7, 0.13), (0.76, 0.4), (0.88, 0.36), (0.95, 0.16), (0.5, 0.42), (0.12, 0.44)]

    // MARK: Drawing

    func draw(in context: inout GraphicsContext, size: CGSize, tints: [Int], poster: Bool) {
        let palette = palette(tints: tints)
        let unit = size.height / (poster ? 111 : 151) // one design point
        let radius = (poster ? 24 : 39) * unit
        let sunY = sun == .setting ? size.height * 53 / 125 : (poster ? 35 : 57) * unit
        let center = CGPoint(x: size.width * 0.44, y: sunY)

        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(rgb: palette.sky)))
        if sun == .rays { context.fill(rays(from: center, reach: size.width + size.height), with: .color(Color(rgb: 0xE7E6BD))) }
        if sun == .moon {
            drawNight(in: &context, size: size, unit: unit, moon: CGPoint(x: center.x, y: center.y * 0.74), radius: radius * 0.74, sky: Color(rgb: palette.sky))
        } else {
            context.fill(disc(center, radius), with: .color(Self.sunlight))
        }
        if sun == .striped {
            for band in 0..<10 {
                let y = center.y + CGFloat(band) * radius / 10
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: (CGFloat(band) * 0.35 + 0.4) * unit)), with: .color(Color(rgb: palette.sky)))
            }
        }

        let stretch = CGAffineTransform(scaleX: size.width / 180, y: size.height / 125)
        var ground = palette.ground.makeIterator()
        for layer in layers {
            switch layer {
            case .ground(let own, let path): context.fill(Path(svg: path).applying(stretch), with: .color(Color(rgb: ground.next() ?? own)))
            case .fixed(let color, let path): context.fill(Path(svg: path).applying(stretch), with: .color(Color(rgb: color)))
            case .glitter: context.fill(glitter(below: center, radius: radius, unit: unit), with: .color(Self.sunlight.opacity(0.8)))
            }
        }
    }

    private static let sunlight = Color(rgb: 0xFFF0BD)

    private func disc(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    private func rays(from center: CGPoint, reach: CGFloat) -> Path {
        var rays = Path()
        for step in 0..<36 {
            let turn = CGAffineTransform(translationX: center.x, y: center.y).rotated(by: CGFloat(step) * .pi / 18)
            rays.move(to: center)
            rays.addLine(to: CGPoint(x: -reach * 0.048, y: -reach).applying(turn))
            rays.addLine(to: CGPoint(x: reach * 0.048, y: -reach).applying(turn))
            rays.closeSubpath()
        }
        return rays
    }

    private func glitter(below sun: CGPoint, radius: CGFloat, unit: CGFloat) -> Path {
        var bars = Path()
        for step in 0..<6 {
            let width = radius * (1.7 - CGFloat(step) * 0.23)
            let sway = radius * (step.isMultiple(of: 2) ? -0.08 : 0.12)
            bars.addRect(CGRect(x: sun.x - width / 2 + sway, y: sun.y + (2.2 + CGFloat(step) * 3.6) * unit, width: width, height: 1.5 * unit))
        }
        return bars
    }

    private func drawNight(in context: inout GraphicsContext, size: CGSize, unit: CGFloat, moon: CGPoint, radius: CGFloat, sky: Color) {
        let tips: [(x: CGFloat, y: CGFloat)] = [(1, 0), (0, 1), (-1, 0), (0, -1)]
        for (index, star) in Self.stars.enumerated() {
            let point = CGPoint(x: star.x * size.width, y: star.y * size.height)
            var shape = disc(point, (index.isMultiple(of: 3) ? 1.15 : 0.8) * unit)
            if index % 4 == 1 {
                // A few are four-point sparkles.
                let reach = 3.6 * unit
                shape = Path()
                shape.move(to: CGPoint(x: point.x, y: point.y - reach))
                for tip in tips { shape.addQuadCurve(to: CGPoint(x: point.x + tip.x * reach, y: point.y + tip.y * reach), control: point) }
            }
            context.fill(shape, with: .color(Self.sunlight))
        }
        context.fill(disc(moon, radius), with: .color(Self.sunlight))
        // The sky covers part of the disc, which leaves a crescent.
        context.fill(disc(CGPoint(x: moon.x + radius * 0.46, y: moon.y - radius * 0.24), radius * 0.84), with: .color(sky))
    }

    // MARK: Color

    /// Sky and ground colors for a scene. The first tint lights the sky; the
    /// ground moves toward the second one, layer by layer.
    func palette(tints: [Int]) -> (sky: Int, ground: [Int]) {
        let near = tints.first.map { Tint(from: anchor, to: $0) } ?? Tint()
        let far = tints.dropFirst().first.map { Tint(from: anchor, to: $0) } ?? near
        let own = layers.compactMap { layer -> Int? in if case .ground(let color, _) = layer { color } else { nil } }
        let ground = own.enumerated().map { index, color in
            near.mixed(with: far, Double(index + 1) / Double(own.count)).applied(to: color)
        }
        return (near.applied(to: sky), ground)
    }
}

/// Turns a landscape's colors toward a light's color. Lightness stays, so text
/// that reads on the original reads on every tint.
nonisolated private struct Tint: Equatable {
    var angle = 0.0
    var chroma = 1.0

    init() {}
    init(from anchor: Int, to color: Int) {
        guard anchor != color else { return }
        let from = OKLab(anchor), to = OKLab(color)
        angle = atan2(to.b, to.a) - atan2(from.b, from.a)
        chroma = min(1.3, max(0.55, to.chroma / from.chroma))
    }

    func mixed(with other: Tint, _ amount: Double) -> Tint {
        var tint = self
        tint.angle += (other.angle - angle).remainder(dividingBy: 2 * .pi) * amount // the short way around
        tint.chroma += (other.chroma - chroma) * amount
        return tint
    }

    func applied(to color: Int) -> Int {
        guard self != Tint() else { return color }
        var lab = OKLab(color)
        let x = cos(angle) * chroma, y = sin(angle) * chroma
        (lab.a, lab.b) = (lab.a * x - lab.b * y, lab.a * y + lab.b * x)
        return lab.rgb
    }
}

/// Björn Ottosson's OKLab, where equal lightness looks equally light in any hue.
nonisolated private struct OKLab {
    var l, a, b: Double
    var chroma: Double { hypot(a, b) }

    init(_ rgb: Int) {
        let red = ScreenColorMath.linear(UInt8((rgb >> 16) & 255)), green = ScreenColorMath.linear(UInt8((rgb >> 8) & 255)), blue = ScreenColorMath.linear(UInt8(rgb & 255))
        let long = cbrt(0.4122214708 * red + 0.5363325363 * green + 0.0514459929 * blue)
        let medium = cbrt(0.2119034982 * red + 0.6806995451 * green + 0.1073969566 * blue)
        let short = cbrt(0.0883024619 * red + 0.2817188376 * green + 0.6299787005 * blue)
        l = 0.2104542553 * long + 0.793617785 * medium - 0.0040720468 * short
        a = 1.9779984951 * long - 2.428592205 * medium + 0.4505937099 * short
        b = 0.0259040371 * long + 0.7827717662 * medium - 0.808675766 * short
    }

    var rgb: Int {
        let long = pow(l + 0.3963377774 * a + 0.2158037573 * b, 3)
        let medium = pow(l - 0.1055613458 * a - 0.0638541728 * b, 3)
        let short = pow(l - 0.0894841775 * a - 1.291485548 * b, 3)
        func channel(_ linear: Double) -> Int { Int(ScreenColorMath.srgb(linear).rounded()) }
        let red = channel(4.0767416621 * long - 3.3077115913 * medium + 0.2309699292 * short)
        let green = channel(-1.2684380046 * long + 2.6097574011 * medium - 0.3413193965 * short)
        let blue = channel(-0.0041960863 * long - 0.7034186147 * medium + 1.707614701 * short)
        return red << 16 | green << 8 | blue
    }
}

// MARK: - Paths and grain

extension Path {
    /// SVG path data with the absolute commands M, L, H, V, Q, T and Z.
    nonisolated init(svg: String) {
        self.init()
        var rest = Substring(svg), control = CGPoint.zero
        while let command = rest.popFirst() {
            let end = rest.firstIndex(where: \.isLetter) ?? rest.endIndex
            let numbers = rest[..<end].split(separator: " ").compactMap { Double($0) }
            rest = rest[end...]
            let here = currentPoint ?? .zero
            let points = stride(from: 0, to: numbers.count - 1, by: 2).map { CGPoint(x: numbers[$0], y: numbers[$0 + 1]) }
            switch command {
            case "M": move(to: points[0])
            case "L": for point in points { addLine(to: point) }
            case "H": addLine(to: CGPoint(x: numbers[0], y: here.y))
            case "V": addLine(to: CGPoint(x: here.x, y: numbers[0]))
            case "Q":
                control = points[0]
                addQuadCurve(to: points[1], control: control)
            case "T":
                control = CGPoint(x: here.x * 2 - control.x, y: here.y * 2 - control.y)
                addQuadCurve(to: points[0], control: control)
            default: closeSubpath()
            }
        }
    }
}

/// Film grain to tile over the artwork: one-pixel black and white specks, none
/// more than 10% opaque.
private let grain: CGImage? = {
    let side = 512
    var seed = 71, pixels = [UInt8](repeating: 0, count: side * side * 4)
    for start in stride(from: 0, to: pixels.count, by: 4) {
        seed = seed * 16807 % 2147483647
        let alpha = UInt8(seed % 26), level = seed.isMultiple(of: 2) ? 0 : alpha // premultiplied
        (pixels[start], pixels[start + 1], pixels[start + 2], pixels[start + 3]) = (level, level, level, alpha)
    }
    guard let data = CGDataProvider(data: Data(pixels) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4, space: space,
                   bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                   provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}()

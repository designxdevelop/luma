import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif
import LumaCore

// Luma's visual language, "Horizon": warm stone or charcoal surfaces, bold type,
// rust for actions, green for switches, and blocks in each light's own colors.
// Every color resolves for light and dark. Ratios below are WCAG contrast.

extension Color {
    nonisolated init(rgb: Int) { self.init(red: Double((rgb >> 16) & 255) / 255, green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255) }

    /// Window background behind pages.
    static let canvas = dynamic(light: 0xEEEDE8, dark: 0x161819)
    /// Cards, slabs, and grouped content.
    static let surface = dynamic(light: 0xFFFEFA, dark: 0x272A2C)
    /// Wells inside cards: code samples, inline fields, segment tracks.
    static let well = dynamic(light: 0xE4E3DD, dark: 0x34383A)
    /// The raised choice in a `CapsulePicker`.
    static let segment = dynamic(light: 0xFFFEFA, dark: 0x4D5254)
    /// Blocks that aren't lit.
    static let track = dynamic(light: 0xD9D9D3, dark: 0x45494A)
    /// The thin edge that keeps a near-white block visible on a card.
    static let blockEdge = dynamic(light: 0x201614, dark: 0xFFFFFF, lightAlpha: 0.26, darkAlpha: 0.19)
    /// Hairline borders and separators.
    static let hairline = dynamic(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.07, darkAlpha: 0.08)
    /// Text. Secondary text is 4.8:1 or more on the page, cards, and wells.
    static let ink = dynamic(light: 0x25272A, dark: 0xF9F6EF)
    static let inkSecondary = dynamic(light: 0x60615E, dark: 0xB6B7B4)
    /// Rust for text and icons that act; also the app-wide `.tint`. 5:1 or more
    /// on the page, cards, and wells, and 4.6:1 or more on its own 12% pill.
    static let lumaAccent = dynamic(light: 0xA63820, dark: 0xFF997A)
    /// Rust behind white labels: prominent buttons and chosen chips. Labels are
    /// 4.8:1 or more in both modes; the fill is 3:1 against dark cards.
    static let lumaAccentFill = dynamic(light: 0xA63820, dark: 0xC04E33)
    /// Switches that are on (`lumaSwitch()`).
    static let lumaSwitch = dynamic(light: 0x33675B, dark: 0x579887)
    /// The dimmer is dark in both modes, so every light color shows on it.
    static let dimmer = Color(rgb: 0x302927)
    static let dimmerUnlit = Color(rgb: 0x584E48)
    /// Status colors, each at least 4.6:1 as text on the page, cards, wells, and
    /// their own 12% pill.
    static let success = dynamic(light: 0x186A3B, dark: 0x4CD483)
    static let warning = dynamic(light: 0x855000, dark: 0xFFB340)
    static let danger = dynamic(light: 0xAE2A25, dark: 0xFF7A70)
    /// Kept for older call sites; the sidebar now uses the system material.
    static let sidebar = canvas

    // nonisolated: SwiftUI resolves dynamic colors on its render thread during animations.
    nonisolated private static func dynamic(light: Int, dark: Int, lightAlpha: Double = 1, darkAlpha: Double = 1) -> Color {
        #if os(macOS)
        Color(nsColor: NSColor(name: nil) { @Sendable appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let rgb = isDark ? dark : light
            return NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: isDark ? darkAlpha : lightAlpha)
        })
        #else
        Color(uiColor: UIColor { @Sendable traits in
            let isDark = traits.userInterfaceStyle == .dark
            let rgb = isDark ? dark : light
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: isDark ? darkAlpha : lightAlpha)
        })
        #endif
    }
}

// MARK: - Type

/// A design size that still follows Dynamic Type; plain `.system(size:)` doesn't.
private struct ScaledFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    init(_ size: CGFloat, _ weight: Font.Weight) {
        // Grows on the curve of the system style nearest in size.
        let style: Font.TextStyle = switch size {
        case ..<13: .caption
        case ..<15: .footnote
        case ..<17: .subheadline
        case ..<20: .body
        case ..<22: .title3
        case ..<28: .title2
        case ..<34: .title
        default: .largeTitle
        }
        _size = ScaledMetric(wrappedValue: size, relativeTo: style)
        self.weight = weight
    }
    func body(content: Content) -> some View { content.font(.system(size: size, weight: weight)) }
}

extension View {
    func scaledFont(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View { modifier(ScaledFont(size, weight)) }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: Self { self }
    var title: String { switch self { case .system: "System"; case .light: "Light"; case .dark: "Dark" } }
    /// Applied app-wide so sheets, Settings, and the menu bar extra follow it.
    func apply() {
        #if os(macOS)
        NSApp?.appearance = switch self { case .system: nil; case .light: NSAppearance(named: .aqua); case .dark: NSAppearance(named: .darkAqua) }
        #else
        let style: UIUserInterfaceStyle = switch self { case .system: .unspecified; case .light: .light; case .dark: .dark }
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes { scene.windows.forEach { $0.overrideUserInterfaceStyle = style } }
        #endif
    }
}

enum Links {
    static let source = URL(string: "https://github.com/designxdevelop/luma")!
    static let issues = URL(string: "https://github.com/designxdevelop/luma/issues")!
    /// Govee issues keys in the Govee Home app (Profile › Settings › Apply for API Key) and emails them.
    static let goveeAPIKey = URL(string: "https://developer.govee.com/reference/apply-you-govee-api-key")!
    static let attribution = "Luma is an open-source project built by Design X Develop LLC."
    static let warranty = "Provided as is, without warranty."
    static var version: String {
        let info = Bundle.main.infoDictionary
        guard let short = info?["CFBundleShortVersionString"] as? String else { return "Development build" }
        return "Version \(short)" + ((info?["CFBundleVersion"] as? String).map { " (\($0))" } ?? "")
    }
}

// MARK: - Light color

extension LightDevice {
    /// The best visual approximation of what the light is emitting right now.
    var displayColor: Color {
        if let k = colorTemperature, k > 0 { return kelvinColor(k) }
        return Color(rgb: rgb ?? 0xFFC98F)
    }
    private var kindText: String { (sku + " " + name).lowercased() }
    private func isKind(_ words: String...) -> Bool { words.contains { kindText.contains($0) } }
    /// Filled while the light is on, outlined while it is off or unknown.
    var symbol: String {
        let base = isKind("strip", "rope", "sofa", "neon", "ribbon") ? "light.ribbon"
            : isKind("tv", "backlight") ? "tv"
            : isKind("bar", "panel") ? "light.panel"
            : isKind("lamp") ? "lamp.floor" : "lightbulb"
        return isLit ? base + ".fill" : base
    }
    var connection: Connection {
        if isDemo { return .demo }
        if online == false { return .offline }
        return ip != nil ? .local : .cloud
    }
    enum Connection {
        case local, cloud, demo, offline
        var label: String { switch self { case .local: "Local"; case .cloud: "Cloud"; case .demo: "Sample"; case .offline: "Offline" } }
        var help: String {
            switch self {
            case .local: "Controlled directly on your Wi-Fi. Changes are confirmed by the light."
            case .cloud: "Controlled through your Govee account. Changes are confirmed when Govee reports them."
            case .demo: "A sample light. Nothing real is controlled."
            case .offline: "Govee reports this light as offline. Check its power and Wi-Fi."
            }
        }
        var icon: String { switch self { case .local: "wifi"; case .cloud: "cloud"; case .demo: "sparkles"; case .offline: "wifi.slash" } }
        var tint: Color { switch self { case .local, .cloud: .inkSecondary; case .demo: .lumaAccent; case .offline: .danger } }
    }
}

/// Approximates black-body color for a white temperature (Tanner Helland's fit).
func kelvinColor(_ kelvin: Int) -> Color {
    let t = Double(min(max(kelvin, 1000), 40000)) / 100
    let r = t <= 66 ? 255 : 329.698727446 * pow(t - 60, -0.1332047592)
    let g = t <= 66 ? 99.4708025861 * log(t) - 161.1195681661 : 288.1221695283 * pow(t - 60, -0.0755148492)
    let b = t >= 66 ? 255 : t <= 19 ? 0 : 138.5177312231 * log(t - 10) - 305.0447927307
    func c(_ v: Double) -> Double { min(max(v, 0), 255) / 255 }
    return Color(red: c(r), green: c(g), blue: c(b))
}

func rgbValue(of color: Color) -> Int? {
    #if os(macOS)
    guard let c = NSColor(color).usingColorSpace(.sRGB) else { return nil }
    let (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
    #else
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
    guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: nil) else { return nil }
    (r, g, b) = (min(max(r, 0), 1), min(max(g, 0), 1), min(max(b, 0), 1))
    #endif
    return (Int((r * 255).rounded()) << 16) | (Int((g * 255).rounded()) << 8) | Int((b * 255).rounded())
}

/// WCAG relative luminance, 0...1.
func luminance(_ rgb: Int) -> Double {
    0.2126 * ScreenColorMath.linear(UInt8((rgb >> 16) & 255)) + 0.7152 * ScreenColorMath.linear(UInt8((rgb >> 8) & 255)) + 0.0722 * ScreenColorMath.linear(UInt8(rgb & 255))
}

/// Near-black or white, whichever reads better on a light's colors.
func glyphColor(on colors: [Color]) -> Color {
    let values = colors.compactMap { rgbValue(of: $0) }.map { luminance($0) }
    return values.reduce(0, +) / Double(max(1, values.count)) > 0.2 ? Color(rgb: 0x201A19) : .white
}

extension LightDevice {
    var isLit: Bool { power == true && online != false }
    var hasPalette: Bool { (palette?.count ?? 0) > 1 }
    /// What to draw the light with: the palette Luma last sent (segments, a known scene), else its one color.
    var lookColors: [Color] {
        if let palette, hasPalette { return palette.map { Color(rgb: $0) } }
        return [displayColor]
    }
}

// MARK: - Blocks

/// Equal blocks across a width.
nonisolated func blockFrames(_ count: Int, in size: CGSize, gap: CGFloat) -> [CGRect] {
    let width = max(0, (size.width - gap * CGFloat(count - 1)) / CGFloat(max(count, 1)))
    return (0..<count).map { CGRect(x: CGFloat($0) * (width + gap), y: 0, width: width, height: size.height) }
}

/// A light's level as 36 blocks. Lit blocks carry its colors in strip order;
/// a dashed line instead of blocks means the light hasn't reported.
struct BlockMeter: View, Animatable {
    private static let count = 36
    private let colors: [Color]
    private let fraction: Double
    private let unknown: Bool
    /// Follows `fraction` in an animation, so blocks light one after another.
    private var shown: Double

    init(colors: [Color], fraction: Double, unknown: Bool = false) {
        self.colors = colors.isEmpty ? [.track] : colors
        self.fraction = fraction
        self.unknown = unknown
        shown = fraction
    }

    nonisolated var animatableData: Double {
        get { shown }
        set { shown = newValue }
    }

    private func blocks(at fraction: Double) -> Int {
        fraction > 0 ? max(1, Int((Double(Self.count) * min(fraction, 1)).rounded())) : 0
    }

    var body: some View {
        let count = Self.count, lit = blocks(at: shown), span = max(lit, blocks(at: fraction), 1)
        let colors = colors, unknown = unknown
        let track = Color.track, edge = Color.blockEdge, dash = Color.inkSecondary.opacity(0.55)
        // @Sendable: SwiftUI may draw off the main thread during an animation.
        Canvas { @Sendable context, size in
            for (index, frame) in blockFrames(count, in: size, gap: 2).enumerated() {
                let block = Path(roundedRect: frame, cornerRadius: 1)
                if index < lit {
                    context.fill(block, with: .color(colors[index * colors.count / span]))
                    context.stroke(Path(roundedRect: frame.insetBy(dx: 0.35, dy: 0.35), cornerRadius: 1), with: .color(edge), lineWidth: 0.7)
                } else if unknown {
                    context.fill(Path(frame.insetBy(dx: 0, dy: 3)), with: .color(dash)) // not outlines: white light looks like that
                } else {
                    context.fill(block, with: .color(track))
                }
            }
        }
        .frame(height: 7)
        .accessibilityHidden(true)
    }
}

/// Colors side by side, one block each: painted segments, a palette, an effect.
struct LookStrip: View {
    let colors: [Color]
    var height: CGFloat = 12
    var body: some View {
        let colors = colors, track = Color.track, edge = Color.blockEdge
        Canvas { @Sendable context, size in
            for (color, frame) in zip(colors, blockFrames(colors.count, in: size, gap: 2)) {
                let block = Path(roundedRect: frame, cornerRadius: 2)
                context.fill(block, with: .color(track)) // Shows through as a color fades out.
                context.fill(block, with: .color(color))
                context.stroke(Path(roundedRect: frame.insetBy(dx: 0.35, dy: 0.35), cornerRadius: 2), with: .color(edge), lineWidth: 0.7)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Drag or tap anywhere on a row of blocks. Positions arrive as 0...1 across the
/// blocks; the padding beside them counts as the nearest end.
struct BlockDrag<Blocks: View>: View {
    var inset: CGFloat = 16
    let enabled: Bool
    let onChange: (Double) -> Void
    let onEnd: () -> Void
    @ViewBuilder var blocks: Blocks
    var body: some View {
        GeometryReader { proxy in
            blocks.padding(.horizontal, inset)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { touch in
                        let position = Double((touch.location.x - inset) / max(1, proxy.size.width - inset * 2))
                        onChange(min(max(position, 0), 1))
                    }
                    .onEnded { _ in onEnd() },
                    including: enabled ? .all : .none)
        }
    }
}

// MARK: - Shared views

/// Standard grouped surface. Use for every top-level block on a page.
struct Card<Content: View>: View {
    var padding: CGFloat = compactSpacing(20, 16)
    @ViewBuilder var content: Content
    var body: some View {
        content.padding(padding).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
/// Older name kept so untouched pages still compile.
typealias Panel = Card

/// Page header: a large title, one line of context, and trailing actions.
struct PageHeader<Actions: View>: View {
    let title: String
    var subtitle: String?
    @ViewBuilder var actions: Actions
    var body: some View {
        if Actions.self == EmptyView.self {
            titles
        } else {
            // Actions drop below the title when the page is too narrow (iPhone).
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    titles
                    Spacer(minLength: 8)
                    HStack(spacing: compactSpacing(8, 4)) { actions }.controlSize(.regular).fixedSize()
                }
                VStack(alignment: .leading, spacing: 12) {
                    titles
                    HStack(spacing: 8) { actions }.controlSize(.regular).fixedSize()
                }
                VStack(alignment: .leading, spacing: 12) {
                    titles
                    VStack(alignment: .leading, spacing: 8) { actions }.controlSize(.regular)
                }
            }
        }
    }
    private var titles: some View {
        VStack(alignment: .leading, spacing: 3) {
            // A single word can't wrap, so it shrinks to fit instead of breaking.
            Text(title).tracking(compactSpacing(-0.8, -1.9)).scaledFont(compactSpacing(28, 38), .bold).foregroundStyle(Color.ink)
                .lineLimit(title.contains(" ") ? nil : 1).minimumScaleFactor(0.5).accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle).scaledFont(compactSpacing(13, 14), .medium).foregroundStyle(Color.inkSecondary).monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
extension PageHeader where Actions == EmptyView {
    init(title: String, subtitle: String? = nil) { self.init(title: title, subtitle: subtitle) { EmptyView() } }
}
/// Older name kept so untouched pages still compile.
struct PageHeading: View {
    let title: String
    let subtitle: String
    var body: some View { PageHeader(title: title, subtitle: subtitle) }
}

/// Section title inside a page, with an optional trailing accessory.
struct SectionHeader<Accessory: View>: View {
    let title: String
    var detail: String?
    @ViewBuilder var accessory: Accessory
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).tracking(compactSpacing(-0.2, 0)).scaledFont(compactSpacing(15, 17), .bold).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).scaledFont(compactSpacing(12, 13)).foregroundStyle(Color.inkSecondary).monospacedDigit() }
            Spacer(minLength: 8)
            accessory
        }
    }
}
extension SectionHeader where Accessory == EmptyView {
    init(_ title: String, detail: String? = nil) { self.init(title: title, detail: detail) { EmptyView() } }
}

/// Compact status capsule: "Local", "Running", "Offline", "Updating…".
struct StatusPill: View {
    let text: String
    var icon: String?
    var tint: Color = .inkSecondary
    var busy = false
    var body: some View {
        HStack(spacing: 4) {
            if busy { ProgressView().controlSize(.mini).scaleEffect(0.7).frame(width: 10, height: 10) }
            else if let icon { Image(systemName: icon).imageScale(.small) }
            Text(text).lineLimit(1)
        }
        .scaledFont(compactSpacing(11, 12), .semibold).foregroundStyle(tint)
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(tint.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// A light's symbol on a disc of its colors, for lists. Gray while it is off.
struct LightOrb: View {
    let device: LightDevice
    var size: CGFloat = 44
    var body: some View {
        let on = device.isLit, colors = device.lookColors
        ZStack {
            Circle().fill(Color.track)
            if on { Circle().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing)) }
            Circle().strokeBorder(Color.blockEdge, lineWidth: on ? 0.7 : 0)
            Image(systemName: device.symbol).font(.system(size: size * 0.44, weight: .medium))
                .foregroundStyle(on ? glyphColor(on: colors) : Color.inkSecondary)
        }
        .frame(width: size, height: size)
        .opacity(device.online == false ? 0.6 : 1)
        .animation(.easeOut(duration: 0.2), value: on)
        .animation(.easeOut(duration: 0.2), value: device.rgb)
        .animation(.easeOut(duration: 0.2), value: device.palette)
        .accessibilityHidden(true)
    }
}

/// Centered placeholder for empty lists and first-run states.
struct EmptyState<Actions: View>: View {
    let icon: String
    let title: String
    let message: String
    @ViewBuilder var actions: Actions
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 28)).foregroundStyle(Color.lumaAccent).frame(height: 36).accessibilityHidden(true)
            Text(title).scaledFont(compactSpacing(16, 19), .bold).foregroundStyle(Color.ink).multilineTextAlignment(.center)
            Text(message).scaledFont(compactSpacing(13, 14)).foregroundStyle(Color.inkSecondary).multilineTextAlignment(.center).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) { actions }.padding(.top, 6)
        }.frame(maxWidth: .infinity).padding(.vertical, 36).padding(.horizontal, 20)
    }
}
extension EmptyState where Actions == EmptyView {
    init(icon: String, title: String, message: String) { self.init(icon: icon, title: title, message: message) { EmptyView() } }
}

/// Inline error or confirmation text placed directly under the control that caused it.
struct InlineMessage: View {
    let text: String
    var isError = true
    var body: some View {
        Label(text, systemImage: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
            .scaledFont(compactSpacing(12, 13)).foregroundStyle(isError ? Color.warning : Color.success)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}

/// Monospaced block with a copy action for URLs and sample requests.
struct CodeBlock: View {
    let text: String
    var copyLabel = "Copy"
    @State private var copied = false
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text(text).font(.system(size: 11.5, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            Button { copyToPasteboard(text); copied = true } label: { Label(copied ? "Copied" : copyLabel, systemImage: copied ? "checkmark" : "doc.on.doc").labelStyle(.iconOnly) }
                .buttonStyle(.borderless).help(copied ? "Copied" : copyLabel).accessibilityLabel(copyLabel)
        }
        .padding(12).background(Color.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .task(id: copied) { if copied { try? await Task.sleep(for: .seconds(1.5)); copied = false } }
    }
}

func copyToPasteboard(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
}

/// Brightness as a wall of blocks: drag (or tap) anywhere on them to set it. The
/// white block is the edge a finger moves.
///
/// Holds a local draft while dragging so telemetry or pending-state updates
/// cannot snap the blocks back mid-drag. A drag commits once on release, and
/// only if the freshest requested value differs; accessibility adjustments
/// commit immediately.
struct BrightnessBar: View {
    private static let count = 40
    let store: HomeStore
    let device: LightDevice
    @State private var draft: Int?
    private var value: Int { draft ?? device.brightness ?? 0 }
    private var enabled: Bool { device.supports("brightness") && device.online != false }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sun.max.fill").scaledFont(15)
                Text("Brightness").scaledFont(17, .semibold)
                Spacer(minLength: 8)
                if device.online == false {
                    Label("Offline", systemImage: "wifi.slash").scaledFont(17, .semibold)
                } else {
                    Text(device.brightness == nil && draft == nil ? "—" : "\(value)%").tracking(-2).scaledFont(30, .black).monospacedDigit()
                }
            }
            .lineLimit(1).minimumScaleFactor(0.4)
            .foregroundStyle(.white).frame(minHeight: 36)
            .padding(.horizontal, 16).padding(.top, 15)
            BlockDrag(enabled: enabled) { position in
                let next = brightnessPercent(at: position)
                draft = next
                store.streamManualBrightness(next, to: device.id)
            } onEnd: {
                if let draft { request(draft) }
                draft = nil
            } blocks: {
                blocks.frame(height: 73).padding(.vertical, 18)
            }
            .frame(height: 109)
        }
        .background(Color.dimmer, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .opacity(device.supports("brightness") ? 1 : 0.5)
        .accessibilityElement()
        .accessibilityLabel("Brightness for \(device.name)")
        .accessibilityValue(device.online == false ? "Offline" : device.brightness.map { "\($0) percent" } ?? "Unknown")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: request(min(100, value + 10))
            case .decrement: request(max(1, value - 10))
            @unknown default: break
            }
        }
        #if os(macOS)
        .help("Drag to set brightness")
        #endif
    }

    /// Faint while the light is off, unlit while it can't be reached.
    private var blocks: some View {
        let count = Self.count, colors = device.lookColors, unlit = Color.dimmerUnlit
        let lit = device.online == false || value <= 0 ? 0 : max(1, Int((Double(count * value) / 100).rounded()))
        let opacity = device.power == false && draft == nil ? 0.35 : 1
        return Canvas { @Sendable context, size in
            for (index, frame) in blockFrames(count, in: size, gap: 3).enumerated() {
                let block = Path(roundedRect: frame, cornerRadius: 2)
                context.fill(block, with: .color(unlit))
                guard index < lit else { continue }
                let color: Color = index == lit - 1 ? .white : colors[index * colors.count / lit]
                context.fill(block, with: .color(color.opacity(opacity)))
            }
        }
    }

    private func request(_ value: Int) {
        guard store.devices.first(where: { $0.id == device.id })?.brightness != value else { return }
        store.perform(.brightness(value), ids: [device.id])
    }
}

/// Whole-percent brightness for a 0...1 point on the dimmer; the light's minimum is 1%.
func brightnessPercent(at position: Double) -> Int { min(100, max(1, Int((position * 100).rounded()))) }

/// Something under way or waiting for a choice, with its actions. Without an
/// icon it shows a spinner.
struct StatusCard<Actions: View>: View {
    let title: String
    var detail: String?
    var icon: String?
    var tint: Color = .lumaAccent
    /// How far along it is, or its colors.
    var meter: BlockMeter?
    /// Actions go under the text, side by side.
    var stacked = false
    @ViewBuilder var actions: Actions
    @Environment(\.dynamicTypeSize) private var typeSize
    var body: some View {
        let stacked = stacked || typeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 10))
        VStack(alignment: .leading, spacing: 8) {
            layout {
                HStack(spacing: 12) {
                    Group {
                        if let icon { Image(systemName: icon).scaledFont(18, .medium).foregroundStyle(tint) } else { ProgressView().controlSize(.small) }
                    }
                    .frame(minWidth: 22).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(title).scaledFont(15, .semibold).foregroundStyle(Color.ink)
                        if let detail { Text(detail).scaledFont(13).foregroundStyle(Color.inkSecondary).monospacedDigit() }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .combine)
                    Spacer(minLength: 0)
                }
                .padding(.vertical, stacked ? 4 : 0)
                HStack(spacing: 5) { actions }.padding(.leading, stacked ? -6 : 0)
            }
            if let meter { meter.padding(.trailing, 6).padding(.bottom, 6) }
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 8)
        .frame(maxWidth: .infinity, minHeight: compactSpacing(48, 60), alignment: .leading)
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Buttons

/// Horizon's flat buttons: a slab on the page, or with `.canvas` a pill on a card.
struct SlabButtonStyle: ButtonStyle {
    var tint: Color = .ink
    var fill: Color = .surface
    var radius: CGFloat = 11
    var wide = false
    /// Space beside the label. Buttons without a fill need less.
    var inset: CGFloat = 14
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.imageScale(.small)
            .lineLimit(1).minimumScaleFactor(0.7)
            .scaledFont(compactSpacing(13, 15), .semibold).foregroundStyle(tint)
            .padding(.horizontal, inset)
            .frame(maxWidth: wide ? .infinity : nil, minHeight: compactSpacing(32, 44))
            .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .contentShape(Rectangle())
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.6 : 1)
    }
}
extension ButtonStyle where Self == SlabButtonStyle {
    /// On the page, in a card's color.
    static var slab: SlabButtonStyle { .init() }
    /// On a card, in the page's color.
    static var pill: SlabButtonStyle { .init(fill: .canvas, radius: 22) }
    /// The one thing to do next.
    static var filled: SlabButtonStyle { .init(tint: .white, fill: .lumaAccentFill, radius: 22) }
}

/// Gives way a little under a finger; with Reduce Motion it only dims.
struct PressStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

extension View {
    /// The system's prominent button, white on rust in both modes.
    func prominentButton() -> some View { buttonStyle(.borderedProminent).tint(Color.lumaAccentFill) }
    /// A switch that is green when on, so it doesn't read as an action.
    func lumaSwitch() -> some View { toggleStyle(.switch).tint(Color.lumaSwitch) }
}

// MARK: - Platform modifiers

extension View {
    /// Checkbox on macOS; iOS has no checkbox style, so a standard switch.
    @ViewBuilder func checkboxToggle() -> some View {
        #if os(macOS)
        toggleStyle(.checkbox)
        #else
        lumaSwitch()
        #endif
    }

    /// Escape on macOS; iOS has no exit command.
    @ViewBuilder func onExitCommandIfAvailable(perform action: @escaping () -> Void) -> some View {
        #if os(macOS)
        onExitCommand(perform: action)
        #else
        self
        #endif
    }
}

/// Space beside a page's content: roomy on the Mac, phone-sized on iOS.
let pageMargin = compactSpacing(28, 18)

extension View {
    /// Page margins. A phone's large titles start right under the status bar.
    func pagePadding() -> some View {
        #if os(macOS)
        padding(pageMargin)
        #else
        padding(.horizontal, pageMargin).padding(.top, UIDevice.current.userInterfaceIdiom == .pad ? 16 : 5).padding(.bottom, 24)
        #endif
    }

    /// Fixed sheet size on the Mac; iOS sheets fill the presentation.
    @ViewBuilder func sheetFrame(width: CGFloat, height: CGFloat? = nil) -> some View {
        #if os(macOS)
        frame(width: width, height: height)
        #else
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        #endif
    }
}

/// Mac value, or the tighter iOS one.
func compactSpacing(_ mac: CGFloat, _ iOS: CGFloat) -> CGFloat {
    #if os(macOS)
    mac
    #else
    iOS
    #endif
}

/// Wording that differs between the Mac (menu bar, always running) and iOS
/// (foreground only).
enum PlatformCopy {
    #if os(macOS)
    static let device = "Mac"
    static let keychain = "macOS Keychain"
    static let tapVerb = "Click"
    static let scheduleNote = "Times use this Mac’s time zone. Luma must be running (the menu bar is fine) and your Mac awake. Missed times are skipped, and a scene that’s already running blocks another from starting. With iCloud failover, the chosen primary runs it and the fallback takes over only if the primary hasn’t claimed it within 90 seconds; times then use the time zone saved with the failover setting, and runs more than 10 minutes late are skipped."
    static let scenesEmpty = "Save your lighting as scenes you can run from the menu bar, schedules, and webhooks."
    static let scenesWhere = "Run them here, from the menu bar, on a schedule, or with a webhook."
    static let storageNote = "Closing the window keeps Luma in your menu bar so schedules and webhooks keep working. Quit Luma to stop them. Scenes and schedules are saved on this Mac; your API key and webhook token stay in the macOS Keychain. Activity is also saved locally in Luma’s activity.log for troubleshooting."
    #else
    static var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }
    static let tapVerb = "Tap"
    static let keychain = "iOS Keychain"
    static var scheduleNote: String { "Times use this \(device)’s time zone. iOS pauses apps in the background, so schedules and webhooks run only while Luma is open. Missed times are skipped, and a scene that’s already running blocks another from starting. With iCloud failover, the chosen primary runs it and the fallback takes over only if the primary hasn’t claimed it within 90 seconds; times then use the time zone saved with the failover setting, and runs more than 10 minutes late are skipped." }
    static let scenesEmpty = "Save your lighting as scenes you can run here, on a schedule, or with a webhook."
    static let scenesWhere = "Run them here, on a schedule, or with a webhook."
    static var storageNote: String { "Schedules and webhooks run only while Luma is open; iOS pauses them in the background. Scenes and schedules are saved on this \(device); your API key and webhook token stay in the iOS Keychain. Activity is also saved locally in Luma’s activity.log for troubleshooting." }
    #endif
}

// MARK: - Redesign helpers

extension LightDevice {
    /// Plain-language look for lists: "Amber · 65%", "Warm white · 40%", "Off".
    var lookDescription: String {
        if online == false { return "Offline" }
        guard power != false else { return "Off" }
        let look: String? = if hasPalette { "Gradient" } else if let k = colorTemperature, k > 0 { whiteName(k) } else { rgb.map(colorName) }
        return [look, brightness.map { "\($0)%" }].compactMap { $0 }.joined(separator: " · ")
    }
}

func whiteName(_ kelvin: Int) -> String { kelvin < 3300 ? "Warm white" : kelvin < 5000 ? "Neutral white" : "Daylight" }

/// A friendly hue name for an RGB value; low saturation reads as white.
func colorName(_ rgb: Int) -> String {
    let r = Double((rgb >> 16) & 255) / 255, g = Double((rgb >> 8) & 255) / 255, b = Double(rgb & 255) / 255
    let hi = max(r, g, b), lo = min(r, g, b), delta = hi - lo
    if hi < 0.08 { return "Black" }
    if delta / hi < 0.2 { return "White" }
    var hue: Double = hi == r ? (g - b) / delta : hi == g ? 2 + (b - r) / delta : 4 + (r - g) / delta
    hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
    let names: [(Double, String)] = [(15, "Red"), (38, "Orange"), (48, "Amber"), (68, "Yellow"), (160, "Green"), (195, "Teal"), (250, "Blue"), (290, "Purple"), (340, "Pink"), (360, "Red")]
    return names.first { hue < $0.0 }?.1 ?? "Red"
}

/// Names straight from Govee are often the model plus an ID ("H6199_6C77"); offer to rename those.
func looksLikeModelName(_ name: String, sku: String) -> Bool {
    name.caseInsensitiveCompare(sku) == .orderedSame || name.range(of: #"^[A-Z]\d{4}[A-Z0-9]*([ _-][A-Z0-9]{2,})?$"#, options: .regularExpression) != nil
}

import Foundation

public enum SpatialGradientDirection: String, CaseIterable, Codable, Sendable {
    case horizontal, vertical, diagonal, radial
}

public enum SpatialGradientPreset: String, CaseIterable, Codable, Sendable {
    case sunset, aurora, ocean, fire

    public var colors: [Int] {
        switch self {
        case .sunset: [0xFF5E62, 0xFF9966, 0xB24592]
        case .aurora: [0x00E5A0, 0x3FA9F5, 0x8A5CF6]
        case .ocean: [0x0077FF, 0x00C6D7, 0x6FE3E1]
        case .fire: [0xFF4E1F, 0xFF8A1F, 0xFFC46B]
        }
    }
}

/// A gradient in normalized floor-plan coordinates. Radial starts at the center.
public struct SpatialGradient: Codable, Equatable, Sendable {
    public var colors: [Int]
    public var direction: SpatialGradientDirection

    public init(colors: [Int], direction: SpatialGradientDirection = .horizontal) {
        self.colors = colors
        self.direction = direction
    }

    public func color(x: Double, y: Double) -> Int {
        let x = AudioReactive.clamp01(x), y = AudioReactive.clamp01(y)
        let fraction = switch direction {
        case .horizontal: x
        case .vertical: y
        case .diagonal: (x + y) / 2
        case .radial: hypot(x - 0.5, y - 0.5) * sqrt(2)
        }
        return Self.sample(colors, at: fraction)
    }

    public func colors(for pins: [FloorPlanPin]) -> [String: Int] {
        var result: [String: Int] = [:]
        for pin in pins { result[pin.deviceID] = color(x: pin.x, y: pin.y) }
        return result
    }

    /// Evenly spaced stops, interpolated in linear light. Empty palettes produce black.
    public static func sample(_ colors: [Int], at fraction: Double) -> Int {
        guard !colors.isEmpty else { return 0 }
        let position = AudioReactive.clamp01(fraction) * Double(colors.count - 1)
        let index = Int(position), t = position - Double(index)
        let a = colors[index], b = colors[min(index + 1, colors.count - 1)]
        func channel(_ shift: Int) -> Int {
            let start = ScreenColorMath.linear(UInt8((a >> shift) & 255))
            let end = ScreenColorMath.linear(UInt8((b >> shift) & 255))
            return Int(ScreenColorMath.srgb(start + (end - start) * t).rounded())
        }
        return channel(16) << 16 | channel(8) << 8 | channel(0)
    }

    static func scaled(_ rgb: Int, by intensity: Double) -> Int {
        let gain = AudioReactive.clamp01(intensity)
        func channel(_ shift: Int) -> Int { Int((Double(rgb >> shift & 255) * gain).rounded()) }
        return channel(16) << 16 | channel(8) << 8 | channel(0)
    }
}

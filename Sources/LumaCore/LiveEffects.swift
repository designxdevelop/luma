import Foundation

public enum LiveEffectPreset: String, CaseIterable, Codable, Sendable {
    case aurora, ocean, candle, rainbow, breathe
}

public enum SpatialMode: String, CaseIterable, Codable, Sendable {
    case uniform, wave, mirrored
}

public struct LiveEffectConfig: Codable, Equatable, Sendable {
    public var preset: LiveEffectPreset
    public var spatialMode: SpatialMode
    /// Cycles per normal-speed cycle. 1 is the preset's original speed.
    public var speed: Double
    public var brightnessCap: Double

    public init(preset: LiveEffectPreset = .aurora, spatialMode: SpatialMode = .wave,
                speed: Double = 1, brightnessCap: Double = 80) {
        self.preset = preset
        self.spatialMode = spatialMode
        self.speed = speed
        self.brightnessCap = brightnessCap
    }
}

public struct LiveEffectOutput: Codable, Equatable, Sendable {
    /// Color and brightness for a single-zone light.
    public let rgb: Int
    public let brightness: Int
    /// Wire-ready colors with brightness baked in for independently addressable LEDs.
    public let colors: [Int]
}

public enum LiveEffectEngine: Sendable {
    /// Sample without retaining timers or per-light state. Seconds are relative to session start.
    public static func frame(_ config: LiveEffectConfig, elapsed: Double, count: Int) -> LiveEffectOutput {
        let seconds = elapsed.isFinite ? max(0, elapsed) : 0
        let speed = config.speed.isFinite ? min(4, max(0, config.speed)) : 1
        let cap = config.brightnessCap.isFinite ? min(100, max(1, config.brightnessCap)) : 80
        // Reduce before multiplication to keep all finite elapsed values representable.
        let phase = speed == 0 ? 0 : seconds.truncatingRemainder(dividingBy: 8 / speed) * speed / 8
        func target(at position: Double) -> LightTarget {
            let offset = switch config.spatialMode {
            case .uniform: 0.0
            case .wave: position
            case .mirrored: abs(position * 2 - 1)
            }
            let p = (phase + offset).truncatingRemainder(dividingBy: 1)
            let wave = (1 - cos(2 * .pi * p)) / 2
            let rgb: Int
            let gain: Double
            switch config.preset {
            case .aurora: rgb = SpatialGradient.sample(SpatialGradientPreset.aurora.colors, at: wave); gain = 0.75 + 0.25 * wave
            case .ocean: rgb = SpatialGradient.sample(SpatialGradientPreset.ocean.colors, at: wave); gain = 0.5 + 0.5 * wave
            case .candle:
                let flicker = (sin(2 * .pi * p * 7) + sin(2 * .pi * p * 13) + 2) / 4
                rgb = SpatialGradient.sample(SpatialGradientPreset.fire.colors, at: flicker); gain = 0.7 + 0.3 * flicker
            case .rainbow: rgb = AudioReactive.hueToRGB(p * 360); gain = 1
            case .breathe: rgb = 0xFFE1BC; gain = 0.15 + 0.85 * wave
            }
            return LightTarget(rgb: rgb, brightness: max(1, Int((cap * gain).rounded())))
        }
        let center = target(at: 0.5)
        let n = min(100, max(0, count))
        let zones = (0..<n).map { i in
            let target = target(at: (Double(i) + 0.5) / Double(n))
            return SpatialGradient.scaled(target.rgb, by: Double(target.brightness) / 100)
        }
        return LiveEffectOutput(rgb: center.rgb, brightness: center.brightness, colors: zones)
    }
}

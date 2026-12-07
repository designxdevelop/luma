import Foundation

public enum CircadianPreset: String, CaseIterable, Codable, Sendable {
    case balanced, focus, gentle
}

public struct CircadianConfig: Codable, Equatable, Sendable {
    public var preset: CircadianPreset
    /// Minutes after local midnight. A sleep time earlier than wake spans midnight.
    public var wakeMinute: Int
    public var sleepMinute: Int
    public var brightnessCap: Int

    public init(preset: CircadianPreset = .balanced, wakeMinute: Int = 420,
                sleepMinute: Int = 1320, brightnessCap: Int = 100) {
        self.preset = preset
        self.wakeMinute = wakeMinute
        self.sleepMinute = sleepMinute
        self.brightnessCap = brightnessCap
    }
}

public struct CircadianTarget: Codable, Equatable, Sendable {
    public let kelvin: Int
    public let brightness: Int
}

public enum CircadianEngine: Sendable {
    /// A smooth rise to midday and return to a warm night setting. Never changes power.
    public static func target(_ config: CircadianConfig, minuteOfDay: Int) -> CircadianTarget {
        func minute(_ n: Int) -> Int { (n % 1440 + 1440) % 1440 }
        let wake = minute(config.wakeMinute)
        let dayLength = minute(minute(config.sleepMinute) - wake)
        let elapsed = minute(minute(minuteOfDay) - wake)
        let daylight: Double
        if dayLength > 0 && elapsed < dayLength {
            // Zero slope at wake, midday, and sleep avoids visible jumps at the boundaries.
            daylight = (1 - cos(2 * .pi * Double(elapsed) / Double(dayLength))) / 2
        } else { daylight = 0 }
        let (warm, cool, night): (Int, Int, Double) = switch config.preset {
        case .balanced: (2200, 5200, 0.10)
        case .focus: (2700, 6500, 0.15)
        case .gentle: (2000, 4000, 0.05)
        }
        let cap = Double(min(100, max(1, config.brightnessCap)))
        return CircadianTarget(kelvin: warm + Int((Double(cool - warm) * daylight).rounded()),
                               brightness: max(1, Int((cap * (night + daylight * (1 - night))).rounded())))
    }
}

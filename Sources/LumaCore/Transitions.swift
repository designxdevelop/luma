import Foundation

public enum TransitionKind: String, CaseIterable, Codable, Sendable {
    case sleepFade, sunriseWake
}

public struct TransitionPlan: Codable, Equatable, Sendable {
    public var kind: TransitionKind
    public var durationSeconds: Double
    /// The starting brightness for sleep, or the final brightness for wake.
    public var brightness: Int
    /// The brighter endpoint's white temperature. The dim endpoint is 2000 K.
    public var kelvin: Int

    public init(kind: TransitionKind, durationSeconds: Double = 1800, brightness: Int = 80, kelvin: Int = 4500) {
        self.kind = kind
        self.durationSeconds = durationSeconds
        self.brightness = brightness
        self.kelvin = kelvin
    }
}

public enum TransitionEngine: Sendable {
    /// Sample elapsed seconds from launch (also works when resuming mid-transition).
    /// Passing the last dispatched time omits unchanged commands. Power changes once at each relevant boundary.
    public static func commands(for plan: TransitionPlan, elapsed: Double, previousElapsed: Double? = nil) -> [CapabilityCommand] {
        func sample(_ time: Double) -> (finished: Bool, brightness: Int, kelvin: Int) {
            let t = time.isNaN ? 0 : max(0, time)
            let duration = plan.durationSeconds.isFinite ? max(0, plan.durationSeconds) : 1800
            let progress = duration == 0 ? 1 : min(1, t / duration)
            let eased = progress * progress * (3 - 2 * progress)
            let gain = plan.kind == .sunriseWake ? eased : 1 - eased
            let bright = min(100, max(1, plan.brightness))
            let cool = min(9000, max(2000, plan.kelvin))
            return (progress >= 1, 1 + Int((Double(bright - 1) * gain).rounded()),
                    2000 + Int((Double(cool - 2000) * gain).rounded()))
        }
        let current = sample(elapsed)
        let previous = previousElapsed.map(sample)
        if plan.kind == .sleepFade && current.finished {
            return previous?.finished == true ? [] : [.power(false)]
        }
        var result: [CapabilityCommand] = []
        if plan.kind == .sunriseWake && previous == nil { result.append(.power(true)) }
        if previous?.brightness != current.brightness { result.append(.brightness(current.brightness)) }
        if previous?.kelvin != current.kelvin { result.append(.kelvin(current.kelvin)) }
        return result
    }
}

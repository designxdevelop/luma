import Foundation
import Observation
import LumaCore

@Observable final class CircadianController {
    var enabled = false { didSet { if enabled != oldValue { settingsChanged() } } }
    var config = CircadianConfig() { didSet { if config != oldValue { settingsChanged() } } }
    /// An empty selection follows all eligible lights, including newly discovered ones.
    var targetDeviceIDs: [String] = [] { didSet { if targetDeviceIDs != oldValue { settingsChanged() } } }
    private(set) var lastTarget = CircadianEngine.target(CircadianConfig(), minuteOfDay: 0)
    @ObservationIgnored var onApply: ((_ target: CircadianTarget, _ deviceIDs: [String]) -> Void)?
    @ObservationIgnored var onChange: (() -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var configuring = false

    init() { lastTarget = currentTarget() }

    func currentTarget(at date: Date = .now) -> CircadianTarget {
        let time = Calendar.current.dateComponents([.hour, .minute], from: date)
        return CircadianEngine.target(config, minuteOfDay: (time.hour ?? 0) * 60 + (time.minute ?? 0))
    }

    func setPreset(_ preset: CircadianPreset, enable: Bool = true) {
        configure(enabled: enable, preset: preset)
    }

    func configure(enabled: Bool, preset: CircadianPreset? = nil, wakeMinute: Int? = nil, sleepMinute: Int? = nil,
                   brightnessCap: Int? = nil, deviceIDs: [String]? = nil) {
        var next = config
        if let preset { next.preset = preset }
        if let wakeMinute { next.wakeMinute = min(1439, max(0, wakeMinute)) }
        if let sleepMinute { next.sleepMinute = min(1439, max(0, sleepMinute)) }
        if let brightnessCap { next.brightnessCap = min(100, max(1, brightnessCap)) }
        let ids = deviceIDs ?? targetDeviceIDs
        guard self.enabled != enabled || config != next || targetDeviceIDs != ids else { return }
        configuring = true
        self.enabled = enabled
        config = next
        targetDeviceIDs = ids
        configuring = false
        settingsChanged()
    }

    func applyNow(at date: Date = .now) {
        lastTarget = currentTarget(at: date)
        onApply?(lastTarget, targetDeviceIDs)
    }

    private func settingsChanged() {
        guard !configuring else { return }
        shutdown()
        if enabled {
            task = Task { [weak self] in
                while !Task.isCancelled {
                    let seconds = Date.now.timeIntervalSince1970.truncatingRemainder(dividingBy: 60)
                    do { try await Task.sleep(for: .seconds(60 - seconds)) } catch { return }
                    guard let self, self.enabled, !Task.isCancelled else { return }
                    if self.currentTarget() != self.lastTarget { self.applyNow() }
                }
            }
            applyNow()
        } else {
            lastTarget = currentTarget()
        }
        onChange?()
    }

    func shutdown() {
        task?.cancel()
        task = nil
    }
}

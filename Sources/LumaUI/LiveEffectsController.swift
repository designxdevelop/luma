import Foundation
import Observation
import LumaCore

struct ActiveLiveEffect: Equatable {
    let targetID: String
    let targetTitle: String
    var deviceIDs: [String]
    var config: LiveEffectConfig
}

@Observable final class LiveEffectsController {
    private(set) var active: ActiveLiveEffect?
    var config = LiveEffectConfig() {
        didSet { if active?.config != config { active?.config = config } }
    }
    var fps: Double = 20
    @ObservationIgnored var onStart: ((_ deviceIDs: [String]) -> Void)?
    @ObservationIgnored var onApply: ((_ deviceIDs: [String], _ output: LiveEffectOutput) -> Void)?
    @ObservationIgnored var onStop: ((_ deviceIDs: [String]) -> Void)?
    @ObservationIgnored private var task: Task<Void, Never>?
    var running: Bool { active != nil }

    func start(targetID: String, title: String, deviceIDs: [String], config: LiveEffectConfig? = nil) {
        var seen = Set<String>()
        let ids = deviceIDs.filter { seen.insert($0).inserted }
        guard !ids.isEmpty else { stop(); return }

        task?.cancel()
        let removed = active?.deviceIDs.filter { !seen.contains($0) } ?? []
        active = nil
        if !removed.isEmpty { onStop?(removed) }
        if let config { self.config = config }
        onStart?(ids)
        active = ActiveLiveEffect(targetID: targetID, targetTitle: title, deviceIDs: ids, config: self.config)
        let started = ProcessInfo.processInfo.systemUptime
        task = Task { [weak self] in
            while !Task.isCancelled, let fps = self?.fps {
                let rate = fps.isFinite ? min(120, max(1, fps)) : 20
                do { try await Task.sleep(for: .seconds(1 / rate)) } catch { return }
                guard let self, let active, !Task.isCancelled else { return }
                self.onApply?(active.deviceIDs, self.frameNow(elapsed: ProcessInfo.processInfo.systemUptime - started))
            }
        }
        onApply?(ids, frameNow())
    }

    func updateConfig(_ newConfig: LiveEffectConfig) { config = newConfig }

    func stop() {
        task?.cancel()
        task = nil
        let previous = active
        active = nil
        if let previous { onStop?(previous.deviceIDs) }
    }

    func yield(_ deviceID: String) {
        guard let previous = active, previous.deviceIDs.contains(deviceID) else { return }
        if previous.deviceIDs.count == 1 {
            stop()
        } else {
            active?.deviceIDs.removeAll { $0 == deviceID }
            onStop?([deviceID])
        }
    }

    func frameNow(elapsed: Double = 0, count: Int = 20) -> LiveEffectOutput {
        LiveEffectEngine.frame(config, elapsed: elapsed, count: count)
    }

    func shutdown() { stop() }
}

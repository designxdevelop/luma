import Foundation
import Observation
import LumaCore

struct ActiveTransition: Identifiable, Equatable {
    var id: String { targetID }
    let targetID: String
    let title: String
    let deviceIDs: [String]
    var plan: TransitionPlan
    let startedAt: Date
    var elapsedSeconds: Double
    var progress: Double { min(1, max(0, elapsedSeconds / max(1, plan.durationSeconds))) }
    var completed: Bool
}

@Observable final class TransitionController {
    private(set) var active: [String: ActiveTransition] = [:]
    @ObservationIgnored var onStart: ((_ deviceIDs: [String]) -> Void)?
    @ObservationIgnored var onApply: ((_ deviceIDs: [String], _ commands: [CapabilityCommand]) -> Void)?
    @ObservationIgnored var onComplete: ((_ targetID: String) -> Void)?
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    func start(targetID: String, title: String, deviceIDs: [String], plan: TransitionPlan) {
        cancel(targetID: targetID)
        var seen = Set<String>()
        let ids = deviceIDs.filter { seen.insert($0).inserted }
        guard !ids.isEmpty else { return }
        for id in ids { self.yield(id) }
        var plan = plan
        plan.durationSeconds = plan.durationSeconds.isFinite ? max(0, plan.durationSeconds) : 1800
        onStart?(ids)
        active[targetID] = ActiveTransition(targetID: targetID, title: title, deviceIDs: ids, plan: plan,
                                            startedAt: .now, elapsedSeconds: 0, completed: false)
        let started = ProcessInfo.processInfo.systemUptime
        if plan.durationSeconds > 0 {
            tasks[targetID] = Task { [weak self] in
                var previous = started
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self, !Task.isCancelled else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    self.step(targetID: targetID, deltaSeconds: now - previous)
                    previous = now
                }
            }
        }
        dispatch(targetID: targetID, elapsed: 0, previous: nil)
    }

    @discardableResult func step(targetID: String, deltaSeconds: Double) -> [CapabilityCommand] {
        guard let transition = active[targetID], deltaSeconds > 0 else { return [] }
        let elapsed = min(transition.plan.durationSeconds, transition.elapsedSeconds + deltaSeconds)
        return dispatch(targetID: targetID, elapsed: elapsed, previous: transition.elapsedSeconds)
    }

    @discardableResult private func dispatch(targetID: String, elapsed: Double, previous: Double?) -> [CapabilityCommand] {
        guard var transition = active[targetID] else { return [] }
        let commands = TransitionEngine.commands(for: transition.plan, elapsed: elapsed, previousElapsed: previous)
        transition.elapsedSeconds = elapsed
        transition.completed = elapsed >= transition.plan.durationSeconds
        if transition.completed {
            cancel(targetID: targetID)
        } else {
            active[targetID] = transition
        }
        if !commands.isEmpty { onApply?(transition.deviceIDs, commands) }
        if transition.completed { onComplete?(targetID) }
        return commands
    }

    func cancel(targetID: String) {
        tasks.removeValue(forKey: targetID)?.cancel()
        active.removeValue(forKey: targetID)
    }

    func yield(_ deviceID: String) {
        for (key, transition) in active where transition.deviceIDs.contains(deviceID) {
            let remaining = transition.deviceIDs.filter { $0 != deviceID }
            if remaining.isEmpty {
                cancel(targetID: key)
            } else {
                active[key] = ActiveTransition(targetID: key, title: transition.title, deviceIDs: remaining,
                                               plan: transition.plan, startedAt: transition.startedAt,
                                               elapsedSeconds: transition.elapsedSeconds, completed: transition.completed)
            }
        }
    }

    func shutdown() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        active.removeAll()
    }
}

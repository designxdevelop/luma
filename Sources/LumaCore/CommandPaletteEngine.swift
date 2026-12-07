import Foundation

public enum QuickActionKind: Equatable, Codable, Sendable {
    case devicePower(id: String, on: Bool)
    case roomPower(room: String, on: Bool)
    case allPower(on: Bool)
    case scene(id: UUID)
    case liveEffect(LiveEffectPreset)
    case transition(TransitionKind)
    case circadian(CircadianPreset)
}

public struct QuickAction: Equatable, Codable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let keywords: [String]
    public let kind: QuickActionKind

    public init(id: String, title: String, keywords: [String] = [], kind: QuickActionKind) {
        self.id = id
        self.title = title
        self.keywords = keywords
        self.kind = kind
    }
}

public enum CommandPaletteEngine: Sendable {
    public static func actions(devices: [LightDevice], scenes: [LightScene]) -> [QuickAction] {
        let lights = devices.filter { DeviceReadings.isLight(type: $0.deviceType) && $0.supports("powerSwitch") }
        var actions: [QuickAction] = []
        func addPower(id: String, title: String, keywords: [String], kind: (Bool) -> QuickActionKind) {
            for on in [true, false] {
                let state = on ? "on" : "off"
                actions.append(.init(id: id + ":" + state, title: "Turn " + state + " " + title,
                                     keywords: keywords, kind: kind(on)))
            }
        }
        if !lights.isEmpty { addPower(id: "all", title: "all lights", keywords: ["power"], kind: QuickActionKind.allPower) }
        for room in Set(lights.map(\.room)).sorted() where !room.isEmpty {
            addPower(id: "room:" + room, title: room, keywords: ["room", "power"]) { .roomPower(room: room, on: $0) }
        }
        for light in lights.sorted(by: { $0.id < $1.id }) {
            addPower(id: "device:" + light.id, title: light.customName ?? light.name, keywords: [light.room, light.name, "light"]) {
                .devicePower(id: light.id, on: $0)
            }
        }
        for scene in scenes.sorted(by: { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }) {
            actions.append(.init(id: "scene:" + scene.id.uuidString, title: scene.name, keywords: ["run", "scene"], kind: .scene(id: scene.id)))
        }
        for effect in LiveEffectPreset.allCases {
            actions.append(.init(id: "effect:" + effect.rawValue, title: effect.rawValue.capitalized, keywords: ["live", "effect"], kind: .liveEffect(effect)))
        }
        for kind in TransitionKind.allCases {
            actions.append(.init(id: "transition:" + kind.rawValue, title: kind == .sleepFade ? "Sleep fade" : "Sunrise wake",
                                 keywords: ["transition", "timer"], kind: .transition(kind)))
        }
        for preset in CircadianPreset.allCases {
            actions.append(.init(id: "circadian:" + preset.rawValue, title: preset.rawValue.capitalized + " daylight",
                                 keywords: ["circadian", "adaptive"], kind: .circadian(preset)))
        }
        return actions
    }

    /// All query terms must match. Exact titles, words, and prefixes outrank keyword-only matches.
    public static func search(_ query: String, in actions: [QuickAction], limit: Int = 20) -> [QuickAction] {
        guard limit > 0 else { return [] }
        func words(_ text: String) -> [String] {
            text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
                .split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let terms = words(query)
        guard !terms.isEmpty else { return Array(actions.prefix(limit)) }
        let matches = actions.enumerated().compactMap { index, action -> (QuickAction, Int, Int)? in
            let title = words(action.title), keywords = action.keywords.flatMap(words)
            var score = terms == title ? 100 : 0
            for term in terms {
                if title.contains(term) { score += 8 }
                else if title.contains(where: { $0.hasPrefix(term) }) { score += 4 }
                else if keywords.contains(where: { $0.hasPrefix(term) }) { score += 1 }
                else { return nil }
            }
            return (action, score, index)
        }
        return matches.sorted { lhs, rhs in
            lhs.1 == rhs.1 ? lhs.2 < rhs.2 : lhs.1 > rhs.1
        }.prefix(limit).map(\.0)
    }
}

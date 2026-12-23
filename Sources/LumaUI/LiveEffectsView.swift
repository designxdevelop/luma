import SwiftUI
import LumaCore

struct LiveEffectsView: View {
    let store: HomeStore
    @State private var targetID = "all"
    @State private var previewStart = Date.now
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var effects: LiveEffectsController { store.liveEffects }
    private var lights: [LightDevice] { store.lights.filter { $0.supports("colorRgb") || $0.supportsMultiZoneLAN } }
    private var rooms: [String] { Set(lights.map(\.room).filter { !$0.isEmpty }).sorted() }
    private var selected: [LightDevice] {
        lights.filter { targetID == "all" || targetID == "room:" + $0.room || targetID == "device:" + $0.id }
    }
    private var playable: [LightDevice] {
        selected.filter { $0.online != false && ($0.isDemo || $0.ip != nil) }
    }
    private var title: String {
        if targetID == "all" { return "All Lights" }
        return targetID.hasPrefix("room:") ? String(targetID.dropFirst(5)) : selected.first?.name ?? "Light"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeader(title: "Live Effects", subtitle: effects.active.map { "Playing on " + $0.targetTitle }) {
                    if effects.running {
                        Button("Stop") { effects.stop() }
                    }
                    Button(effects.running ? "Restart Effect" : "Start Effect") {
                        effects.start(targetID: targetID, title: title, deviceIDs: playable.map(\.id))
                    }.prominentButton().disabled(playable.isEmpty)
                }
                Card {
                    VStack(alignment: .leading, spacing: 16) {
                        Picker("Target", selection: $targetID) {
                            Text("All Lights").tag("all")
                            Section("Rooms") {
                                ForEach(rooms, id: \.self) { room in Text(room).tag("room:" + room) }
                            }
                            Section("Lights") {
                                ForEach(lights) { light in Text(light.name).tag("device:" + light.id) }
                            }
                        }.pickerStyle(.menu)
                        SectionHeader("Live preview", detail: effects.config.preset.rawValue.capitalized)
                        TimelineView(.animation(minimumInterval: 1 / 20, paused: reduceMotion)) { tick in
                            let elapsed = reduceMotion ? 0 : tick.date.timeIntervalSince(previewStart)
                            let frame = effects.frameNow(elapsed: elapsed)
                            LookStrip(colors: frame.colors.map { Color(rgb: $0) }, height: 16)
                        }.padding(.vertical, 4)
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader("Presets")
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 10)], spacing: 10) {
                        ForEach(LiveEffectPreset.allCases, id: \.self) { preset in presetButton(preset) }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 16) {
                        SectionHeader("Motion")
                        Picker("Spatial mode", selection: setting(\.spatialMode)) {
                            ForEach(SpatialMode.allCases, id: \.self) { mode in Text(mode.rawValue.capitalized).tag(mode) }
                        }.pickerStyle(.segmented)
                        VStack(alignment: .leading, spacing: 2) {
                            LabeledContent("Speed", value: String(format: "%.2g×", effects.config.speed))
                            Slider(value: setting(\.speed), in: 0.25...3, step: 0.05).accessibilityLabel("Speed")
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            LabeledContent("Brightness cap", value: "\(Int(effects.config.brightnessCap))%")
                            Slider(value: setting(\.brightnessCap), in: 1...100).accessibilityLabel("Brightness cap")
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader("Frame delivery")
                        if selected.isEmpty {
                            Text("No color lights in this target.").foregroundStyle(Color.inkSecondary)
                        }
                        ForEach(selected) { light in
                            HStack {
                                LightOrb(device: light, size: 28)
                                Text(light.name)
                                Spacer()
                                delivery(for: light)
                            }
                        }
                        if playable.contains(where: { !$0.isDemo && $0.supportsMultiZoneLAN }) {
                            Text("Multi-zone lights receive per-LED Razer frames over LAN at \(effects.fps.formatted()) fps.")
                                .font(.caption).foregroundStyle(Color.inkSecondary)
                        }
                    }
                }
            }
            .pagePadding().frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            if let active = effects.active { targetID = active.targetID }
        }
    }

    @ViewBuilder private func delivery(for light: LightDevice) -> some View {
        if light.online == false { StatusPill(text: "Offline") }
        else if light.isDemo { StatusPill(text: "Sample · whole light") }
        else if light.ip == nil { StatusPill(text: "LAN required") }
        else if light.supportsMultiZoneLAN { StatusPill(text: "Razer · per-LED", tint: .success) }
        else { StatusPill(text: "Whole light") }
    }

    private func setting<Value>(_ key: WritableKeyPath<LiveEffectConfig, Value>) -> Binding<Value> {
        Binding(get: { effects.config[keyPath: key] }, set: { value in
            var config = effects.config
            config[keyPath: key] = value
            effects.updateConfig(config)
        })
    }

    private func presetButton(_ preset: LiveEffectPreset) -> some View {
        let chosen = preset == effects.config.preset
        let swatches = LiveEffectEngine.frame(.init(preset: preset), elapsed: 1, count: 5).colors
        return Button {
            var next = effects.config
            next.preset = preset
            effects.updateConfig(next)
        } label: {
            Card(padding: 12) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 3) {
                        ForEach(swatches.indices, id: \.self) { i in
                            Circle().fill(Color(rgb: swatches[i])).frame(width: 12, height: 12)
                        }
                    }
                    HStack {
                        Text(preset.rawValue.capitalized).font(.subheadline.weight(.medium))
                        Spacer(minLength: 2)
                        if chosen { Image(systemName: "checkmark").foregroundStyle(Color.lumaAccent) }
                    }
                }
            }
        }
        .buttonStyle(.plain).accessibilityLabel(preset.rawValue.capitalized)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

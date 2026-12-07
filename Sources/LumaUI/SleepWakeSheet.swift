import SwiftUI
import LumaCore

struct SleepWakeSheet: View {
    var store: HomeStore = .shared
    let targetID: String
    let targetTitle: String
    let deviceIDs: [String]
    @State private var kind = TransitionKind.sleepFade
    @State private var minutes = 30
    @Environment(\.dismiss) private var dismiss

    private var plan: TransitionPlan {
        var plan = TransitionPlan(kind: kind, durationSeconds: Double(minutes * 60))
        if kind == .sleepFade {
            let devices = store.lights.filter { deviceIDs.contains($0.id) }
            let brightness = devices.compactMap(\.brightness)
            let kelvin = devices.compactMap(\.colorTemperature).filter { $0 > 0 }
            if !brightness.isEmpty { plan.brightness = max(1, brightness.reduce(0, +) / brightness.count) }
            if !kelvin.isEmpty { plan.kelvin = max(2000, kelvin.reduce(0, +) / kelvin.count) }
        }
        return plan
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeader(title: "Sleep & Wake", subtitle: targetTitle)
                if let active = store.transitions.active[targetID] {
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeader(active.plan.kind == .sleepFade ? "Sleep fade in progress" : "Sunrise wake in progress")
                            ProgressView(value: active.progress)
                            Button("Cancel Transition") { store.transitions.cancel(targetID: targetID) }
                        }
                    }
                }
                Picker("Transition", selection: $kind) {
                    Text("Sleep Fade").tag(TransitionKind.sleepFade)
                    Text("Sunrise Wake").tag(TransitionKind.sunriseWake)
                }.pickerStyle(.segmented)
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader("Duration")
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 6)], spacing: 6) {
                            ForEach([5, 15, 30, 45, 60], id: \.self) { duration in
                                Button {
                                    minutes = duration
                                } label: {
                                    Text("\(duration) min").font(.subheadline).monospacedDigit()
                                        .frame(maxWidth: .infinity).padding(.vertical, 8)
                                        .background(duration == minutes ? Color.lumaAccent.opacity(0.14) : Color.well,
                                                    in: Capsule())
                                        .foregroundStyle(duration == minutes ? Color.lumaAccent : Color.primary)
                                }.buttonStyle(.plain).accessibilityAddTraits(minutes == duration ? .isSelected : [])
                            }
                        }
                    }
                }
                preview
                HStack {
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(store.transitions.active[targetID] == nil ? "Start" : "Restart") {
                        store.transitions.start(targetID: targetID, title: targetTitle, deviceIDs: deviceIDs, plan: plan)
                        dismiss()
                    }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(deviceIDs.isEmpty)
                }
            }.padding(compactSpacing(24, 16))
        }
        .background(Color.canvas)
        #if os(macOS)
        .frame(minWidth: 380, idealWidth: 440, minHeight: 410, idealHeight: 480)
        #endif
    }

    private var preview: some View {
        let plan = plan
        let colors = (0...16).map { i -> Color in
            let commands = TransitionEngine.commands(for: plan, elapsed: Double(i) / 16 * plan.durationSeconds)
            let kelvin = commands.first { $0.instance == "colorTemperatureK" }?.value.number ?? 2000
            let brightness = commands.first { $0.instance == "brightness" }?.value.number ?? 0
            return kelvinColor(Int(kelvin)).opacity(brightness / 100)
        }
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader("Preview")
                LookStrip(colors: colors, height: 12)
                HStack {
                    Text(kind == .sleepFade ? "\(plan.brightness)%" : "1%")
                    Spacer()
                    Text(kind == .sleepFade ? "Off in \(minutes) min" : "\(plan.brightness)% in \(minutes) min")
                }.font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }
}

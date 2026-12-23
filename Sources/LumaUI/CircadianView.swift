import SwiftUI
import LumaCore

struct CircadianView: View {
    let store: HomeStore
    @State private var draftCap: Int?
    @State private var adjustingCap = false
    private var controller: CircadianController { store.circadian }
    private var lights: [LightDevice] {
        store.lights.filter { $0.supports("colorTemperatureK") }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeader(title: "Circadian", subtitle: "Adjust white temperature and brightness through the day.")
                Card {
                    VStack(alignment: .leading, spacing: 16) {
                        Toggle("Follow daylight", isOn: Binding(get: { controller.enabled }, set: { controller.configure(enabled: $0) })).tint(Color.lumaSwitch)
                        Picker("Preset", selection: Binding(get: { controller.config.preset }, set: {
                            controller.setPreset($0, enable: controller.enabled)
                        })) {
                            ForEach(CircadianPreset.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                        }.pickerStyle(.segmented)
                        DatePicker("Wake", selection: timeBinding(wake: true), displayedComponents: .hourAndMinute)
                        DatePicker("Sleep", selection: timeBinding(wake: false), displayedComponents: .hourAndMinute)
                        VStack(alignment: .leading, spacing: 2) {
                            LabeledContent("Brightness cap", value: "\(draftCap ?? controller.config.brightnessCap)%")
                            Slider(value: Binding(get: { Double(draftCap ?? controller.config.brightnessCap) }, set: {
                                let cap = Int($0.rounded())
                                if adjustingCap { draftCap = cap }
                                else { controller.configure(enabled: controller.enabled, brightnessCap: cap) }
                            }), in: 1...100, onEditingChanged: { editing in
                                adjustingCap = editing
                                if !editing, let cap = draftCap {
                                    controller.configure(enabled: controller.enabled, brightnessCap: cap)
                                    draftCap = nil
                                }
                            }).accessibilityLabel("Brightness cap")
                        }
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 14) {
                        SectionHeader("Daylight curve")
                        TimelineView(.periodic(from: .now, by: 60)) { tick in
                            DaylightCurve(config: controller.config, now: tick.date, target: controller.currentTarget(at: tick.date))
                        }
                        Button("Apply Current Daylight Now") { controller.applyNow() }
                            .prominentButton()
                            .disabled(!lights.contains { controller.targetDeviceIDs.isEmpty || controller.targetDeviceIDs.contains($0.id) })
                    }
                }
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader("Target lights")
                        if lights.isEmpty {
                            Text("No lights with adjustable white temperature.").foregroundStyle(Color.inkSecondary)
                        } else {
                            Toggle("All compatible lights", isOn: Binding(get: { controller.targetDeviceIDs.isEmpty }, set: { all in
                                controller.configure(enabled: controller.enabled, deviceIDs: all ? [] : lights.map(\.id))
                            })).tint(Color.lumaSwitch)
                            if !controller.targetDeviceIDs.isEmpty {
                                Divider()
                                ForEach(lights) { light in
                                    Toggle(isOn: Binding(get: { controller.targetDeviceIDs.contains(light.id) }, set: { included in
                                        var ids = controller.targetDeviceIDs.filter { $0 != light.id }
                                        if included { ids.append(light.id) }
                                        if !ids.isEmpty { controller.configure(enabled: controller.enabled, deviceIDs: ids) }
                                    })) {
                                        HStack { LightOrb(device: light, size: 28); Text(light.name) }
                                    }
                                    .tint(Color.lumaSwitch).disabled(controller.targetDeviceIDs == [light.id])
                                }
                            }
                        }
                    }
                }
            }
            .pagePadding().frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func timeBinding(wake: Bool) -> Binding<Date> {
        // Use a fixed reference day so daylight-saving gaps on today's date don't round the stored time.
        let clock = Calendar(identifier: .gregorian)
        let reference = DateComponents(year: 2001, month: 1, day: 15)
        return Binding(get: {
            let minute = wake ? controller.config.wakeMinute : controller.config.sleepMinute
            var parts = reference
            parts.hour = minute / 60
            parts.minute = minute % 60
            return clock.date(from: parts) ?? .now
        }, set: { date in
            let minute = clock.component(.hour, from: date) * 60 + clock.component(.minute, from: date)
            controller.configure(enabled: controller.enabled, wakeMinute: wake ? minute : nil, sleepMinute: wake ? nil : minute)
        })
    }
}

private struct DaylightCurve: View {
    let config: CircadianConfig
    let now: Date
    let target: CircadianTarget

    var body: some View {
        let time = Calendar.current.dateComponents([.hour, .minute], from: now)
        let fraction = Double((time.hour ?? 0) * 60 + (time.minute ?? 0)) / 1440
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("\(target.kelvin) K").foregroundStyle(Color.lumaAccent)
                Text("\(target.brightness)%").foregroundStyle(.primary)
                Spacer()
                Text("Now · \(now.formatted(date: .omitted, time: .shortened))").foregroundStyle(Color.inkSecondary)
            }.font(.subheadline.weight(.medium)).monospacedDigit()
            Canvas { context, size in
                var kelvin = Path()
                var brightness = Path()
                for minute in stride(from: 0, through: 1440, by: 5) {
                    let sample = CircadianEngine.target(config, minuteOfDay: minute)
                    let x = size.width * Double(minute) / 1440
                    let k = CGPoint(x: x, y: 3 + (size.height - 6) * (1 - Double(sample.kelvin - 2000) / 4500))
                    let b = CGPoint(x: x, y: 3 + (size.height - 6) * (1 - Double(sample.brightness) / 100))
                    if minute == 0 {
                        kelvin.move(to: k)
                        brightness.move(to: b)
                    } else {
                        kelvin.addLine(to: k)
                        brightness.addLine(to: b)
                    }
                }
                context.stroke(kelvin, with: .color(.lumaAccent), lineWidth: 2.5)
                context.stroke(brightness, with: .color(.primary), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                var marker = Path()
                marker.move(to: CGPoint(x: size.width * fraction, y: 0))
                marker.addLine(to: CGPoint(x: size.width * fraction, y: size.height))
                context.stroke(marker, with: .color(.secondary), lineWidth: 1)
            }.frame(height: 110).background(Color.well, in: RoundedRectangle(cornerRadius: 6))
            HStack { Text("00:00"); Spacer(); Text("12:00"); Spacer(); Text("24:00") }
                .font(.caption2).monospacedDigit().foregroundStyle(Color.inkSecondary)
            Text("Solid · 2,000–6,500 K     Dashed · 0–100%")
                .font(.caption).foregroundStyle(Color.inkSecondary)
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("24-hour daylight curve")
        .accessibilityValue("Now, \(target.kelvin) kelvin and \(target.brightness) percent brightness.")
    }
}

import SwiftUI
import LumaCore

struct DeviceSheet: View {
    let store: HomeStore
    let deviceID: String
    @Environment(\.dismiss) private var dismiss
    @State private var path: [Route] = []
    @State private var mode = Mode.color
    @State private var instance = ""
    @State private var json = "1"
    @State private var effectMessage: (text: String, isError: Bool)?
    @State private var loadingScenes = false
    @State private var sending = false
    @State private var refreshing = false
    @State private var showAdvanced = false
    @State private var savingLook = false
    @State private var lookName = ""
    @State private var lookMessage: (text: String, isError: Bool)?
    @State private var showingSleepWake = false
    @ScaledMetric(relativeTo: .footnote) private var iconWidth: CGFloat = 22

    private enum Mode: String { case color = "Color", white = "White" }
    enum Route: Hashable { case effects, name, details }

    var device: LightDevice? { store.devices.first { $0.id == deviceID } }
    /// Features beyond the four basic controls, which live on the Light tab.
    /// Scene lists have their own browser above, so they aren't repeated here.
    private func features(_ device: LightDevice) -> [Capability] {
        device.capabilities.filter { !basicInstances.contains($0.instance) && GoveeSceneOption.Kind(rawValue: $0.instance) == nil }
    }
    private var cap: Capability? { device.flatMap { features($0).first { $0.instance == instance } } }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if let device {
                    ScrollView { main(device).padding(.horizontal, compactSpacing(24, pageMargin)).padding(.top, compactSpacing(4, 16)).padding(.bottom, 24) }
                        .navigationDestination(for: Route.self) { route in
                            ScrollView {
                                VStack(alignment: .leading, spacing: 16) {
                                    switch route {
                                    case .effects: effectsTab(device)
                                    case .name: NameRoomForm(store: store, deviceID: deviceID) { path.removeLast() }
                                    case .details: detailsTab(device)
                                    }
                                }.padding(compactSpacing(24, 16))
                            }
                            .background(Color.canvas)
                            .navigationTitle(route == .effects ? "Effects" : route == .name ? "Name & room" : "About this light")
                            .inlineNavigationTitle()
                        }
                } else {
                    EmptyState(icon: "lightbulb.slash", title: "This light is no longer available", message: "It may have been removed from your account or the network.")
                        .frame(maxHeight: .infinity)
                }
            }
            .background(Color.canvas)
            #if os(macOS)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) } }
            #endif
        }
        .sheetFrame(width: 560, height: 720)
        #if os(iOS)
        // Paper 02: a grabber, no Done button; swipe down to dismiss.
        .presentationDragIndicator(.visible)
        #endif
        .onAppear {
            guard let device else { return }
            mode = (device.colorTemperature ?? 0) > 0 || !device.supports("colorRgb") ? .white : .color
            instance = features(device).first?.instance ?? ""; resetValue()
        }
        .onChange(of: instance) { _, _ in resetValue() }
        .onChange(of: device.map { features($0).map(\.instance) }) { _, list in
            if let list, !list.contains(instance) { instance = list.first ?? "" }
        }
        .alert("Save this look as a scene", isPresented: $savingLook) {
            TextField("Scene name", text: $lookName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { saveLook() }
        } message: { Text("Saves this light's current power, brightness, and color.") }
        .sheet(isPresented: $showingSleepWake) {
            if let device {
                SleepWakeSheet(store: store, targetID: "device:\(device.id)", targetTitle: device.name, deviceIDs: [device.id])
            }
        }
    }

    // MARK: Main page

    private func main(_ device: LightDevice) -> some View {
        VStack(spacing: 0) {
            header(device)
            VStack(spacing: 12) {
                DeviceReadingsCard(readings: store.readings[device.id]?.list ?? [], readAt: store.readings[device.id]?.at)
                BrightnessBar(store: store, device: device)
                look(device)
                if DreamView.capability(of: device) != nil { DreamViewCard(store: store, device: device) }
                options(device).padding(.top, 6)
                VStack(spacing: 6) {
                    Button { lookName = device.name; savingLook = true } label: {
                        Label("Save this look as a scene", systemImage: "plus").scaledFont(16, .semibold).lineLimit(2).padding(.vertical, 6).frame(minHeight: compactSpacing(36, 51))
                    }
                    .buttonStyle(SlabButtonStyle(tint: .lumaAccent, wide: true))
                    if let lookMessage { InlineMessage(text: lookMessage.text, isError: lookMessage.isError) }
                }
            }
        }
    }

    private func header(_ device: LightDevice) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Button { path.append(.name) } label: {
                    HStack(spacing: 8) {
                        Text(device.name).tracking(compactSpacing(-1, -1.3)).scaledFont(compactSpacing(24, 28), .bold).lineLimit(2).minimumScaleFactor(0.7).multilineTextAlignment(.leading)
                        Image(systemName: "pencil").scaledFont(13)
                    }
                    .foregroundStyle(Color.ink).padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.plain).padding(.vertical, -6) // a full-size target around one line of text
                .help("Rename").accessibilityLabel("\(device.name). Rename")
                HStack(spacing: 6) {
                    Text(device.room).foregroundStyle(Color.inkSecondary)
                    if device.connection == .offline { Label("Offline", systemImage: "wifi.slash").foregroundStyle(Color.danger) }
                    if let status = store.controlStatus(for: deviceID) { StatusPill(text: status, tint: .lumaAccent, busy: true) }
                }
                .scaledFont(14, .medium).lineLimit(1).help(device.connection.help)
            }
            Spacer(minLength: 0)
            Toggle("Power for \(device.name)", isOn: Binding(get: { store.devices.first { $0.id == deviceID }?.power ?? false },
                                                            set: { value in store.perform(.power(value), ids: [deviceID]) }))
                .labelsHidden().lumaSwitch().fixedSize().padding(.trailing, compactSpacing(0, 2)) // iOS draws it 2 pt past its frame
                .disabled(!device.supports("powerSwitch"))
                .help("Turn \(device.name) on or off")
        }
        .padding(.vertical, 8).frame(minHeight: compactSpacing(72, 90))
    }

    /// Color, White, or a choice between them, depending on the light.
    @ViewBuilder private func look(_ device: LightDevice) -> some View {
        let color = device.supports("colorRgb"), white = device.supports("colorTemperatureK")
        if color && white { modePicker.padding(.top, 6) }
        if color && (mode == .color || !white) { ColorCard(store: store, device: device) }
        if white && (mode == .white || !color) { WhiteCard(store: store, device: device) }
    }

    private var modePicker: some View {
        HStack(spacing: 0) {
            ForEach([Mode.color, .white], id: \.self) { option in
                let selected = option == mode
                Button { mode = option } label: {
                    Text(option.rawValue).scaledFont(15, .semibold).foregroundStyle(Color.ink)
                        .frame(maxWidth: .infinity, minHeight: compactSpacing(32, 44))
                        .background { if selected { Capsule().fill(Color.segment).shadow(color: .black.opacity(0.08), radius: 2, y: 1).padding(3) } }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background(Color(rgb: 0x888888).opacity(0.14), in: Capsule())
        .accessibilityElement(children: .contain).accessibilityLabel("Light mode")
    }

    private func options(_ device: LightDevice) -> some View {
        let progress = store.transitions.active["device:\(device.id)"].map { "\(Int(($0.progress * 100).rounded()))%" }
        return Card(padding: 0) {
            VStack(spacing: 0) {
                row("Effects", icon: "wand.and.stars", hint: "Govee scenes, music, segments") { path.append(.effects) }
                Divider().padding(.horizontal, 16)
                row("Sleep fade & sunrise wake", icon: "moon.zzz", value: progress, hint: "Gradual dim-out or dawn warmup") { showingSleepWake = true }
                Divider().padding(.horizontal, 16)
                row("Name & room", icon: "tag", hint: "Rename it, move it to a room") { path.append(.name) }
                Divider().padding(.horizontal, 16)
                row("About this light", icon: "info.circle", value: device.connection.label, hint: "Model, connection, device ID, refresh") { path.append(.details) }
            }
        }
    }

    private func row(_ title: String, icon: String, value: String? = nil, hint: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon).scaledFont(14).frame(minWidth: iconWidth).accessibilityHidden(true)
                RowText(title: title, value: value)
                Image(systemName: "chevron.right").scaledFont(10, .semibold).accessibilityHidden(true)
            }
            .foregroundStyle(Color.ink).padding(.horizontal, 16).padding(.vertical, 8).frame(minHeight: compactSpacing(44, 56)).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(hint).accessibilityHint(hint)
    }

    private func saveLook() {
        let name = lookName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { lookMessage = ("Give the scene a name.", true); return }
        do { try store.captureScene(name: name, ids: [deviceID]); lookMessage = ("Saved “\(name)” to Scenes", false) }
        catch { lookMessage = (error.localizedDescription, true) }
    }

    // MARK: Effects

    @ViewBuilder private func effectsTab(_ device: LightDevice) -> some View {
        if GoveeSceneLibrary.advertisesScenes(device) {
            // Built-in, DIY, and snapshot scenes: searchable, one tap applies.
            Card { GoveeSceneList(store: store, lights: [device], target: device.name) }
                // Built-in scenes download once on first visit when the model has them but none are loaded.
                .task(id: device.id) {
                    let empty = device.capabilities.first { $0.instance == "lightScene" }?.parameters?["options"]?.array?.isEmpty ?? true
                    guard store.cloudConnected, !device.isDemo, device.supports("lightScene"), empty, !loadingScenes else { return }
                    loadingScenes = true; await store.loadDeviceScenes(device, diy: false); loadingScenes = false
                }
        }
        SegmentPainterCard(store: store, device: device)
        let list = features(device)
        if list.isEmpty {
            Card {
                EmptyState(icon: "wand.and.stars", title: GoveeSceneLibrary.advertisesScenes(device) ? "No other effects" : "No effects available yet",
                           message: "Effects, music modes, and segments come from your Govee account — connect it in Settings. Some models only support basic control on your local network.")
            }
        } else {
            Card {
                VStack(alignment: .leading, spacing: 14) {
                    SectionHeader("Feature")
                    Picker("Feature", selection: $instance) { ForEach(list) { Text(capabilityTitle($0.instance)).tag($0.instance) } }
                        .pickerStyle(.menu).labelsHidden().fixedSize()
                    if let cap {
                        if let parameters = cap.parameters {
                            CapabilityValueForm(parameters: parameters, value: jsonValue(defaultingTo: parameters)).id(cap.id)
                        } else {
                            Text("This feature has no options to choose. Use Apply to send it, or open Advanced to adjust the value.").font(.system(size: 11)).foregroundStyle(Color.inkSecondary)
                        }
                        HStack(spacing: 8) {
                            Button { sendAdvanced(cap, to: device) } label: {
                                HStack(spacing: 6) { if sending { ProgressView().controlSize(.small) }; Text("Apply") }
                            }.prominentButton()
                            Button("Save as Scene") { saveAdvanced(cap, device: device) }
                            Spacer()
                        }
                        if let effectMessage { InlineMessage(text: effectMessage.text, isError: effectMessage.isError) }
                        DisclosureGroup("Advanced", isExpanded: $showAdvanced) {
                            VStack(alignment: .leading, spacing: 12) {
                                Text("Value (JSON)").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.inkSecondary)
                                TextEditor(text: $json).font(.system(size: 12, design: .monospaced)).scrollContentBackground(.hidden)
                                    .padding(6).frame(height: 110).background(Color.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .accessibilityLabel("Value in JSON")
                                Text("What this light reports").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.inkSecondary)
                                Text(cap.parameters?.pretty ?? "This feature doesn't describe its options.")
                                    .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                                    .background(Color.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }.padding(.top, 8)
                        }.font(.system(size: 13))
                    }
                }
            }
        }
        Text("Only features this model reports are shown. Some Govee app features aren't available through Govee's API.")
            .font(.system(size: 11)).foregroundStyle(Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Details

    @ViewBuilder private func detailsTab(_ device: LightDevice) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader("About this light")
                LabeledContent("Model") { Text(device.sku).textSelection(.enabled) }
                LabeledContent("Connection") {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(device.connection.label)
                        Text(device.connection.help).font(.system(size: 11)).foregroundStyle(Color.inkSecondary).multilineTextAlignment(.trailing)
                    }
                }
                if let ip = device.ip { LabeledContent("Network address") { Text(ip).font(.system(size: 12, design: .monospaced)).textSelection(.enabled) } }
                else if let lastIP = device.lastKnownIP { LabeledContent("Last known IP") { Text(lastIP).font(.system(size: 12, design: .monospaced)).foregroundStyle(Color.inkSecondary) } }
                if let rtt = device.lanRTTMs { LabeledContent("LAN ping") { Text(String(format: "%.1f ms", rtt)).monospacedDigit() } }
                if let seen = device.lastSeen { LabeledContent("Last seen") { Text(seen.formatted(.relative(presentation: .named))) } }
                Toggle("Per-LED Razer streaming", isOn: Binding(
                    get: { device.razerCapable ?? device.supportsMultiZoneLAN },
                    set: { store.setRazerCapable($0, id: device.id) }
                ))
                .lumaSwitch().controlSize(.small)
                LabeledContent("Device ID") {
                    HStack(spacing: 6) {
                        Text(device.id).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        Button { copyToPasteboard(device.id) } label: { Image(systemName: "doc.on.doc").frame(width: 32, height: 32) }
                            .buttonStyle(.borderless).help("Copy device ID").accessibilityLabel("Copy device ID")
                    }
                }
            }.font(.system(size: 13)).foregroundStyle(Color.ink, Color.inkSecondary)
        }
        HStack {
            Button {
                Task { refreshing = true; await store.refresh(device); refreshing = false }
            } label: {
                HStack(spacing: 6) { if refreshing { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }; Text("Refresh State") }
            }.help("Ask the light for its current state")
            Spacer()
            if !device.isDemo { Button("Copy Compatibility Report") { copyToPasteboard(CompatibilityReport.text(for: [device], app: "Luma \(Links.version)")) }
                .help("Copy this model's features for an issue report. No device ID, name, or network address is included.") }
        }
    }

    // MARK: Effect values

    /// Stays in sync with the raw JSON editor: the form reads and writes the same text.
    private func jsonValue(defaultingTo parameters: JSONValue) -> Binding<JSONValue> {
        Binding(get: { (try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))) ?? defaultCapabilityValue(parameters) },
                set: { json = $0.pretty })
    }

    private func resetValue() {
        let fallback: String
        switch instance {
        case "powerSwitch": fallback = "1"
        case "brightness": fallback = String(device?.brightness ?? 50)
        case "colorRgb": fallback = String(device?.rgb ?? 0xFFAA66)
        case "colorTemperatureK": fallback = String(device?.colorTemperature ?? 3000)
        default: fallback = "{}"
        }
        if let parameters = cap?.parameters { json = defaultCapabilityValue(parameters).pretty }
        else { json = fallback }
        effectMessage = nil
    }

    private func command(_ cap: Capability) throws -> CapabilityCommand {
        do { return .init(type: cap.type, instance: cap.instance, value: try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))) }
        catch { throw LumaError.message("That value isn't valid. Check the options above or the JSON under Advanced.") }
    }

    private func sendAdvanced(_ cap: Capability, to device: LightDevice) {
        let cmd: CapabilityCommand
        do { cmd = try command(cap) } catch { effectMessage = (error.localizedDescription, true); return }
        sending = true
        Task {
            do { try await store.send(cmd, to: deviceID); effectMessage = ("Sent to \(device.name)", false) }
            catch { effectMessage = (error.localizedDescription, true) }
            sending = false
        }
    }

    private func saveAdvanced(_ cap: Capability, device: LightDevice) {
        do {
            try store.saveScene(.init(name: "\(device.name) · \(capabilityTitle(cap.instance))", steps: [.init(deviceID: deviceID, command: try command(cap))]))
            effectMessage = ("Saved to Scenes", false)
        } catch { effectMessage = (error.localizedDescription, true) }
    }
}

// MARK: - Color

/// DreamView has its own card on the Light tab, so it is not repeated as a generic feature.
private let basicInstances = ["powerSwitch", "brightness", "colorRgb", "colorTemperatureK", DreamView.instance]

// MARK: - DreamView

/// Starts or stops the DreamView group set up in Govee Home through Govee's
/// documented cloud toggle. Members and video settings stay in Govee Home:
/// the cloud API cannot read or change them.
private struct DreamViewCard: View {
    let store: HomeStore
    let device: LightDevice
    @State private var sending: Bool?
    @State private var message: (text: String, isError: Bool)?

    private var available: Bool { device.isDemo || store.cloudConnected }
    private var stateText: String {
device.dreamView.map { $0 ? "On" : "Off" } ?? "Not reported"
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "DreamView TV sync", detail: nil) {
                    Text(stateText).font(.system(size: 12)).foregroundStyle(Color.inkSecondary)
                        .accessibilityLabel("DreamView sync state: \(stateText)")
                }
                Text("Starts or stops the DreamView group you set up in Govee Home, so its lights follow this backlight's camera.")
                    .font(.system(size: 12)).foregroundStyle(Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    syncButton(on: true).prominentButton()
                    syncButton(on: false)
                    Spacer()
                }.disabled(!available || sending != nil)
                Button("Save Movie Scene") { saveMovieScene() }
                    .disabled(!available)
                    .help("Save a scene that turns this light on, then starts DreamView sync")
                if let message { InlineMessage(text: message.text, isError: message.isError) }
                if !available {
                    Text("Connect your Govee account in Settings. DreamView is only available through Govee's cloud.")
                        .font(.system(size: 11)).foregroundStyle(Color.inkSecondary)
                }
                DreamViewPartners(store: store, device: device)
                VStack(alignment: .leading, spacing: 4) {
                    Label("Set up in Govee Home", systemImage: "info.circle").font(.system(size: 11, weight: .medium))
                    Text("Movie or Game, All or Part, and saturation are set in Govee Home. Govee accepting a command doesn't confirm the lights are syncing.")
                    if device.supports("movieMode") {
                        Text("Movie mode under Effects is this light's own video effect, not DreamView, and choosing it may stop a running group.")
                    }
                }
                .font(.system(size: 11)).foregroundStyle(Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
                .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private func syncButton(on: Bool) -> some View {
        Button { send(on: on) } label: {
            HStack(spacing: 6) { if sending == on { ProgressView().controlSize(.small) }; Text(on ? "Start Sync" : "Stop Sync") }
        }.help(on ? "Start the DreamView group set up in Govee Home" : "Stop DreamView sync")
    }

    private func send(on: Bool) {
        sending = on
        Task {
            do {
                try await store.send(try DreamView.command(on: on, for: device), to: device.id)
                let verb = on ? "Start Sync" : "Stop Sync"
                message = (device.isDemo ? "Sample light updated: \(verb)" : "Govee accepted \(verb)", false)
            } catch { message = (error.localizedDescription, true) }
            sending = nil
        }
    }

    private func saveMovieScene() {
        do { try store.saveScene(try DreamView.movieScene(for: device)); message = ("Saved to Scenes", false) }
        catch { message = (error.localizedDescription, true) }
    }
}

/// Partner lights, kept in two clearly separate parts: what Govee Home reports
/// for the group (name and light count; members aren't shared) and a local Luma
/// draft that is never sent. Apply stays disabled with the reason.
private struct DreamViewPartners: View {
    let store: HomeStore
    let device: LightDevice
    @State private var draft = DreamViewDraft()
    @State private var checking = false
    @State private var checkError: String?

    private var candidates: [LightDevice] { store.devices.filter { $0.id != device.id && $0.isDemo == device.isDemo } }
    private var limit: Int? { DreamViewDraft.memberLimit(sku: device.sku) }
    private var group: GoveeHomeImport.HomeGroup? { store.dreamViewGroup(for: device.id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Label("On your lights", systemImage: "checkmark.seal").font(.system(size: 12, weight: .medium))
                if let group {
                    Text(group.name).font(.system(size: 12, weight: .semibold))
                    Text(groupText(group)).font(.system(size: 11)).foregroundStyle(Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(store.accountGroups.isEmpty
                         ? (store.accountSignedIn ? "Check Govee Home to show the DreamView group set up for this light." : "Sign in to Govee Home in Settings to show the DreamView group set up for this light.")
                         : "No imported DreamView group lists this light as its main light.")
                        .font(.system(size: 11)).foregroundStyle(Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
                }
                if store.accountSignedIn && !device.isDemo {
                    Button { check() } label: {
                        HStack(spacing: 6) { if checking { ProgressView().controlSize(.small) }; Text(store.accountGroups.isEmpty ? "Check Govee Home" : "Check Again") }
                    }.controlSize(.small).disabled(checking)
                }
                if let checkError { InlineMessage(text: checkError) }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("Luma draft", systemImage: "pencil.and.list.clipboard").font(.system(size: 12, weight: .medium))
                    Text("Not sent to lights").font(.system(size: 10, weight: .semibold)).padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color.warning.opacity(0.12), in: Capsule()).foregroundStyle(Color.warning)
                    Spacer()
                    Text("\(draft.members.count)/\(limit.map(String.init) ?? "?") members").font(.system(size: 11)).foregroundStyle(Color.inkSecondary)
                        .help(limit == nil ? "This model's member limit isn't known" : "Member limit for \(device.sku)")
                }
                if candidates.isEmpty { Text("No other lights in Luma yet.").font(.system(size: 11)).foregroundStyle(Color.inkSecondary) }
                ForEach(candidates) { light in memberRow(light) }
                Button("Apply to Lights") {}.disabled(true).help(DreamViewDraft.applyBlocker)
                Text(DreamViewDraft.applyBlocker).font(.system(size: 11)).foregroundStyle(Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(10).frame(maxWidth: .infinity, alignment: .leading)
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.warning.opacity(0.35), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        }
        .onAppear { draft = store.dreamViewDraft(for: device.id) }
    }

    private func groupText(_ group: GoveeHomeImport.HomeGroup) -> String {
        let count = group.reportedLightCount.map { "Govee Home reports \($0) light\($0 == 1 ? "" : "s") in this group" } ?? "Light count not reported"
        return count + (group.enabled ? "" : " · turned off in Govee Home") + ". Luma can't read which lights are in it, or their screen areas, yet."
    }
    private func check() {
        checking = true; checkError = nil
        Task {
            do { try await store.refreshAccountGroups() } catch { checkError = error.localizedDescription }
            checking = false
        }
    }

    @ViewBuilder private func memberRow(_ light: LightDevice) -> some View {
        let index = draft.members.firstIndex { $0.deviceID == light.id }
        let entry = store.accountEntries[light.id]
        VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(get: { index != nil }, set: { toggle(light, on: $0) })) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(light.name).font(.system(size: 12, weight: .medium))
                    Text(entry == nil ? "\(light.sku) · Bluetooth identity unknown" : (entry?.bleName ?? entry?.bleAddress) != nil ? "\(light.sku) · Bluetooth identity from Govee Home" : "\(light.sku) · no Bluetooth identity in Govee Home")
                        .font(.system(size: 10)).foregroundStyle(Color.inkSecondary)
                }
            }
            .tint(Color.lumaSwitch).disabled(index == nil && limit.map { draft.members.count >= $0 } == true)
            if let index {
                HStack(spacing: 3) {
                    ForEach(Array(DreamViewDraft.areas), id: \.self) { area in
                        let on = draft.members[index].areas.contains(area)
                        Button("\(area)") { setArea(area, on: !on, at: index) }
                            .buttonStyle(.plain).font(.system(size: 10, weight: .medium, design: .rounded))
                            .frame(width: 22, height: 20)
                            .background(on ? Color.lumaAccentFill : Color.well, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                            .foregroundStyle(on ? Color.white : Color.primary)
                            .accessibilityLabel("Screen area \(area) for \(light.name)").accessibilityValue(on ? "On" : "Off")
                    }
                }.padding(.leading, 20)
                .help("Screen areas 1–10 use ha-govee-led-ble's numbering; their positions on screen aren't verified")
            }
        }
    }

    private func toggle(_ light: LightDevice, on: Bool) {
        if on { draft.members.append(.init(deviceID: light.id, areas: [1])) } else { draft.members.removeAll { $0.deviceID == light.id } }
        store.saveDreamViewDraft(draft, for: device.id)
    }
    private func setArea(_ area: Int, on: Bool, at index: Int) {
        var areas = Set(draft.members[index].areas)
        if on { areas.insert(area) } else if areas.count > 1 { areas.remove(area) }
        draft.members[index].areas = areas.sorted()
        store.saveDreamViewDraft(draft, for: device.id)
    }
}

/// A row's title with its value at the end, or below it when large text leaves no room.
private struct RowText: View {
    let title: String
    var value: String?
    var body: some View {
        let title = Text(title).scaledFont(16, .medium).foregroundStyle(Color.ink)
        let value = value.map { Text($0).monospacedDigit().scaledFont(14, .medium).foregroundStyle(Color.inkSecondary) }
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { title; Spacer(minLength: 0); value }.lineLimit(1)
            VStack(alignment: .leading, spacing: 1) { title; value }.multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A round color sample. The one in use has a ring and a check.
private struct LookSample: View {
    let colors: [Color]
    let selected: Bool
    var body: some View {
        Circle().fill(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing))
            .overlay(Circle().strokeBorder(Color.blockEdge, lineWidth: 0.7))
            .overlay { if selected { Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(glyphColor(on: colors)) } }
            .frame(width: 32, height: 32)
            .padding(4)
            .overlay { if selected { Circle().strokeBorder(Color.ink, lineWidth: 2) } }
    }
}

private struct ColorCard: View {
    let store: HomeStore
    let device: LightDevice
    @State private var custom = Color.orange
    @State private var send: Task<Void, Never>?
    @State private var picking = false
    private static let presets: [(name: String, rgb: Int)] = [
        ("Red", 0xFF3B30), ("Orange", 0xFF9500), ("Yellow", 0xFFD60A), ("Green", 0x34C759),
        ("Teal", 0x00C7BE), ("Blue", 0x0A84FF), ("Purple", 0xAF52DE), ("Pink", 0xFF2D95),
    ]
    var body: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    ForEach(Self.presets, id: \.rgb) { preset in
                        let selected = colorActive && device.rgb == preset.rgb
                        Button { store.perform(.rgb(preset.rgb), ids: [device.id]) } label: {
                            LookSample(colors: [Color(rgb: preset.rgb)], selected: selected)
                                .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(PressStyle()).help(preset.name)
                        .accessibilityLabel(preset.name).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 3).padding(.top, 14)
                #if os(macOS)
                customRow { ColorPicker("Custom color", selection: customColor, supportsOpacity: false).labelsHidden().help("Choose any color") }
                #else
                Button { custom = Color(rgb: device.rgb ?? 0xFFAA66); picking = true } label: {
                    customRow { Image(systemName: "chevron.right").scaledFont(10, .semibold).foregroundStyle(Color.ink) }
                }
                .buttonStyle(.plain).accessibilityHint("Choose any color")
                .sheet(isPresented: $picking) { ColorPickerSheet(color: customColor).ignoresSafeArea().presentationDetents([.medium, .large]) }
                #endif
            }
        }
        .onAppear { custom = Color(rgb: device.rgb ?? 0xFFAA66) }
        .sensoryFeedback(.selection, trigger: device.rgb)
    }

    private var customColor: Binding<Color> { Binding(get: { custom }, set: { custom = $0; choose($0) }) }

    /// "Now showing" only once the light reports it; while a change is
    /// unconfirmed the row shows the pending status instead.
    private func customRow<Accessory: View>(@ViewBuilder accessory: () -> Accessory) -> some View {
        let showing = colorActive && !Self.presets.contains { $0.rgb == device.rgb }
        let any = [0xFF3B30, 0xFFD60A, 0x34C759, 0x0A84FF, 0xAF52DE].map { Color(rgb: $0) }
        let status = !colorActive ? "Not active" : !showing ? nil : store.controlStatus(for: device.id) ?? (device.isLit ? "Now showing" : nil)
        return HStack(spacing: 7) {
            LookSample(colors: showing ? device.lookColors : any, selected: showing).accessibilityHidden(true)
            RowText(title: "Custom", value: status)
            accessory().padding(.leading, 6)
        }
        .padding(.leading, 10).padding(.trailing, 16).padding(.vertical, 8).frame(minHeight: 62).contentShape(Rectangle())
    }

    /// White mode reports a temperature; a zero or missing one means color mode.
    /// Only the person's picks reach here (not onAppear). Picker drags fire continuously; send the color it settles on.
    private func choose(_ color: Color) {
        send?.cancel()
        guard let rgb = rgbValue(of: color), rgb != device.rgb else { return }
        store.streamManualRGB(rgb, to: device.id)
        send = Task { try? await Task.sleep(for: .milliseconds(250)); if !Task.isCancelled { store.perform(.rgb(rgb), ids: [device.id]) } }
    }
    private var colorActive: Bool { device.rgb != nil && (device.colorTemperature ?? 0) <= 0 }
}

#if os(iOS)
/// The system color picker, opened from the whole Custom row instead of a small well.
private struct ColorPickerSheet: UIViewControllerRepresentable {
    @Binding var color: Color
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIColorPickerViewController {
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false
        picker.selectedColor = UIColor(color)
        picker.delegate = context.coordinator
        return picker
    }
    func updateUIViewController(_ picker: UIColorPickerViewController, context: Context) { context.coordinator.sheet = self }
    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        var sheet: ColorPickerSheet
        init(_ sheet: ColorPickerSheet) { self.sheet = sheet }
        func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) { sheet.color = Color(uiColor: color) }
        func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) { sheet.dismiss() }
    }
}
#endif

// MARK: - White

/// The temperature control follows `BrightnessBar`'s draft pattern: a local draft
/// while dragging, immediate commits for non-drag edits, and a release commit
/// only if the freshest requested value differs. A missing or zero temperature
/// means the light is in color mode: the draft keeps its last usable value and
/// nothing is sent until the person changes white.
private struct WhiteCard: View {
    let store: HomeStore
    let device: LightDevice
    @State private var kelvin = 4000.0
    @State private var editing = false
    private static let presets: [(name: String, kelvin: Int)] = [("Warm", 2700), ("Neutral", 4000), ("Daylight", 6500)]

    private var range: ClosedRange<Double> {
        let r = device.capabilities.first { $0.instance == "colorTemperatureK" }?.parameters?["range"]
        let lo = r?["min"]?.number ?? 2000, hi = r?["max"]?.number ?? 9000
        return lo < hi ? lo...hi : 2000...9000
    }
    private func clamped(_ value: Double) -> Double { min(range.upperBound, max(range.lowerBound, value)) }
    /// The reported (or requested) temperature, only when white mode is active.
    private var activeKelvin: Int? { device.colorTemperature.flatMap { $0 > 0 ? $0 : nil } }
    private var valueText: String {
        if editing { return "\(Int(kelvin)) K" }
        if let activeKelvin { return "\(activeKelvin) K" }
        return device.rgb != nil ? "Color mode" : "Not active"
    }

    var body: some View {
        Card(padding: 0) {
            VStack(spacing: 0) {
                HStack(alignment: .top, spacing: 0) { ForEach(Self.presets, id: \.kelvin) { presetButton($0.name, $0.kelvin) } }
                    .padding(.horizontal, 3).padding(.top, 14)
                HStack {
                    Text("Temperature").scaledFont(16, .medium).foregroundStyle(Color.ink)
                    Spacer(minLength: 8)
                    Text(valueText).scaledFont(14, .medium).foregroundStyle(Color.inkSecondary).monospacedDigit()
                }
                .padding(.horizontal, 14).padding(.top, 18).accessibilityHidden(true)
                #if os(macOS)
                slider.padding(.horizontal, 14).padding(.vertical, 10)
                #else
                temperatureBlocks
                #endif
                if activeKelvin == nil {
                    Text("The light is showing a color. Pick a preset or drag the temperature to switch to white.")
                        .scaledFont(13).foregroundStyle(Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 14).padding(.bottom, 14)
                }
            }
        }
        .onAppear { if let activeKelvin { kelvin = clamped(Double(activeKelvin)) } }
        .onChange(of: device.colorTemperature) { _, value in
            if !editing, let value, value > 0 { kelvin = clamped(Double(value)) }
        }
    }

    private func presetButton(_ name: String, _ preset: Int) -> some View {
        let value = Int(clamped(Double(preset)))
        let selected = activeKelvin == value
        return Button { kelvin = Double(value); store.perform(.kelvin(value), ids: [device.id]) } label: {
            VStack(spacing: 1) {
                LookSample(colors: [kelvinColor(value)], selected: selected).padding(.bottom, 2)
                Text(name).scaledFont(15, .semibold).foregroundStyle(Color.ink)
                Text(verbatim: "\(value) K").scaledFont(13, .medium).foregroundStyle(Color.inkSecondary).monospacedDigit()
            }
            .lineLimit(1).minimumScaleFactor(0.7)
            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(PressStyle()).help("\(name) white, \(value) K")
        .accessibilityLabel("\(name), \(value) kelvin").accessibilityAddTraits(selected ? .isSelected : [])
    }

    #if os(macOS)
    private var slider: some View {
        VStack(spacing: 4) {
            // No `step:` — it draws tick marks. Round to 50 K in the setter.
            Slider(value: Binding(get: { kelvin }, set: { proposed in
                kelvin = rounded(proposed)
                if editing { store.streamManualKelvin(Int(kelvin), to: device.id) } else { requestKelvin(kelvin) }
            }), in: range) { isEditing in
                editing = isEditing
                if !isEditing { requestKelvin(kelvin) }
            }
            .opacity(activeKelvin == nil && !editing ? 0.55 : 1)
            .accessibilityLabel("White temperature for \(device.name)")
            .accessibilityValue(spokenValue)
            LookStrip(colors: samples, height: 6)
        }
    }
    #else
    /// The light's whole range, warm to cool. The tall block is the current
    /// temperature; there is none while the light shows a color.
    private var temperatureBlocks: some View {
        let colors = samples, ink = Color.ink, edge = Color.blockEdge
        let shown = editing ? kelvin : activeKelvin.map { Double($0) }
        let marked = shown.map { min(colors.count - 1, Int((clamped($0) - range.lowerBound) / (range.upperBound - range.lowerBound) * Double(colors.count))) }
        return BlockDrag(inset: 14, enabled: true) { position in
            editing = true
            kelvin = rounded(range.lowerBound + position * (range.upperBound - range.lowerBound))
            store.streamManualKelvin(Int(kelvin), to: device.id)
        } onEnd: {
            editing = false
            requestKelvin(kelvin)
        } blocks: {
            Canvas { @Sendable context, size in
                for (index, frame) in blockFrames(colors.count, in: size, gap: 3).enumerated() {
                    var block = frame.insetBy(dx: 0, dy: 7)
                    if index == marked {
                        context.fill(Path(roundedRect: frame.insetBy(dx: -2, dy: 0), cornerRadius: 3), with: .color(ink))
                        block = frame.insetBy(dx: 0, dy: 2)
                    }
                    context.fill(Path(roundedRect: block, cornerRadius: 2), with: .color(colors[index]))
                    context.stroke(Path(roundedRect: block.insetBy(dx: 0.35, dy: 0.35), cornerRadius: 2), with: .color(edge), lineWidth: 0.7)
                }
            }
            .frame(height: 44).padding(.top, 8).padding(.bottom, 14)
        }
        .frame(height: 66)
        .accessibilityElement()
        .accessibilityLabel("White temperature for \(device.name)")
        .accessibilityValue(spokenValue)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: kelvin = clamped(kelvin + 250)
            case .decrement: kelvin = clamped(kelvin - 250)
            @unknown default: return
            }
            requestKelvin(kelvin)
        }
    }
    #endif

    private var spokenValue: String { activeKelvin.map { "\($0) kelvin" } ?? "Not active, light is in color mode" }
    private var samples: [Color] {
        (0..<40).map { kelvinColor(Int(range.lowerBound + (Double($0) + 0.5) / 40 * (range.upperBound - range.lowerBound))) }
    }
    private func rounded(_ value: Double) -> Double { clamped((value / 50).rounded() * 50) }

    private func requestKelvin(_ value: Double) {
        guard store.devices.first(where: { $0.id == device.id })?.colorTemperature != Int(value) else { return }
        store.perform(.kelvin(Int(value)), ids: [device.id])
    }
}

private func capabilityTitle(_ instance: String) -> String {
    let titles = ["powerSwitch": "Power", "brightness": "Brightness", "colorRgb": "Color", "colorTemperatureK": "White temperature", "segmentedBrightness": "Segment brightness", "segmentedColorRgb": "Segment color", "lightScene": "Scenes", "musicMode": "Music mode", "movieMode": "Movie mode", "diyScene": "DIY scenes", "snapshot": "Snapshots", "dreamViewToggle": "DreamView", "gradientToggle": "Gradient"]
    if let title = titles[instance] { return title }
    let text = instance.replacingOccurrences(of: "Toggle", with: "").replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
    return text.prefix(1).uppercased() + text.dropFirst()
}

// MARK: - Name & room

/// Standalone sheet for long-press Rename…/Move to room and the "Name it" chip.
struct NameRoomSheet: View {
    let store: HomeStore
    let deviceID: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            ScrollView { NameRoomForm(store: store, deviceID: deviceID) { dismiss() }.padding(compactSpacing(24, 16)) }
                .background(Color.canvas)
                .navigationTitle("Name & room").inlineNavigationTitle()
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .sheetFrame(width: 480, height: 560)
    }
}

/// Local-only name (max 64 characters) and room. Saves on Save; Cancel leaves both alone.
struct NameRoomForm: View {
    let store: HomeStore
    let deviceID: String
    let done: () -> Void
    @State private var name = ""
    @State private var room = ""
    @State private var addingRoom = false
    @State private var newRoom = ""
    @FocusState private var nameFocused: Bool
    static let limit = 64
    private var own: LightDevice? { store.home.devices.first { $0.id == deviceID } }
    private var saveDisabled: Bool { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && own?.customName == nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 8) {
                Text("NAME").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.inkSecondary)
                HStack(spacing: 8) {
                    TextField("Name", text: $name).font(.system(size: 17, weight: .semibold)).textFieldStyle(.plain).focused($nameFocused)
                        .onSubmit(save).accessibilityLabel("Light name")
                    Text("\(name.count)/\(Self.limit)").font(.system(size: 12)).monospacedDigit().foregroundStyle(Color.inkSecondary)
                        .accessibilityLabel("\(name.count) of \(Self.limit) characters")
                    if !name.isEmpty {
                        Button { name = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary).frame(width: 32, height: 32) }
                            .buttonStyle(.plain).accessibilityLabel("Clear name")
                    }
                }
                .padding(.horizontal, 14).frame(minHeight: 50)
                .background(Color.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(nameFocused ? Color.lumaAccent : Color.hairline, lineWidth: nameFocused ? 1.5 : 1))
                .onChange(of: name) { _, value in if value.count > Self.limit { name = String(value.prefix(Self.limit)) } }
                if let own {
                    Label { Text("Only Luma uses this name. Govee Home still calls it **\(own.name)**.") } icon: { Image(systemName: "info.circle") }
                        .font(.system(size: 13)).foregroundStyle(Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
                    if own.customName != nil {
                        Button { store.rename("", id: deviceID); name = own.name } label: {
                            Label("Use original name", systemImage: "arrow.counterclockwise").font(.system(size: 14, weight: .semibold)).frame(minHeight: 44)
                        }
                        .buttonStyle(.plain).foregroundStyle(Color.lumaAccent)
                        .help("Go back to \(own.name)")
                    }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("ROOM").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.inkSecondary)
                FlowRow(spacing: 8) {
                    ForEach(Array(Set(store.rooms + [room]).filter { !$0.isEmpty }).sorted(), id: \.self) { option in
                        let selected = option == room
                        Button { room = option } label: {
                            Label { Text(option) } icon: { Image(systemName: selected ? "checkmark" : roomSymbol(option)) }
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(selected ? Color.white : Color.primary)
                                .padding(.horizontal, 14).frame(minHeight: 44)
                                .background(selected ? Color.lumaAccentFill : Color.surface, in: Capsule())
                                .overlay(Capsule().strokeBorder(selected ? Color.clear : Color.hairline))
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                    Button { addingRoom = true } label: {
                        Label("New room", systemImage: "plus").font(.system(size: 15, weight: .semibold))
                            .padding(.horizontal, 14).frame(minHeight: 44)
                            .overlay(Capsule().strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                    }
                    .buttonStyle(.plain)
                }
                Text("Rooms group your lights on Home and let you switch a whole room at once.")
                    .font(.system(size: 13)).foregroundStyle(Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
            }
            #if os(macOS)
            Button(action: save) { Text("Save").fontWeight(.semibold).frame(maxWidth: .infinity, minHeight: 36) }
                .prominentButton().keyboardShortcut(.defaultAction)
                .disabled(saveDisabled)
            #endif
        }
        #if os(iOS)
        // Paper 04: Save sits in the navigation bar on iPhone and iPad.
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).fontWeight(.semibold).prominentButton().disabled(saveDisabled) } }
        #endif
        .onAppear {
            guard let own else { return }
            name = own.customName ?? own.name; room = own.room
        }
        .alert("New room", isPresented: $addingRoom) {
            TextField("Room name", text: $newRoom)
            Button("Cancel", role: .cancel) { newRoom = "" }
            Button("Add") {
                let value = newRoom.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { room = String(value.prefix(Self.limit)) }
                newRoom = ""
            }
        } message: { Text("Rooms are just names. Type one to group lights.") }
    }

    private func save() {
        store.rename(name, id: deviceID)
        if !room.isEmpty, room != own?.room { store.assignRoom(room, id: deviceID) }
        done()
    }
}

/// Wraps children onto new lines, left-aligned.
struct FlowRow: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0, height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for index in row.items {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }
    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [(items: [Int], width: CGFloat, height: CGFloat)] {
        var rows: [(items: [Int], width: CGFloat, height: CGFloat)] = []
        for (index, subview) in subviews.enumerated() {
            let size = subview.sizeThatFits(.unspecified)
            if let last = rows.last, last.width + spacing + size.width <= width {
                rows[rows.count - 1].items.append(index)
                rows[rows.count - 1].width += spacing + size.width
                rows[rows.count - 1].height = max(last.height, size.height)
            } else {
                rows.append(([index], size.width, size.height))
            }
        }
        return rows
    }
}

extension View {
    /// Inline titles for pushed sheet pages on iOS; the Mac has no title display modes.
    @ViewBuilder func inlineNavigationTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }
}

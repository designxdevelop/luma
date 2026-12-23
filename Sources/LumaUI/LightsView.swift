import SwiftUI
import LumaCore

enum HomeMode: String { case rooms, plan }

struct LightsView: View {
    let store: HomeStore
    let room: String?
    @Binding var connecting: Bool
    var openCommandPalette: () -> Void = {}
    @State private var selected: LightDevice?
    @State private var naming: LightDevice?
    @State private var sleepWakeTarget: SleepWakeTarget?
    @State private var search = ""
    /// A phone hides the search field until its header button opens it.
    @State private var searching = false

    private struct SleepWakeTarget: Identifiable {
        let id: String
        let title: String
        let deviceIDs: [String]
    }
    @AppStorage("homeMode") private var mode = HomeMode.rooms
    @FocusState private var searchFocused: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize
    private var compact: Bool { sizeClass == .compact }
    private var showsPlan: Bool { room == nil && mode == .plan && !store.devices.isEmpty }

    var shown: [LightDevice] {
        store.devices.filter { (room == nil || $0.room == room) && (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) || $0.sku.localizedCaseInsensitiveContains(search) || $0.room.localizedCaseInsensitiveContains(search)) }
    }
    /// Lights grouped by room; a room page is one group.
    private var groups: [(room: String, lights: [LightDevice])] {
        let lights = shown
        guard room == nil else { return [(room ?? "", lights)] }
        return Dictionary(grouping: lights, by: \.room).sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }.map { ($0.key, $0.value) }
    }

    var body: some View {
        Group {
            if showsPlan {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    modeTabs
                    FloorPlanView(store: store) { selected = $0 }.padding(.top, 12)
                }
                .pagePadding()
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        header
                        if store.devices.isEmpty { onboarding } else { roomsContent }
                    }.pagePadding()
                }
            }
        }
        .background {
            Group {
                Button("Find", action: find).keyboardShortcut("f")
                Button("Quick Command") { openCommandPalette() }.keyboardShortcut("k", modifiers: .command)
            }
            .opacity(0).accessibilityHidden(true)
        }
        .sheet(item: $selected) { device in DeviceSheet(store: store, deviceID: device.id) }
        .sheet(item: $naming) { device in NameRoomSheet(store: store, deviceID: device.id) }
        .sheet(item: $sleepWakeTarget) { target in
            SleepWakeSheet(store: store, targetID: target.id, targetTitle: target.title, deviceIDs: target.deviceIDs)
        }
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        if compact {
            VStack(spacing: 9) {
                HStack(spacing: 8) {
                    PageHeader(title: room ?? "Home", subtitle: subtitle)
                    Spacer(minLength: 0)
                    if !store.devices.isEmpty { searchButton }
                }
                .frame(minHeight: 62)
                if !store.devices.isEmpty { if searching { searchField } else { quickActions } }
            }
            .padding(.bottom, 12)
        } else {
            PageHeader(title: room ?? "Home", subtitle: subtitle) {
                if !store.devices.isEmpty {
                    if !showsPlan { searchField }
                    commandsButton.buttonStyle(.slab)
                    allPowerButton.buttonStyle(SlabButtonStyle(tint: .lumaAccent))
                }
                Button { store.discover() } label: {
                    Label(store.scanning ? "Looking…" : "Find Lights", systemImage: "dot.radiowaves.left.and.right")
                }
                .buttonStyle(.slab)
                .disabled(store.scanning)
                .help(store.demo ? "Find a sample lamp without scanning your network." : "Look for LAN-enabled Govee lights on this Wi-Fi network")
            }
            .padding(.bottom, 20)
        }
    }

    private var quickActions: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 5)) : AnyLayout(HStackLayout(spacing: 5))
        return layout {
            commandsButton.buttonStyle(SlabButtonStyle(wide: true))
            allPowerButton.buttonStyle(SlabButtonStyle(tint: .lumaAccent, wide: true))
        }
    }

    private var commandsButton: some View {
        Button { openCommandPalette() } label: { Label("Commands", systemImage: "command") }
            .help("Quick Command Launcher (⌘K)")
    }

    private var allPowerButton: some View {
        let lights = shown.filter { $0.supports("powerSwitch") }
        let anyOn = lights.contains { $0.power == true }
        return Button { store.perform(.power(!anyOn), ids: lights.map(\.id)) } label: {
            Label(anyOn ? "All off" : "All on", systemImage: "power")
        }
        .disabled(lights.isEmpty)
        .help(anyOn ? "Turn off every light shown (⌥⌘↓)" : "Turn on every light shown (⌥⌘↑)")
    }

    private var subtitle: String {
        let lights = room == nil ? store.devices : store.devices.filter { $0.room == room }
        if lights.isEmpty { return store.scanning ? "Looking for lights on your Wi-Fi…" : "Bring your Govee lights together in one place." }
        let on = lights.filter { $0.power == true }.count
        let offline = lights.filter { $0.online == false }.count
        var parts = ["\(on) of \(lights.count) \(lights.count == 1 ? "light" : "lights") on"]
        if room == nil && store.rooms.count > 1 { parts.append("\(store.rooms.count) rooms") }
        if offline > 0 { parts.append("\(offline) offline") }
        if store.scanning { parts.append("Looking for more…") }
        return parts.joined(separator: " · ")
    }

    // MARK: Search

    /// ⌘F and the phone's search button. The plan has nothing to filter, so searching leaves it.
    private func find() {
        if compact { mode = .rooms; searching = true }
        searchFocused = true
    }
    private func closeSearch() { search = ""; searching = false; searchFocused = false }

    private var searchButton: some View {
        Button { if searching { closeSearch() } else { find() } } label: {
            Image(systemName: searching ? "xmark" : "magnifyingglass").scaledFont(17, .medium).foregroundStyle(Color.ink)
                .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(searching ? "Close search" : "Search lights")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(Color.inkSecondary).accessibilityHidden(true)
            TextField(compact ? "Name, model, or room" : "Search", text: $search).textFieldStyle(.plain).foregroundStyle(Color.ink)
                .autocorrectionDisabled().focused($searchFocused).onExitCommandIfAvailable(perform: closeSearch)
                .accessibilityLabel("Search lights")
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Color.inkSecondary)
                        .frame(minWidth: compact ? 44 : 24, minHeight: compact ? 44 : 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).accessibilityLabel("Clear search")
            }
        }
        .scaledFont(compact ? 16 : 13)
        .padding(.leading, compact ? 14 : 10).padding(.trailing, search.isEmpty ? 14 : compact ? 2 : 6)
        .frame(width: compact ? nil : 200).frame(minHeight: compactSpacing(32, 44))
        .background(Color.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(searchFocused ? Color.lumaAccent : .clear, lineWidth: 1.5))
        .onAppear { if compact { searchFocused = true } }
        .help("Search lights (⌘F)")
    }

    // MARK: Rooms

    @ViewBuilder private var roomsContent: some View {
        underway
        if room == nil && !searching && search.isEmpty && !store.home.scenes.isEmpty { posters }
        if room == nil { modeTabs.padding(.top, 10) }
        LazyVGrid(columns: columns, alignment: .leading, spacing: compact ? 4 : 16) {
            ForEach(groups, id: \.room) { group in
                VStack(spacing: 0) {
                    if room == nil { roomHeader(group.room, lights: group.lights) }
                    VStack(spacing: 2) {
                        ForEach(group.lights) { device in
                            LightRow(store: store, device: device, open: { selected = device }, rename: { naming = device })
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
        }
        if shown.isEmpty {
            EmptyState(icon: "magnifyingglass", title: "No matching lights", message: "Nothing matches “\(search)”. Try a light's name, model, or room.") {
                Button("Clear Search") { search = "" }.buttonStyle(SlabButtonStyle(tint: .lumaAccent))
            }
        } else {
            Text("\(PlatformCopy.tapVerb) a light to switch it. Use › for color and brightness. Cloud lights confirm once Govee reports back.")
                .scaledFont(13).foregroundStyle(Color.inkSecondary).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
        }
    }

    /// One column on a phone; rooms sit side by side when there's space.
    private var columns: [GridItem] {
        compact ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: 340, maximum: 620), spacing: 24, alignment: .top)]
    }

    /// A live effect, sleep fades, and sunrise wakes in progress.
    @ViewBuilder private var underway: some View {
        let transitions = store.transitions.active.values.sorted { $0.startedAt < $1.startedAt }
        if store.liveEffects.active != nil || !transitions.isEmpty {
            VStack(spacing: 8) {
                if let active = store.liveEffects.active {
                    let colors = LiveEffectEngine.frame(active.config, elapsed: 0, count: 36).colors.map { Color(rgb: $0) }
                    StatusCard(title: "Live effect: \(active.config.preset.rawValue.capitalized)", detail: active.targetTitle, icon: "sparkles",
                               meter: BlockMeter(colors: colors, fraction: 1)) {
                        Button("Stop") { store.liveEffects.stop() }.buttonStyle(.pill)
                    }
                }
                ForEach(transitions) { transition in
                    let fading = transition.plan.kind == .sleepFade
                    StatusCard(title: "\(fading ? "Sleep fade" : "Sunrise wake"): \(transition.title)", detail: "\(Int((transition.progress * 100).rounded()))% complete",
                               icon: fading ? "moon.zzz" : "sunrise", meter: BlockMeter(colors: [.lumaAccent], fraction: transition.progress)) {
                        Button("Cancel") { store.transitions.cancel(targetID: transition.targetID) }.buttonStyle(.pill)
                    }
                }
            }
            .padding(.bottom, 12)
        }
    }

    private var posters: some View {
        let scenes = store.home.scenes
        // Two across; with more scenes, a little less so a third one peeks in.
        let (count, span) = scenes.count == 1 || typeSize.isAccessibilitySize ? (1, 1) : scenes.count == 2 ? (2, 1) : (9, 4)
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(scenes) { scene in
                    let poster = ScenePoster(store: store, scene: scene)
                    if compact { poster.containerRelativeFrame(.horizontal, count: count, span: span, spacing: 8) } else { poster.frame(width: 220) }
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .safeAreaPadding(.horizontal, pageMargin).padding(.horizontal, -pageMargin) // scrolls to the screen's edges
    }

    /// Rooms or Plan as two headings, the current one underlined.
    private var modeTabs: some View {
        HStack(spacing: 19) {
            modeTab(.rooms, title: "Rooms")
            modeTab(.plan, title: "Plan")
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Show lights by room or on the floor plan")
    }
    private func modeTab(_ tab: HomeMode, title: String) -> some View {
        let selected = mode == tab
        return Button { mode = tab; if tab == .plan { closeSearch() } } label: {
            Text(title).tracking(selected ? -0.9 : -0.5).scaledFont(selected ? 24 : 20, selected ? .bold : .medium)
                .foregroundStyle(selected ? Color.ink : Color.inkSecondary)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .overlay(alignment: .bottom) { Rectangle().fill(selected ? Color.lumaAccent : Color.clear).frame(height: 3) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func roomHeader(_ name: String, lights: [LightDevice]) -> some View {
        let lights = lights.filter { DeviceReadings.isLight(type: $0.deviceType) } // room actions never switch appliances
        let ids = lights.filter { $0.supports("powerSwitch") }.map(\.id)
        let on = lights.filter { $0.power == true }.count
        let title = Text(name).scaledFont(19, .bold).foregroundStyle(Color.ink).accessibilityAddTraits(.isHeader)
        let count = Text("\(on) of \(lights.count) on").scaledFont(13, .medium).foregroundStyle(Color.inkSecondary)
        return HStack(spacing: 4) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { title; count }.lineLimit(1)
                VStack(alignment: .leading, spacing: 0) { title; count }.padding(.vertical, 6)
            }
            Spacer(minLength: 4)
            roomMenu(name, lights: lights, ids: ids)
            Toggle("All lights in \(name)", isOn: Binding(get: { on > 0 }, set: { value in store.perform(.power(value), ids: ids) }))
                .labelsHidden().lumaSwitch().fixedSize().padding(.trailing, compactSpacing(0, 2)) // iOS draws it 2 pt past its frame
                .disabled(ids.isEmpty)
        }
        .frame(minHeight: 44)
    }

    @ViewBuilder private func roomMenu(_ name: String, lights: [LightDevice], ids: [String]) -> some View {
        let dimmable = lights.filter { $0.supports("brightness") }.map(\.id)
        let white = lights.filter { $0.supports("colorTemperatureK") }.map(\.id)
        if !dimmable.isEmpty || !white.isEmpty || !ids.isEmpty {
            Menu {
                if !dimmable.isEmpty {
                    Section("Brightness") {
                        ForEach([10, 25, 50, 75, 100], id: \.self) { level in Button("\(level)%") { store.perform(.brightness(level), ids: dimmable) } }
                    }
                }
                if !white.isEmpty {
                    // Each light's own range limits the value, as in the light's controls.
                    Section("White") {
                        Button("Warm 2700 K") { store.performWhite(2700, ids: white) }
                        Button("Neutral 4000 K") { store.performWhite(4000, ids: white) }
                        Button("Daylight 6500 K") { store.performWhite(6500, ids: white) }
                    }
                }
                if !ids.isEmpty {
                    Section("Automations") {
                        Button("Sleep Fade / Sunrise Wake…") {
                            sleepWakeTarget = SleepWakeTarget(id: "room:\(name)", title: name, deviceIDs: ids)
                        }
                        if !white.isEmpty {
                            Button("Apply Adaptive Daylight") {
                                let target = store.circadian.currentTarget()
                                store.performWhite(target.kelvin, ids: white, yieldEngines: false)
                                if !dimmable.isEmpty {
                                    store.perform(.brightness(target.brightness), ids: dimmable, yieldEngines: false)
                                }
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "slider.horizontal.3").scaledFont(16, .medium).foregroundStyle(Color.ink)
                    .frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Brightness and white for \(name)").accessibilityLabel("Adjust lights in \(name)")
        }
    }

    // MARK: First run

    private var onboarding: some View {
        let layout = compact ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
        return VStack(alignment: .leading, spacing: 16) {
            SceneArt(landscape: .dunes).frame(height: compact ? 190 : 260)
                .overlay(alignment: .bottomLeading) {
                    Text("Welcome to Luma").tracking(-1.1).scaledFont(30, .bold).foregroundStyle(.white)
                        .padding(.horizontal, 16).padding(.bottom, 14)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 8) {
                Text("Control your Govee lights from your \(PlatformCopy.device): quick power and brightness, color, scenes, schedules, and automations.")
                    .foregroundStyle(Color.ink)
                #if os(iOS)
                Text("Used Luma on another device? Connect with the same Apple Account and your names, rooms, and scenes come back from iCloud.")
                    .foregroundStyle(Color.inkSecondary)
                #endif
            }
            .scaledFont(15).fixedSize(horizontal: false, vertical: true).frame(maxWidth: 620, alignment: .leading)
            layout {
                step(icon: "cloud", title: "Connect your account", text: "A free Govee API key adds cloud actions like effects and segments, and controls your lights when you're not on the same network.") {
                    Button("Connect Account…") { connecting = true }.buttonStyle(.filled)
                    Link("Get a free API key ↗", destination: Links.goveeAPIKey).buttonStyle(SlabButtonStyle(tint: .lumaAccent, fill: .clear))
                }
                step(icon: "wifi", title: "Add local control", text: "No API key needed. Turn on LAN Control for each light in the Govee Home app, then look for lights on this Wi-Fi.") {
                    Button(store.scanning ? "Looking…" : "Find Lights") { store.discover() }.buttonStyle(.pill).disabled(store.scanning)
                }
                step(icon: "sparkles", title: "Just looking?", text: "Explore a demo home with sample lights. Nothing real is controlled.") {
                    Button("Explore Demo") { store.demo = true; store.loadDemo() }.buttonStyle(.pill)
                }
            }
        }
        .padding(.top, 4)
    }

    private func step<Action: View>(icon: String, title: String, text: String, @ViewBuilder action: () -> Action) -> some View {
        let action = action()
        return Card {
            VStack(alignment: .leading, spacing: 6) {
                Label(title, systemImage: icon).tracking(-0.4).scaledFont(17, .semibold).foregroundStyle(Color.ink)
                Text(text).scaledFont(14).foregroundStyle(Color.inkSecondary).fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) { action }
                    VStack(alignment: .leading, spacing: 4) { action }
                }
                .padding(.top, 6)
            }
        }
    }
}

// MARK: - Scene posters

/// A scene on Home: tap the picture to run it, tap again to stop.
private struct ScenePoster: View {
    let store: HomeStore
    let scene: LightScene
    @ScaledMetric(relativeTo: .largeTitle) private var height: CGFloat = 111
    var body: some View {
        let running = store.runningSceneID == scene.id
        let blocked = store.runningSceneID != nil && !running
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let picture = store.artwork(for: scene.id)
        Button {
            if running { store.stopScene() }
            else { do { try store.runScene(scene) } catch { store.log(error.localizedDescription, error: true) } }
        } label: {
            SceneArt(scene, poster: true, picture: picture).frame(height: height)
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(scene.name).scaledFont(17, .bold)
                        Text(running ? "Running · \(PlatformCopy.tapVerb.lowercased()) to stop" : "^[\(Set(scene.steps.map(\.deviceID)).count) light](inflect: true)").scaledFont(13, .medium)
                    }
                    .lineLimit(1).minimumScaleFactor(0.8).foregroundStyle(.white)
                    .padding(.horizontal, 12).padding(.bottom, 9).frame(maxWidth: .infinity, alignment: .leading)
                    .background { if picture != nil { PictureShade() } }
                }
                .overlay(alignment: .topTrailing) {
                    Image(systemName: running ? "stop.fill" : "play.fill").font(.system(size: 9)).foregroundStyle(Color(rgb: 0x242229)).offset(x: running ? 0 : 1)
                        .frame(width: 28, height: 28).background(Color(rgb: 0xFFFEF1).opacity(0.92), in: Circle()).padding(10)
                }
                .clipShape(shape)
                .overlay { if running { shape.strokeBorder(Color.lumaAccent, lineWidth: 3) } }
                .contentShape(shape)
        }
        .buttonStyle(PressStyle())
        .sensoryFeedback(.impact(weight: .light), trigger: running)
        .disabled(blocked).opacity(blocked ? 0.5 : 1)
        .help(running ? "Stop \(scene.name)" : "Run \(scene.name)")
        .accessibilityLabel(running ? "Stop \(scene.name)" : "Run \(scene.name)")
    }
}

// MARK: - Light rows

/// One light in its room's card: its level as blocks in its own colors. Tapping
/// the row switches it; › opens its controls.
private struct LightRow: View {
    let store: HomeStore
    let device: LightDevice
    let open: () -> Void
    let rename: () -> Void
    @State private var hovering = false
    @State private var taps = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var canSwitch: Bool { device.supports("powerSwitch") && device.online != false }
    private var needsName: Bool {
        guard let own = store.home.devices.first(where: { $0.id == device.id }), own.customName == nil else { return false }
        return looksLikeModelName(own.name, sku: own.sku)
    }
    private var pending: String? { store.controlStatus(for: device.id) }
    private var stateText: String {
        if let pending { return pending }
        if device.online == false { return "Offline" }
        switch device.power {
        case true?: return device.brightness.map { "\($0)%" } ?? "On"
        case false?: return "Off"
        case nil: return "No status yet"
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: device.symbol).scaledFont(16).foregroundStyle(device.isLit ? Color.ink : Color.inkSecondary)
                .frame(minWidth: 51).allowsHitTesting(false).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 7) {
                titleLine
                meter.allowsHitTesting(false)
            }
            .padding(.vertical, 9)
            Button(action: open) {
                Image(systemName: "chevron.right").scaledFont(11, .semibold).foregroundStyle(Color.inkSecondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Color, brightness, and details").accessibilityLabel("Controls for \(device.name)")
        }
        .frame(minHeight: 54)
        .background { switchButton } // everything in the row but its two buttons lets touches through to this
        .onHover { hovering = $0 }
        #if os(iOS)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
        #endif
        .contextMenu { menu }
        .sensoryFeedback(.impact(weight: .light), trigger: taps)
        .accessibilityElement(children: .contain)
    }

    private var switchButton: some View {
        Button { taps += 1; canSwitch ? store.perform(.power(!(device.power ?? false)), ids: [device.id]) : open() } label: {
            Color.surface.overlay(Color.ink.opacity(hovering ? 0.03 : 0)).contentShape(Rectangle())
        }
        .buttonStyle(RowPressStyle())
        .accessibilityLabel("\(device.name), \(device.room)")
        .accessibilityValue(stateText)
        .accessibilityHint(canSwitch ? "Switches the light \(device.power == true ? "off" : "on")" : "Opens controls")
        .accessibilityAction(named: "Open controls", open)
        .accessibilityAction(named: "Rename", rename)
    }

    private var titleLine: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                name.lineLimit(1)
                if needsName { nameButton }
                Spacer(minLength: 0)
                state
            }
            VStack(alignment: .leading, spacing: 3) {
                name.lineLimit(3)
                HStack(spacing: 8) { state; if needsName { nameButton } }
            }
        }
    }
    private var name: some View {
        Text(device.name).scaledFont(16, .semibold).foregroundStyle(device.isLit ? Color.ink : Color.inkSecondary)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
    private var state: some View {
        HStack(spacing: 4) {
            if device.online == false && pending == nil { Image(systemName: "wifi.slash").foregroundStyle(Color.danger) }
            Text(stateText).monospacedDigit().foregroundStyle(Color.inkSecondary)
        }
        .scaledFont(14, .medium).lineLimit(1).fixedSize()
        .allowsHitTesting(false).accessibilityHidden(true)
    }
    private var nameButton: some View {
        Button(action: rename) {
            Text("Name it").scaledFont(13, .semibold).foregroundStyle(Color.lumaAccent).lineLimit(1).fixedSize()
                .padding(.horizontal, 9).padding(.vertical, 2).background(Color.lumaAccent.opacity(0.12), in: Capsule())
                .padding(.vertical, 12).contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.vertical, -12) // a full-size target that doesn't make the row taller
        .help("Give this light a name only Luma uses").accessibilityLabel("Name \(device.name)")
    }

    /// A dashed line instead of blocks: the light is offline or hasn't reported.
    private var meter: some View {
        let level = device.isLit ? Double(device.brightness ?? 100) / 100 : 0
        return BlockMeter(colors: device.lookColors, fraction: level, unknown: device.online == false || device.power == nil)
            .opacity(pending == nil ? 1 : 0.45)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: level)
            .animation(.easeOut(duration: 0.2), value: pending)
    }

    @ViewBuilder private var menu: some View {
        Button(device.power == true ? "Turn Off" : "Turn On", systemImage: "power") { store.perform(.power(!(device.power ?? false)), ids: [device.id]) }
            .disabled(!device.supports("powerSwitch"))
        Button("Open Controls", systemImage: "slider.horizontal.3", action: open)
        Divider()
        Button("Rename…", systemImage: "pencil", action: rename)
        Menu("Move to Room") {
            ForEach(store.rooms.filter { $0 != device.room }, id: \.self) { name in
                Button(name) { store.assignRoom(name, id: device.id) }
            }
            Divider()
            Button("New Room…", systemImage: "plus", action: rename)
        }
        Button("Refresh State", systemImage: "arrow.clockwise") { Task { await store.refresh(device) } }
    }
}

private struct RowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.overlay(Color.ink.opacity(configuration.isPressed ? 0.07 : 0))
    }
}

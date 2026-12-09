#if os(macOS)
import SwiftUI
import AppKit
import LumaCore

public struct LumaApp: App {
    /// Shared with Siri / Shortcuts actions, which run in this process.
    @State private var store = HomeStore.shared
    @State private var navigation = LumaNavigation()
    public init() {}
    public var body: some Scene {
        Window("Luma", id: "main") {
            RootView(store: store, navigation: navigation)
                .acceptsActivationClicks()
                .frame(minWidth: 1020, minHeight: 700)
                .tint(.lumaAccentFill)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in store.shutdown() }
                .onChange(of: store.shortcutVocabulary, initial: true) { LumaSiri.vocabularyChanged() }
        }
        .defaultSize(width: 1220, height: 820)
        .windowStyle(.hiddenTitleBar)
        .commands { LumaCommands(store: store, navigation: navigation) }
        MenuBarExtra {
            MenuBarView(store: store, navigation: navigation)
        } label: {
            // The capture indicator stays visible even with the main window closed.
            Image(systemName: store.screenSync.phase == .running || store.liveEffects.running ? "record.circle" : store.poweredCount > 0 ? "lightbulb.led.wide.fill" : "lightbulb.led.wide")
        }
        .menuBarExtraStyle(.window)
    }
}

private func presentMainWindow(_ openWindow: OpenWindowAction, navigation: LumaNavigation, page: Page? = nil) {
    if let page { navigation.selection = .page(page) }
    openWindow(id: "main")
    NSApp.activate(ignoringOtherApps: true)
}

struct LumaCommands: Commands {
    let store: HomeStore
    let navigation: LumaNavigation
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        CommandGroup(replacing: .appInfo) { Button("About Luma") { showAboutPanel() } }
        CommandGroup(replacing: .appSettings) { Button("Settings…") { presentMainWindow(openWindow, navigation: navigation, page: .settings) }.keyboardShortcut(",") }
        CommandGroup(before: .sidebar) {
            Button("Quick Command…") {
                presentMainWindow(openWindow, navigation: navigation)
                navigation.showingCommandPalette = true
            }
            .keyboardShortcut("k", modifiers: .command)
            Divider()
            ForEach(Page.allCases, id: \.self) { page in
                Button(page.rawValue) { presentMainWindow(openWindow, navigation: navigation, page: page) }.keyboardShortcut(page.shortcut)
            }
            Divider()
        }
        CommandMenu("Lights") {
            Button("Turn All Lights On") { store.perform(.power(true), ids: store.lights.filter { $0.supports("powerSwitch") }.map(\.id)) }
                .keyboardShortcut(.upArrow, modifiers: [.command, .option]).disabled(store.devices.isEmpty)
            Button("Turn All Lights Off") { store.perform(.power(false), ids: store.lights.filter { $0.supports("powerSwitch") }.map(\.id)) }
                .keyboardShortcut(.downArrow, modifiers: [.command, .option]).disabled(store.devices.isEmpty)
            Divider()
            Button("Toggle Adaptive Daylight") {
                let next = !store.circadian.enabled
                store.circadian.configure(enabled: next)
                if next { store.circadian.applyNow() }
            }
            Button("Stop Live Effect") { store.liveEffects.stop() }.disabled(!store.liveEffects.running)
            Divider()
            Button("Find Lights on Wi-Fi") { store.fastDiscoverLAN() }.disabled(store.scanning || store.demo)
            Button("Stop Running Scene") { store.stopScene() }.keyboardShortcut(".", modifiers: .command).disabled(store.runningSceneID == nil)
            Button("Stop \(store.screenSync.title)") { store.screenSync.stop() }.disabled(!store.screenSync.isActive)
        }
        CommandGroup(replacing: .help) {
            Link("Luma Source Code", destination: Links.source)
            Link("Report an Issue…", destination: Links.issues)
        }
    }
}

struct MenuBarView: View {
    let store: HomeStore
    let navigation: LumaNavigation
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.devices.isEmpty ? "Luma · No lights yet" : "\(store.poweredCount) of \(store.devices.count) lights on")
                        .font(.system(size: 13, weight: .semibold))
                    HStack(spacing: 6) {
                        Text(store.cloudConnected ? "Cloud + LAN" : (store.devices.contains { $0.ip != nil } ? "Local Wi-Fi" : (store.demo ? "Demo" : "Offline")))
                        if let rtt = store.lanMedianRTTMs { Text("· \(Int(rtt.rounded())) ms LAN") }
                    }
                    .font(.system(size: 11)).foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    presentMainWindow(openWindow, navigation: navigation)
                    navigation.showingCommandPalette = true
                } label: { Image(systemName: "magnifyingglass") }
                .buttonStyle(.bordered).controlSize(.small).help("Quick Command (⌘K)")
                Button("Open") { presentMainWindow(openWindow, navigation: navigation) }
                    .buttonStyle(.borderedProminent).controlSize(.small)
            }

            HStack(spacing: 8) {
                Button { store.perform(.power(true), ids: store.lights.filter { $0.supports("powerSwitch") }.map(\.id)) } label: {
                    Text("All On").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).disabled(store.devices.isEmpty)
                Button { store.perform(.power(false), ids: store.lights.filter { $0.supports("powerSwitch") }.map(\.id)) } label: {
                    Text("All Off").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).disabled(store.devices.isEmpty)
            }
            .controlSize(.small)

            HStack(spacing: 8) {
                Text("Adaptive Daylight").font(.system(size: 12, weight: .medium))
                Spacer()
                Toggle("Adaptive Daylight", isOn: Binding(get: { store.circadian.enabled }, set: { next in
                    store.circadian.configure(enabled: next)
                    if next { store.circadian.applyNow() }
                }))
                .toggleStyle(.switch).labelsHidden().controlSize(.small)
            }

            if let active = store.liveEffects.active {
                HStack(spacing: 8) {
                    Label("\(active.config.preset.rawValue.capitalized) · \(active.targetTitle)", systemImage: "sparkles")
                        .font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer()
                    Button("Stop") { store.liveEffects.stop() }.controlSize(.small)
                }
                .padding(8).background(Color.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if store.screenSync.isActive {
                HStack(spacing: 8) {
                    Text(store.screenSync.phase == .paused ? "\(store.screenSync.title) paused" : "\(store.screenSync.title) active")
                        .font(.system(size: 12, weight: .medium)).lineLimit(1)
                    Spacer()
                    if store.screenSync.phase == .paused {
                        Button("Resume") { Task { await store.screenSync.start() } }.controlSize(.small)
                    } else {
                        Button("Pause") { store.screenSync.pause() }.controlSize(.small)
                    }
                    Button("Stop") { store.screenSync.stop() }.controlSize(.small)
                }
                .padding(8).background(Color.well, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if !store.rooms.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Rooms").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                    if store.rooms.count <= 6 {
                        roomsList
                    } else {
                        ScrollView {
                            roomsList.padding(.trailing, 4)
                        }
                        .frame(height: 220)
                    }
                }
            }

            if !store.home.scenes.isEmpty {
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Scenes").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                        Spacer()
                        if store.runningSceneID != nil {
                            Button("Stop Scene") { store.stopScene() }.buttonStyle(.borderless).controlSize(.small)
                        }
                    }
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                        ForEach(store.home.scenes.prefix(6)) { scene in
                            Button {
                                do { try store.runScene(scene) } catch { store.log(error.localizedDescription, error: true) }
                            } label: {
                                Label(scene.name, systemImage: scene.symbol).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .buttonStyle(.bordered).controlSize(.small).disabled(store.runningSceneID != nil)
                        }
                    }
                }
            }

            Divider()
            HStack(spacing: 10) {
                Button(store.scanning ? "Scanning…" : "Find Lights") { store.fastDiscoverLAN() }
                    .buttonStyle(.borderless).controlSize(.small).disabled(store.scanning || store.demo)
                Button("Settings…") { presentMainWindow(openWindow, navigation: navigation, page: .settings) }
                    .buttonStyle(.borderless).controlSize(.small)
                Spacer()
                Button("Quit") { store.shutdown(); NSApplication.shared.terminate(nil) }
                    .buttonStyle(.borderless).controlSize(.small).keyboardShortcut("q")
            }
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(width: 330)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var roomsList: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(store.rooms, id: \.self) { room in
                let lights = store.lights(in: room).filter { $0.supports("powerSwitch") }
                let onCount = lights.filter { $0.power == true }.count
                HStack(spacing: 8) {
                    Button {
                        navigation.selection = .room(room)
                        presentMainWindow(openWindow, navigation: navigation)
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(room.isEmpty ? "Unassigned" : room).font(.system(size: 12, weight: .medium)).lineLimit(1)
                            Text("\(onCount) of \(lights.count) on").font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Toggle("", isOn: Binding(get: { onCount > 0 }, set: { store.perform(.power($0), ids: lights.map(\.id)) }))
                        .toggleStyle(.switch).labelsHidden().controlSize(.small)
                        .disabled(lights.isEmpty)
                }
            }
        }
    }
}
#endif

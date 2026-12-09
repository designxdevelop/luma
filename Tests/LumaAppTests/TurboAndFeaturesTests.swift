import Foundation
import Testing
#if os(macOS)
import AppKit
import SwiftUI
#endif
import LumaCore
import LumaIntents
@testable import LumaUI

@MainActor @Suite(.serialized) struct TurboAndFeaturesTests {
    private func makeTempFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "luma-turbo-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func withDemoStore(_ body: (HomeStore) async throws -> Void) async throws {
        let folder = try makeTempFolder()
        let store = HomeStore(demo: true, screenSyncDefaults: nil, folder: folder)
        defer {
            store.shutdown()
            try? FileManager.default.removeItem(at: folder)
        }
        try await body(store)
    }

    @Test func parallelWaveRunSceneRunsDevicesConcurrentlyAndPreservesPerDeviceOrder() async throws {
        try await withDemoStore { store in
            let scene = LightScene(
                name: "Parallel Wave",
                symbol: "sparkles",
                steps: [
                    .init(deviceID: "demo-floor", command: .power(true), delayMilliseconds: 200),
                    .init(deviceID: "demo-strip", command: .brightness(88), delayMilliseconds: 200),
                    .init(deviceID: "demo-desk", command: .brightness(91), delayMilliseconds: 200),
                    .init(deviceID: "demo-floor", command: .brightness(44), delayMilliseconds: 50)
                ]
            )
            let start = ContinuousClock.now
            let runID = try store.runScene(scene)
            while store.runs.first(where: { $0.id == runID })?.status == "running" {
                try await Task.sleep(for: .milliseconds(20))
            }
            let elapsed = start.duration(to: .now)
            #expect(store.runs.first(where: { $0.id == runID })?.status == "completed")
            #expect(elapsed < .milliseconds(550))
            #expect(store.devices.first { $0.id == "demo-floor" }?.brightness == 44)
            #expect(store.devices.first { $0.id == "demo-strip" }?.brightness == 88)
            #expect(store.devices.first { $0.id == "demo-desk" }?.brightness == 91)
            #expect(store.restorePoint != nil)

            try store.restoreBeforeScene()
            while store.runningSceneID != nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(store.devices.first { $0.id == "demo-floor" }?.brightness == 65)
            #expect(store.restorePoint == nil)
        }
    }

    @Test func mergePreservesLastKnownIPAndLANRTT() throws {
        let folder = try makeTempFolder()
        let store = HomeStore(demo: true, screenSyncDefaults: nil, folder: folder)
        store.home.devices = []
        defer {
            store.shutdown()
            try? FileManager.default.removeItem(at: folder)
        }

        let initial = LightDevice(
            id: "AA:BB:CC:DD:EE:01",
            sku: "H6199",
            name: "Strip",
            ip: "192.168.1.42",
            capabilities: [.init(type: "devices.capabilities.on_off", instance: "powerSwitch")],
            power: true,
            online: true,
            lastKnownIP: nil,
            lanRTTMs: 11.4
        )
        store.merge(initial)
        #expect(store.devices.first?.lastKnownIP == "192.168.1.42")
        #expect(store.devices.first?.lanRTTMs == 11.4)

        let offlineUpdate = LightDevice(
            id: "AA:BB:CC:DD:EE:01",
            sku: "H6199",
            name: "Strip",
            ip: nil,
            capabilities: [],
            online: false
        )
        store.merge(offlineUpdate)
        #expect(store.devices.first?.lastKnownIP == "192.168.1.42")
        #expect(store.devices.first?.lanRTTMs == 11.4)
    }

    @Test func liveEffectsUpdatesDemoLightsYieldsManuallyAndStops() async throws {
        try await withDemoStore { store in
            let config = LiveEffectConfig(preset: .aurora, spatialMode: .wave, speed: 1, brightnessCap: 75)
            store.liveEffects.start(targetID: "device:demo-floor", title: "Corner glow", deviceIDs: ["demo-floor"], config: config)
            #expect(store.liveEffects.running)
            let expected = store.liveEffects.frameNow(elapsed: 0)
            let floor = try #require(store.devices.first { $0.id == "demo-floor" })
            #expect(floor.power == true)
            #expect(floor.brightness == expected.brightness)
            #expect(floor.rgb == expected.rgb)

            store.perform(.power(false), ids: ["demo-floor"])
            #expect(!store.liveEffects.running)

            store.liveEffects.start(targetID: "all", title: "All Lights", deviceIDs: ["demo-floor", "demo-desk"], config: config)
            #expect(store.liveEffects.active?.deviceIDs == ["demo-floor", "demo-desk"])
            store.perform(.brightness(20), ids: ["demo-floor"])
            #expect(store.liveEffects.active?.deviceIDs == ["demo-desk"])
            store.liveEffects.stop()
            #expect(!store.liveEffects.running)
        }
    }

    @Test func circadianAppliesPresetAndTogglesCleanly() async throws {
        try await withDemoStore { store in
            store.circadian.configure(enabled: true, preset: .focus, wakeMinute: 360, sleepMinute: 1320, brightnessCap: 85)
            try await Task.sleep(for: .milliseconds(30))
            let expected = store.circadian.currentTarget()
            #expect(store.circadian.enabled)
            #expect(store.circadian.config.preset == .focus)
            #expect(store.circadian.lastTarget == expected)

            let desk = try #require(store.devices.first { $0.id == "demo-desk" })
            #expect(desk.colorTemperature == expected.kelvin)
            #expect(desk.brightness == expected.brightness)

            store.circadian.setPreset(.gentle, enable: false)
            #expect(!store.circadian.enabled)
            #expect(store.circadian.config.preset == .gentle)
        }
    }

    @Test func transitionControllerStepsSleepFadeWithoutSelfYield() async throws {
        try await withDemoStore { store in
            let plan = TransitionPlan(kind: .sleepFade, durationSeconds: 60, brightness: 80, kelvin: 4000)
            store.transitions.start(targetID: "device:demo-floor", title: "Corner glow", deviceIDs: ["demo-floor"], plan: plan)
            #expect(store.transitions.active["device:demo-floor"] != nil)

            let midCommands = store.transitions.step(targetID: "device:demo-floor", deltaSeconds: 30)
            try await Task.sleep(for: .milliseconds(30))
            #expect(!midCommands.isEmpty)
            let activeMid = try #require(store.transitions.active["device:demo-floor"])
            #expect(abs(activeMid.progress - 0.5) < 0.05)

            let finalCommands = store.transitions.step(targetID: "device:demo-floor", deltaSeconds: 30)
            try await Task.sleep(for: .milliseconds(30))
            #expect(finalCommands.contains(.power(false)))
            #expect(store.transitions.active["device:demo-floor"] == nil)
            #expect(store.devices.first { $0.id == "demo-floor" }?.power == false)
        }
    }

    @Test func commandQuickActionsSearchAndExecuteControllers() async throws {
        try await withDemoStore { store in
            let actions = store.commandQuickActions
            let aurora = try #require(CommandPaletteEngine.search("Aurora", in: actions).first {
                if case .liveEffect(.aurora) = $0.kind { return true }
                return false
            })
            store.executeQuickAction(aurora)
            #expect(store.liveEffects.active?.config.preset == .aurora)
            store.liveEffects.stop()

            let circadian = try #require(actions.first {
                if case .circadian(.focus) = $0.kind { return true }
                return false
            })
            store.executeQuickAction(circadian)
            #expect(store.circadian.enabled)
            store.circadian.configure(enabled: false)

            let bedroomOn = try #require(actions.first {
                if case .roomPower("Bedroom", true) = $0.kind { return true }
                return false
            })
            store.executeQuickAction(bedroomOn)
            try await Task.sleep(for: .milliseconds(30))
            #expect(store.devices.first { $0.id == "demo-bed" }?.power == true)
        }
    }

    @Test func newSiriIntentsControlEffectsSleepFadeAndCircadian() async throws {
        try await withDemoStore { store in
            while IntentHost.testStore != nil { try? await Task.sleep(for: .milliseconds(5)) }
            IntentHost.testStore = store
            defer { IntentHost.testStore = nil }

            let bedroom = try #require(try await RoomQuery().entities(for: ["Bedroom"]).first)
            let toggle = ToggleRoomIntent(); toggle.room = bedroom
            _ = try await toggle.perform()
            #expect(store.devices.first { $0.id == "demo-bed" }?.power == true)
            _ = try await toggle.perform()
            #expect(store.devices.first { $0.id == "demo-bed" }?.power == false)

            let living = try #require(try await RoomQuery().entities(for: ["Living room"]).first)
            let startEffect = StartLiveEffectIntent(); startEffect.effect = .ocean; startEffect.room = living
            _ = try await startEffect.perform()
            #expect(store.liveEffects.running)
            #expect(store.liveEffects.active?.config.preset == .ocean)

            let stopEffect = StopLiveEffectIntent()
            _ = try await stopEffect.perform()
            #expect(!store.liveEffects.running)

            let sleepFade = SleepFadeRoomIntent(); sleepFade.room = living; sleepFade.minutes = 15
            _ = try await sleepFade.perform()
            #expect(store.transitions.active["room:Living room"] != nil)
            store.transitions.cancel(targetID: "room:Living room")

            let daylight = ToggleCircadianIntent(); daylight.enabled = true
            _ = try await daylight.perform()
            #expect(store.circadian.enabled)
            daylight.enabled = false
            _ = try await daylight.perform()
            #expect(!store.circadian.enabled)
        }
    }

    #if os(macOS)
    @Test func menuBarViewDoesNotCollapseRoomsList() async throws {
        let _ = NSApplication.shared
        try await withDemoStore { store in
            store.home.devices = []
            store.home.scenes = []

            func makeRoomDevice(index: Int, room: String, on: Bool) -> LightDevice {
                LightDevice(
                    id: "dev-\(index)",
                    sku: "H6008",
                    name: "Light \(index)",
                    room: room,
                    capabilities: [Capability(type: "devices.capabilities.on_off", instance: "powerSwitch")],
                    power: on
                )
            }

            @MainActor func measureHeight() -> CGFloat {
                let hosting = NSHostingView(rootView: MenuBarView(store: store, navigation: LumaNavigation()))
                hosting.layoutSubtreeIfNeeded()
                return hosting.fittingSize.height
            }

            let emptyHeight = measureHeight()

            store.home.devices = [
                makeRoomDevice(index: 1, room: "Bedroom", on: true),
                makeRoomDevice(index: 2, room: "Kitchen", on: false),
                makeRoomDevice(index: 3, room: "Living Room", on: true),
                makeRoomDevice(index: 4, room: "Office", on: false),
            ]
            let fourRoomsHeight = measureHeight()
            #expect(fourRoomsHeight >= emptyHeight + 120)

            store.home.devices = (1...10).map { i in
                makeRoomDevice(index: i, room: String(format: "Room %02d", i), on: i.isMultiple(of: 2))
            }
            let tenRoomsHeight = measureHeight()
            #expect(tenRoomsHeight >= emptyHeight + 210)
            #expect(tenRoomsHeight <= emptyHeight + 300)
        }
    }
    #endif
}

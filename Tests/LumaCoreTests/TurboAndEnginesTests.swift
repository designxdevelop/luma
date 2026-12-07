import Foundation
import Testing
@testable import LumaCore

struct TurboAndEnginesTests {
    private func lamp(_ id: String, ip: String? = nil) -> LightDevice {
        LightDevice(id: id, sku: "H6008", name: id, ip: ip)
    }

    private func message(_ data: Data) throws -> JSONValue {
        try #require(JSONDecoder().decode(JSONValue.self, from: data)["msg"])
    }

    @Test func razerWireVectorsIncludeBigEndianLengthAndChecksum() throws {
        #expect(try message(LANPacket.razerEnable()) == .object(["cmd": .string("razer"), "data": .object(["pt": .string("uwABsQEK")])]))
        #expect(try message(LANPacket.razerDisable())["data"]?["pt"] == .string("uwABsQAL"))
        let body = try message(LANPacket.razerFrame([0x112233, 0xFF0088]))
        #expect(body["cmd"]?.string == "razer")
        let bytes = try #require(body["data"]?["pt"]?.string.flatMap { Data(base64Encoded: $0) })
        let expected: [UInt8] = [0xBB, 0, 8, 0xB0, 1, 2, 0x11, 0x22, 0x33, 0xFF, 0, 0x88]
        #expect(Array(bytes) == expected + [expected.reduce(0, ^)])
        let full = try message(LANPacket.razerFrame(Array(repeating: 0xFFFFFF, count: 100)))
        let longest = try #require(full["data"]?["pt"]?.string.flatMap { Data(base64Encoded: $0) })
        #expect(Array(longest.prefix(6)) == [0xBB, 1, 46, 0xB0, 1, 100])
        #expect(longest.count == 307 && longest.reduce(0, ^) == 0)
        for invalid in [[], [-1], [0x1000000], Array(repeating: 0, count: 101)] {
            #expect(throws: LumaError.self) { try LANPacket.razerFrame(invalid) }
        }
    }

    @Test func ptRealPreservesFrameOrderAndRejectsCorruption() throws {
        let frames = [GoveeBLE.power(true), try GoveeBLE.brightness(19)]
        let body = try message(LANPacket.ptReal(frames))
        #expect(body["cmd"]?.string == "ptReal")
        #expect(body["data"]?["command"]?.array == frames.map { JSONValue.string(Data($0).base64EncodedString()) })
        var corrupt = frames
        corrupt[1][19] ^= 1
        for invalid in [[], [[]], corrupt, [[UInt8](repeating: 0, count: 19)]] {
            #expect(throws: LumaError.self) { try LANPacket.ptReal(invalid) }
        }
    }

    @Test @MainActor func discoveryFansOutBestEffortAndReportsOnlyObservedRTTs() throws {
        let lan = GoveeLAN()
        let a = "192.168.1.25", b = "192.168.1.26", broadcast = "192.168.1.255"
        var destinations: [String] = []
        try lan.discover(knownIPs: [a, a, "invalid", "127.0.0.1", b, broadcast], broadcasts: [broadcast]) { data, ip, port in
            destinations.append(ip)
            #expect(try message(data) == .object(["cmd": .string("scan"), "data": .object(["account_topic": .string("reserve")])]))
            #expect(port == 4001)
            if ip == broadcast { throw POSIXError(.ENETUNREACH) }
        }
        #expect(destinations.count == 5)
        #expect(Set(destinations) == [a, b, broadcast, "239.255.255.250", "255.255.255.255"])
        #expect(lan.medianRTTMs == nil)
        lan.registerKnown(lamp("a", ip: a))
        let status = LANPacket.Received.status(.init(power: true, brightness: 52, rgb: 0x112233, kelvin: 0))
        let first = try #require(lan.apply(.discovery(lamp("a", ip: a)), from: a))
        #expect(first.lastKnownIP == a && first.lanRTTMs == lan.rttByIP[a] && first.lanRTTMs != nil)
        try lan.requestStatus(ip: b) { data, ip, port in
            #expect(ip == b && port == 4003)
            let body = try message(data)
            #expect(body["cmd"]?.string == "devStatus")
        }
        var cached = lamp("cloud-device", ip: b)
        cached.customName = "Desk"
        lan.registerKnown(cached)
        let second = try #require(lan.apply(status, from: b))
        #expect(second.customName == "Desk" && second.id == "cloud-device" && second.power == true)
        let rtt = try #require(second.lanRTTMs)
        #expect(rtt >= 0 && lan.medianRTTMs == ((first.lanRTTMs ?? -1) + rtt) / 2)
        #expect(lan.apply(status, from: b)?.lanRTTMs == rtt)
        #expect(throws: POSIXError.self) {
            try lan.discover(knownIPs: [], broadcasts: []) { _, _, _ in throw POSIXError(.EACCES) }
        }
        try lan.requestStatus(ip: a) { _, _, _ in }
        lan.stop()
        #expect(lan.medianRTTMs == nil && lan.rttByIP.isEmpty)
        #expect(lan.apply(status, from: a) == nil)
        #expect(lan.apply(.discovery(lamp("a", ip: a)), from: a)?.lanRTTMs == nil)
    }

    @Test @MainActor func streamingRequiresAnOpenSocketAndAValidDestination() {
        let lan = GoveeLAN()
        let frame = GoveeBLE.power(true)
        for device in [lamp("no-ip"), lamp("group", ip: "239.255.255.250"), lamp("valid", ip: "192.168.0.2")] {
            #expect(throws: LumaError.self) { try lan.setRazerMode(device: device, enabled: true) }
            #expect(throws: LumaError.self) { try lan.streamRazer(device: device, colors: [0xFF]) }
            #expect(throws: LumaError.self) { try lan.sendRawFrames(device: device, frames: [frame]) }
        }
    }

    @Test func metadataRoundTripsButNeverAppearsInCompatibilityReports() throws {
        let old = Data(#"{"id":"a","sku":"H6008","name":"Desk","room":"Office","capabilities":[],"isDemo":false}"#.utf8)
        var device = try JSONDecoder().decode(LightDevice.self, from: old)
        #expect(device.lastKnownIP == nil && device.lanRTTMs == nil && device.razerCapable == nil)
        #expect(!device.supportsMultiZoneLAN)
        device.ip = "192.168.1.2"
        let baseline = CompatibilityReport.text(for: [device], app: "test")
        device.lastKnownIP = "10.1.2.3"
        device.lanRTTMs = 42.25
        device.razerCapable = true
        #expect(CompatibilityReport.text(for: [device], app: "test") == baseline)
        #expect(try JSONDecoder().decode(LightDevice.self, from: JSONEncoder().encode(device)) == device)
        #expect(device.supportsMultiZoneLAN)
        device.razerCapable = false
        #expect(!device.supportsMultiZoneLAN)
        device.capabilities = [.init(type: "color", instance: "segmentedColorRgb")]
        #expect(device.supportsMultiZoneLAN)
        device.ip = nil
        #expect(!device.supportsMultiZoneLAN)
    }

    @Test func basicBLEProfilesChooseTheirColorDialect() throws {
        let classic = ["H6008", "H6009", "H6159", "H6160", "H6163"]
        let segmented = ["H6056", "H6072", "H6076", "H6199", "H619A", "H619B", "H619C", "H619D", "H619E", "H61A0", "H61A1", "H61A2", "H61E1"]
        for sku in classic + segmented {
            let profile = try #require(GoveeBLEProfile.resolve(model: sku.lowercased(), pact: nil))
            #expect(profile.model == sku && profile.features == [.power, .brightness, .color])
            #expect(profile.colorGrammar == (classic.contains(sku) ? .classicRGB : .segmentMask))
            let bytes = profile.colorFrame(red: 0x11, green: 0x22, blue: 0x33)
            #expect(GoveeBLE.isValidFrame(bytes))
            if sku == "H6008" || sku == "H6009" { #expect(bytes[2] == 0x0D) }
            else if classic.contains(sku) { #expect(bytes[2] == 0x02) }
            else { #expect(bytes[2] == 0x15 && profile.wholeMask != 0) }
        }
        #expect(GoveeBLEProfile.resolve(model: "H6159", pact: .init(type: 2, code: 1))?.colorFrame(red: 0, green: 1, blue: 2)[2] == 0x0D)
        #expect(GoveeBLE.classicColor(red: 1, green: 2, blue: 3) == GoveeBLE.frame([0x33, 5, 2, 1, 2, 3]))
        for value in [2000, 4000, 9000] {
            let frame = try GoveeBLE.kelvin(value)
            #expect(GoveeBLE.isValidFrame(frame) && Int(frame[6]) << 8 | Int(frame[7]) == value)
            #expect(frame[3..<6].elementsEqual(frame[8..<11]))
        }
        for value in [Int.min, 1999, 9001, Int.max] { #expect(throws: LumaError.self) { try GoveeBLE.kelvin(value) } }
        #expect(GoveeBLEProfile.resolve(model: "H6127", pact: nil) == nil)
    }

    @Test func stripSamplerUsesRegionOrientationBrightnessAndVividWeights() throws {
        let red = [1.0, 1, 0, 0, 1, 1, 0, 0], green = [1.0, 0, 1, 0, 1, 0, 1, 0]
        let grid = try #require(ScreenGrid(columns: 2, rows: 2, cells: red + green + green + red))
        func colors(_ region: ScreenRegion, _ count: Int, _ cap: Double = 100) -> [Int] {
            grid.sampleStrip(along: region, count: count, depth: 0.15, vivid: true, brightnessCap: cap, saturation: 0)
        }
        #expect(colors(.edgeTop, 4) == [0xFF0000, 0xFF0000, 0x00FF00, 0x00FF00])
        #expect(colors(.edgeRight, 2, 50) == [0x008000, 0x800000])
        #expect(colors(.full, 0).isEmpty && colors(.full, Int.max).count == 100)
        let weighted = try #require(ScreenGrid(columns: 1, rows: 1, cells: [1, 1, 0, 0, 1, 0, 0, 1]))
        #expect(weighted.sampleStrip(along: .full, count: 1, depth: .nan, vivid: true, brightnessCap: 100, saturation: 0) == [255])
        #expect(weighted.sampleStrip(along: .full, count: 1, depth: 0.1, vivid: false, brightnessCap: 100, saturation: 0) == [0xFF0000])
    }

    @Test func spectrumStripInterpolatesAndRespectsSilenceAndCap() throws {
        let bass = try #require(AudioLevels(level: 1, bands: [1, 0, 0, 0, 0, 0, 0, 0]))
        let strip = AudioReactive.spectrumStrip(bass, count: 15, brightnessCap: 50)
        #expect(strip[0] == 0x800000 && strip[1] != 0 && strip.dropFirst(2).allSatisfy { $0 == 0 })
        let silence = try #require(AudioLevels(level: 0, bands: Array(repeating: 0, count: 8)))
        #expect(AudioReactive.spectrumStrip(silence, count: 2, brightnessCap: 100) == [0, 0])
        #expect(AudioReactive.spectrumStrip(bass, count: -1, brightnessCap: 10).isEmpty)
        #expect(AudioReactive.spectrumStrip(bass, count: Int.max, brightnessCap: .nan) == Array(repeating: 0, count: 100))
    }

    @Test func effectsAreDeterministicBoundedAndSpatial() throws {
        for preset in LiveEffectPreset.allCases {
            let config = LiveEffectConfig(preset: preset, spatialMode: .mirrored, brightnessCap: 23)
            let frame = LiveEffectEngine.frame(config, elapsed: 1, count: 12)
            #expect(frame == LiveEffectEngine.frame(config, elapsed: 9, count: 12))
            #expect((1...23).contains(frame.brightness) && frame.colors.count == 12)
            #expect(frame.colors.elementsEqual(frame.colors.reversed()))
            #expect(frame.colors.allSatisfy { rgb in [0, 8, 16].allSatisfy { (rgb >> $0) & 255 <= 59 } })
            #expect(try JSONDecoder().decode(LiveEffectConfig.self, from: JSONEncoder().encode(config)) == config)
        }
        let uniform = LiveEffectConfig(preset: .rainbow, spatialMode: .uniform, speed: 0)
        #expect(Set(LiveEffectEngine.frame(uniform, elapsed: .nan, count: 100).colors).count == 1)
        #expect(LiveEffectEngine.frame(uniform, elapsed: .infinity, count: Int.max).colors.count == 100)
        #expect(Set(LiveEffectEngine.frame(.init(preset: .rainbow), elapsed: 0, count: 12).colors).count == 12)
    }

    @Test func circadianSupportsOvernightSchedulesAndSmoothEndpoints() {
        let config = CircadianConfig(preset: .focus, wakeMinute: 1200, sleepMinute: 480, brightnessCap: 75)
        let noon = CircadianEngine.target(config, minuteOfDay: 120)
        let night = CircadianEngine.target(config, minuteOfDay: 700)
        #expect(noon.kelvin == 6500 && noon.brightness == 75)
        #expect(noon == CircadianEngine.target(config, minuteOfDay: 120 - 1440))
        #expect(night.kelvin == 2700 && night.brightness < noon.brightness)
        #expect(CircadianEngine.target(config, minuteOfDay: 1200) == night)
        #expect(CircadianEngine.target(config, minuteOfDay: 480) == night)
        for minute in 0..<1440 {
            let sample = CircadianEngine.target(config, minuteOfDay: minute)
            #expect((2700...6500).contains(sample.kelvin) && (1...75).contains(sample.brightness))
        }
    }

    @Test func transitionsEmitOnlyChangesAndReachPowerBoundariesOnce() {
        let wake = TransitionPlan(kind: .sunriseWake, durationSeconds: 60, brightness: 70, kelvin: 5000)
        #expect(TransitionEngine.commands(for: wake, elapsed: 0) == [.power(true), .brightness(1), .kelvin(2000)])
        #expect(TransitionEngine.commands(for: wake, elapsed: 30, previousElapsed: 0) == [.brightness(36), .kelvin(3500)])
        #expect(TransitionEngine.commands(for: wake, elapsed: 60, previousElapsed: 30) == [.brightness(70), .kelvin(5000)])
        #expect(TransitionEngine.commands(for: wake, elapsed: 61, previousElapsed: 60).isEmpty)
        var sleep = wake
        sleep.kind = .sleepFade
        #expect(TransitionEngine.commands(for: sleep, elapsed: 0) == [.brightness(70), .kelvin(5000)])
        #expect(TransitionEngine.commands(for: sleep, elapsed: 60, previousElapsed: 59) == [.power(false)])
        #expect(TransitionEngine.commands(for: sleep, elapsed: 61, previousElapsed: 60).isEmpty)
        sleep.durationSeconds = 0
        #expect(TransitionEngine.commands(for: sleep, elapsed: 0) == [.power(false)])
    }

    @Test func gradientsUsePinCoordinatesAndLinearLightStops() throws {
        for direction in SpatialGradientDirection.allCases {
            let gradient = SpatialGradient(colors: [0, 0xFFFFFF], direction: direction)
            let p = try FloorPlanPin(deviceID: "p", x: 0.5, y: 0.5)
            #expect(gradient.colors(for: [p])["p"] == (direction == .radial ? 0 : 0xBCBCBC))
        }
        #expect(SpatialGradient.sample([], at: .nan) == 0)
        #expect(SpatialGradient.sample([0x123456], at: 42) == 0x123456)
        for preset in SpatialGradientPreset.allCases {
            #expect(SpatialGradient.sample(preset.colors, at: -1) == preset.colors.first)
            #expect(SpatialGradient.sample(preset.colors, at: 2) == preset.colors.last)
        }
    }

    @Test func paletteRanksTitlesSearchesKeywordsAndExcludesAppliances() {
        var desk = lamp("desk", ip: "10.0.0.4")
        desk.customName = "Café lamp"
        desk.room = "Office"
        var heater = desk
        heater.id = "heater"
        heater.deviceType = "devices.types.heater"
        let scene = LightScene(name: "Office evening", steps: [])
        let actions = CommandPaletteEngine.actions(devices: [heater, desk], scenes: [scene])
        #expect(!actions.contains { $0.id.contains("heater") })
        #expect(Set(actions.map(\.id)).count == actions.count)
        #expect(CommandPaletteEngine.search("turn on cafe", in: actions).first?.kind == .devicePower(id: "desk", on: true))
        #expect(CommandPaletteEngine.search("office off", in: actions).first?.kind == .roomPower(room: "Office", on: false))
        #expect(CommandPaletteEngine.search("run offi eve", in: actions).first?.kind == .scene(id: scene.id))
        #expect(CommandPaletteEngine.search("wake", in: actions).first?.kind == .transition(.sunriseWake))
        #expect(CommandPaletteEngine.search("unmatched", in: actions).isEmpty)
        #expect(CommandPaletteEngine.search("", in: actions, limit: 2) == Array(actions.prefix(2)))
    }
}

extension TurboAndEnginesTests {
    private func requestedIDs(_ fixture: CloudFixture) throws -> [String] {
        try fixture.requests.map { request, _ in
            let data = try #require(request.httpBody)
            return try #require(JSONDecoder().decode(JSONValue.self, from: data)["payload"]?["device"]?.string)
        }
    }

    @Test func independentDeviceDispatchesDuringAnUnfinishedRequestAndSkipsACoolingPeer() async throws {
        var held = MockResponse("")
        held.held = true
        let success = MockResponse(#"{"code":200}"#)
        let fixture = CloudFixture([held, success, success])
        defer { fixture.finish() }
        let cloud = fixture.cloud
        let a = lamp("A"), b = lamp("B")
        let slow = Task { try await cloud.control(device: a, command: .power(true)) }
        defer { slow.cancel() }
        for _ in 0..<200 where fixture.requests.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        try #require(fixture.requests.count == 1)
        let cooling = Task { try await cloud.control(device: a, command: .brightness(42)) }
        try await Task.sleep(for: .milliseconds(10))
        let ready = Task { try await cloud.control(device: b, command: .power(true), priority: .background) }
        // Keep the first response outstanding until the second device has been observed.
        for _ in 0..<240 where fixture.requests.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        let beforeCancellation = try requestedIDs(fixture)
        slow.cancel()
        #expect(beforeCancellation.prefix(2) == ["A", "B"])
        await #expect(throws: CancellationError.self) { try await slow.value }
        try await ready.value
        try await cooling.value
        #expect(try requestedIDs(fixture) == ["A", "B", "A"])
        let times = fixture.requests.map(\.1)
        if times.count == 3 {
            #expect(times[0].duration(to: times[1]) >= .milliseconds(75))
            #expect(times[0].duration(to: times[2]) >= .milliseconds(990))
        }
    }

    @Test func accountBackoffPreservesPriorityAndArrivalOrderWithinEachPriority() async throws {
        var limited = MockResponse("{}", status: 429)
        limited.headers["Retry-After"] = "2"
        let fixture = CloudFixture([limited] + Array(repeating: MockResponse(#"{"code":200}"#), count: 4))
        defer { fixture.finish() }
        let cloud = fixture.cloud
        await #expect(throws: LumaError.self) { try await cloud.control(device: lamp("seed"), command: .power(true)) }
        let work: [(String, RequestPriority)] = [("background", .background), ("interactive", .interactive),
                                                ("control-1", .control), ("control-2", .control)]
        var tasks: [Task<Void, any Error>] = []
        for (id, priority) in work {
            let device = lamp(id)
            tasks.append(Task { try await cloud.control(device: device, command: .power(true), priority: priority) })
            try await Task.sleep(for: .milliseconds(20))
        }
        for task in tasks { try await task.value }
        #expect(try requestedIDs(fixture) == ["seed", "control-1", "control-2", "interactive", "background"])
        let times = fixture.requests.map(\.1)
        if times.count == 5 {
            #expect(times[0].duration(to: times[1]) >= .milliseconds(1990))
            for i in 2..<5 { #expect(times[i - 1].duration(to: times[i]) >= .milliseconds(75)) }
        }
    }

    @Test func prewarmSkipsMockSessionsAndDefaultSessionUsesShortTimeout() async {
        let fixture = CloudFixture([])
        defer { fixture.finish() }
        await fixture.cloud.prewarm()
        #expect(fixture.requests.isEmpty)
        let session = GoveeCloud.makeDefaultSession()
        defer { session.finishTasksAndInvalidate() }
        let config = session.configuration
        #expect(config.httpMaximumConnectionsPerHost == 6)
        #expect(config.timeoutIntervalForRequest == 20)
        #expect(!config.waitsForConnectivity)
    }
}

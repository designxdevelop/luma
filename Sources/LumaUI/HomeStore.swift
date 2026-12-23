import SwiftUI
import Observation
import Network
import LumaCore

struct ActivityEntry: Identifiable {
    let id = UUID()
    let time = Date()
    let message: String
    let isError: Bool
}

@Observable final class HomeStore {
    var iCloudStatus = "Checking iCloud…"
    /// Internal so tests can attach one with a fake transport.
    var configurationSync: CloudSyncCoordinator?
    private let useSignedCloud: Bool
    private let syncTransport: (any CloudSyncExchanging)?
    private var scheduleOwners: [UUID: String] = [:]
    /// Explicit primary/fallback per schedule. Absent = legacy single-installation schedule.
    private(set) var coordinations: [UUID: ScheduleCoordination] = [:]
    private(set) var schedulerDevices: [SchedulerDevice] = []
    private(set) var scheduleStatus: [UUID: String] = [:]
    private var scheduleCoordinator: ScheduleCoordinator?
#if os(macOS)
    private var schedulerActivity: (any NSObjectProtocol)?
#endif
    private let installationID: String = {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: "LumaSyncInstallation") { return id }
        let id = UUID().uuidString; defaults.set(id, forKey: "LumaSyncInstallation"); return id
    }()
    var home = SavedHome()
    private(set) var floorPlans: [FloorPlan] = []
    private var canSaveFloorPlans = true
    private var floorPlanStorage: FloorPlanStorage { FloorPlanStorage(folder: folderOverride ?? HomeStorage(demo: demo).folder) }
    var activity: [ActivityEntry] = []
    var notice: String?
    var busy = false
    var scanning = false
    var cloudConnected = false
    /// A Govee Home sign-in token is in the Keychain (read-only device-list import).
    var accountSignedIn = false
    /// Last account or file import, by Luma light ID. In memory only: BLE identity isn't saved.
    var accountEntries: [String: GoveeHomeImport.Entry] = [:]
    /// Govee Home control groups and automations from the last signed-in import, saved with the home.
    var accountGroups: [GoveeHomeImport.HomeGroup] = [] { didSet { if !demo { home.goveeHomeGroups = accountGroups.isEmpty ? nil : accountGroups } } }
    var accountAutomations: [GoveeHomeImport.Automation] = [] { didSet { if !demo { home.goveeHomeAutomations = accountAutomations.isEmpty ? nil : accountAutomations } } }
    /// Each light's last known state from just before the most recent scene run by hand (app, Siri/Shortcuts, watch).
    /// Schedule and webhook runs pass `saveRestorePoint: false` and leave it alone.
    var restorePoint: LightScene?
    var webhookRunning = false
    var webhookStatus = "Stopped"
    var webhookToken = ""
    /// SHA-256 fingerprint and PEM of the webhook server's certificate, once started.
    var webhookCertificate: (fingerprint: String, spkiPin: String, pem: String)?
    var runningSceneID: UUID?
    var runs: [AutomationRun] = []
    var demo: Bool
    var canSave = true
    /// False when schedule-owners.json or schedule-coordination.json exists but can't be read:
    /// those files are preserved, and nothing runs, saves, or syncs schedule ownership from empty state.
    var canSaveSchedules = true
    /// The legacy scheduler's previous tick. Starts just before this minute, so a launch at 7:00:05 still runs 7:00.
    private var lastScheduleTick = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 / 60).rounded(.down) * 60 - 1)
    /// Due legacy runs that found a scene running, in due order. In memory only.
    private var queuedSchedules: [(id: UUID, key: String, at: Date)] = []
    /// iCloud-triggered cloud reconnects back off from 30 s to 30 min, and stop for a key Govee
    /// rejected until the saved key changes or a connect succeeds.
    var cloudRetry = (at: Date.distantPast, delay: 30.0, rejectedKey: String?.none)
    /// iCloud records already logged as unreadable, so a 30 s exchange doesn't repeat the entry.
    private var skippedSyncKeys: Set<String> = []
    let screenSync: ScreenSync
    /// Shared schedules: run here (Mac), or pair with the computer that runs them.
    private(set) var scheduleSync: ScheduleSyncController
    private let storage: HomeStorage
    /// Tests pass a temporary folder: home, sidecars, activity log, floor plans and doorbell settings all live there.
    private let folderOverride: URL?
    var storageFolder: URL { storage.folder }
    /// Scene pictures read so far (nil: the scene has none), and a count that redraws them. See SceneArtwork.swift.
    @ObservationIgnored var loadedArtwork: [UUID: CGImage?] = [:]
    var artworkRevision = 0
    private let screenSyncDefaults: UserDefaults?
    private var shuttingDown = false
    private(set) var cloud: GoveeCloud?
    let lan = GoveeLAN()
    let liveEffects = LiveEffectsController()
    let circadian = CircadianController()
    let transitions = TransitionController()
    private(set) var lanMedianRTTMs: Double?
    private(set) var lastCommandLatencyMs: Double?
    private(set) var cloudInFlightCount: Int = 0
    private(set) var networkPathSummary: String = "Checking network…"
    @ObservationIgnored private var pathMonitor: NWPathMonitor?
    @ObservationIgnored private var pathWasSatisfied = false
    @ObservationIgnored private var pathDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var cloudSweepTask: Task<Void, Never>?
    @ObservationIgnored private var activeRazerDeviceIDs: Set<String> = []
    @ObservationIgnored private var lastManualStreamAt: [String: ContinuousClock.Instant] = [:]
    /// Doorbell alert: settings, light I/O, Alexa relay poll, and its webhook routes.
    let doorbell = DoorbellAlertController()
    private let server = WebhookServer()
    private var timerTask: Task<Void, Never>?
    private var sceneTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var pendingControls: [ControlKey: PendingControl] = [:]
    private var commandQueues: [String: [QueuedControl]] = [:]
    private var commandWorkers: [String: Task<Void, Never>] = [:]
    private var inFlightControls: [String: QueuedControl] = [:]
    private var confirmationTasks: [ControlKey: Task<Void, Never>] = [:]
    var deviceRevisions: [String: UInt64] = [:]
    private var recentConfirmations: [ControlKey: RecentConfirmation] = [:]

    // Requested values are a display overlay. Persistence and API telemetry keep
    // the last reported state, so an optimistic edit is never saved as confirmed.
    var devices: [LightDevice] {
        guard !pendingControls.isEmpty || home.devices.contains(where: { $0.customName != nil }) else { return home.devices }
        return home.devices.map { device in
            var displayed = device
            displayed.name = device.customName ?? device.name
            for (key, pending) in pendingControls where key.deviceID == device.id { displayed.display(pending.command) }
            return displayed
        }
    }
    func controlStatus(for deviceID: String) -> String? {
        let pending = pendingControls.filter { $0.key.deviceID == deviceID }.map(\.value)
        if pending.contains(where: { $0.phase == .queued || $0.phase == .sending }) { return "Updating…" }
        return pending.isEmpty ? nil : "Waiting for light…"
    }
    func hasOrdinaryControl(for deviceID: String) -> Bool {
        pendingControls.keys.contains { $0.deviceID == deviceID }
            || !(commandQueues[deviceID]?.isEmpty ?? true)
            || inFlightControls[deviceID] != nil
            || doorbell.isAlerting(deviceID)
    }
    var rooms: [String] { Array(Set(devices.map(\.room))).sorted() }
    /// Waits for the launch-time cloud reconnect, so early requests have a route.
    /// Resolves once the client exists, not after the state sweep that follows,
    /// so a cold-launch Siri or watch request isn't held behind every light's read.
    func ready() async {
        // ponytail: 50 ms poll; a continuation list if more callers ever wait here.
        while cloud == nil, reconnecting, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
    }
    private var reconnecting = false
    /// Operations whose caller was already resumed when the light or cloud accepted them.
    private var resumedOnAccept: Set<UUID> = []
    var poweredCount: Int { devices.filter { $0.power == true }.count }
    /// Devices bulk actions (All On, rooms, watch, webhooks) may touch: never appliances or sensors.
    var lights: [LightDevice] { devices.filter { DeviceReadings.isLight(type: $0.deviceType) } }
    /// Last cloud readings per device, in memory only.
    var readings: [String: (list: [DeviceReadings.Reading], at: Date)] = [:]

    /// The app's one store, shared by its window, the watch relay, and Siri / Shortcuts
    /// actions. Created on first use, which may be a background launch with no window.
    /// Tests build their own stores and must not touch this: it reads the real home and Keychain.
    static let shared = HomeStore()

    init(demo demoOverride: Bool? = nil, cloud: GoveeCloud? = nil, screenSyncDefaults: UserDefaults? = .standard, folder: URL? = nil,
         syncTransport: (any CloudSyncExchanging)? = nil) {
        self.syncTransport = syncTransport
        useSignedCloud = demoOverride == nil && syncTransport == nil && CloudAvailability.isEntitled
        let isDemo = demoOverride ?? CommandLine.arguments.contains("--demo")
        demo = isDemo
        folderOverride = folder
        storage = folder.map(HomeStorage.init(folder:)) ?? HomeStorage(demo: false)
        scheduleSync = ScheduleSyncController(folder: isDemo ? nil : storage.folder)
        self.screenSyncDefaults = screenSyncDefaults
        screenSync = ScreenSync(defaults: isDemo ? nil : screenSyncDefaults)
        self.cloud = cloud
        cloudConnected = cloud != nil
        if !isDemo { accountSignedIn = (try? SecretStore.read(Self.accountTokenKey)) != nil }
        do { home = try storage.load() }
        catch { canSave = false; notice = "Your saved home could not be read. It has been preserved at \(storage.folder.path)." }
        do {
            scheduleOwners = try Self.readIfPresent([UUID: String].self, storage.folder.appending(path: "schedule-owners.json")) ?? [:]
            coordinations = try Self.readIfPresent([UUID: ScheduleCoordination].self, storage.folder.appending(path: "schedule-coordination.json")) ?? [:]
        } catch { canSaveSchedules = false }
        schedulerDevices = [thisSchedulerDevice]
        for i in home.devices.indices { home.devices[i].ip = nil; home.devices[i].online = nil }
        accountGroups = home.goveeHomeGroups ?? []; accountAutomations = home.goveeHomeAutomations ?? []
        if demo { loadDemo() }
        do { floorPlans = try floorPlanStorage.load() }
        catch { canSaveFloorPlans = false; log("Could not read floor plans. Existing files have been preserved.", error: true) }
        if !isDemo && !home.devices.isEmpty && cloud == nil {
            reconnecting = true
            reconnectTask = Task { [weak self] in
                guard let self else { return }
                defer { self.reconnecting = false }
                do {
                    guard let key = try SecretStore.read("govee-api-key"), !Task.isCancelled else { return }
                    await self.connectCloud(key: key)
                } catch { self.log("Reconnect in Settings to unlock your saved API key.") }
            }
        }
        // Lights can change IP between launches (updates, router restarts), so rescan every launch.
        if demoOverride == nil && folder == nil && !isDemo { startPathMonitor() }
        else { networkPathSummary = isDemo ? "Demo" : "Local" }
        if !isDemo && demoOverride == nil && !home.devices.isEmpty { fastDiscoverLAN() }
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self else { return }
                self.tickSchedules()
            }
        }
        screenSync.store = self
        screenSync.send = { [weak self] device, update in try self?.streamToLight(device, update) }
        screenSync.restore = { [weak self] device, commands in try self?.restoreToLight(device, commands) }
        screenSync.readback = { [weak self] device in await self?.refresh(device) }
        screenSync.observeSystem()
        if !canSave, let notice { log(notice, error: true) }
        if !canSaveSchedules { log("Schedule owner or failover settings could not be read and have been preserved at \(storage.folder.path). Local schedules won't run and iCloud sync is paused until they can be read.", error: true) }
        startCloudSync()
        attachScheduleSync(scheduleSync)
        if !isDemo && canSave { scheduleSync.start() }
        doorbell.attach(self)
        attachEngines()
    }

    private func startCloudSync() {
        // CloudKit traps without the entitlement, so nothing CloudKit is created
        // unless this signed build carries the Luma container (ad-hoc and simulator builds stay local).
        guard !demo, configurationSync == nil else { return }
        if useSignedCloud || syncTransport != nil {
            iCloudStatus = "Checking iCloud…"
            let sync = CloudSyncCoordinator(folder: storage.folder, transport: syncTransport ?? CloudSyncTransport(),
                snapshot: { [weak self] in try self?.syncSnapshot() ?? [:] },
                apply: { [weak self] in try self?.applySync($0) },
                status: { [weak self] message in
                    guard let self else { return }
                    self.iCloudStatus = message
                    if self.useSignedCloud && !self.cloudConnected && !self.busy && Date() >= self.cloudRetry.at {
                        Task { [weak self] in
                            guard let self, let key = try? SecretStore.read("govee-api-key"), self.retryCloudInBackground(key: key) else { return }
                            await self.connectCloud(key: key, background: true)
                        }
                    }
                })
            configurationSync = sync; sync.start()
            guard useSignedCloud else { return }
            let coordinator = ScheduleCoordinator(device: installationID, store: CloudScheduleLeaseStore(), host: self,
                                                  file: storage.folder.appending(path: "schedule-runs.json"))
            coordinator.expectedAccount = { [weak sync] in sync?.account }
            coordinator.onStatus = { [weak self, weak coordinator] in self?.scheduleStatus = coordinator?.status ?? [:] }
            scheduleCoordinator = coordinator
        } else {
            iCloudStatus = "iCloud sync needs a signed build with Luma's iCloud container."
        }
    }

    /// Connects schedule sync to this home. Tests attach one with in-memory secrets.
    func attachScheduleSync(_ sync: ScheduleSyncController) {
        if sync !== scheduleSync { scheduleSync.stop() }
        scheduleSync = sync
        sync.scenes = { [weak self] in self?.home.scenes ?? [] }
        sync.schedules = { [weak self] in self?.home.schedules ?? [] }
        sync.apply = { [weak self] scenes, schedules in
            guard let self else { return }
            self.home.scenes = scenes; self.home.schedules = schedules; self.persist()
        }
        sync.run = { [weak self] id in
            guard let self, let scene = self.home.scenes.first(where: { $0.id == id }) else { throw LumaError.message("Scheduled scene no longer exists.") }
            return try self.runScene(scene, saveRestorePoint: false)
        }
        sync.busy = { [weak self] in self?.runningSceneID != nil }
        sync.runStatus = { [weak self] id in self?.runs.first { $0.id == id }?.status }
        sync.log = { [weak self] message, error in self?.log(message, error: error) }
    }

    func log(_ message: String, error: Bool = false) {
        if !demo {
            do { try ActivityLog.append(message, isError: error, folder: storage.folder) }
            catch { notice = "Could not write the activity log: \(error.localizedDescription)" }
        }
        activity.insert(.init(message: message, isError: error), at: 0)
        if activity.count > 200 { activity.removeLast(activity.count - 200) }
        if error { notice = message }
    }
    func persist() {
        guard canSave, !demo else { return }
        telemetrySave?.cancel(); telemetrySave = nil; lightAdded = false
        // Every scene/schedule edit, from any view, becomes a shared change here.
        scheduleSync.reconcile()
        do { try storage.save(home); configurationSync?.changed() } catch { log("Could not save home: \(error.localizedDescription)", error: true) }
    }
    /// Light telemetry (power, brightness, colour, online, IP, last seen) is never synced, so status packets and
    /// readbacks only save home.json, coalesced over 300 ms, with no shared-schedule reconcile or iCloud capture.
    /// A merge that added a light changes the synced snapshot (its room), so that takes the full path.
    func persistTelemetry() {
        guard canSave, !demo else { return }
        if lightAdded { persist(); return }
        guard telemetrySave == nil else { return }
        telemetrySave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.flushTelemetry()
        }
    }
    /// Writes a pending telemetry save now: on quit, on iOS backgrounding, and before home.json is read back.
    func flushTelemetry() {
        guard let pending = telemetrySave else { return }
        pending.cancel(); telemetrySave = nil
        guard canSave, !demo else { return }
        do { try storage.save(home) } catch { log("Could not save home: \(error.localizedDescription)", error: true) }
    }
    @ObservationIgnored private var telemetrySave: Task<Void, Never>?
    /// Set when a merge appends a light; cleared by the next full save.
    @ObservationIgnored private var lightAdded = false

    @discardableResult
    func importFloorPlan(name: String, image: Data) throws -> UUID {
        guard canSaveFloorPlans else { throw LumaError.message("Existing floor plans could not be read and have been preserved.") }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.count <= 64 else { throw LumaError.message("Name the floor plan using 1–64 characters.") }
        let plan = FloorPlan(name: label)
        try floorPlanStorage.importImage(image, id: plan.id)
        do { try commitFloorPlans(floorPlans + [plan]) }
        catch { try? floorPlanStorage.removeImage(plan.id); throw error }
        return plan.id
    }

    func floorPlanImageURL(_ id: UUID) -> URL { floorPlanStorage.imageURL(id) }

    /// The UI confirms replacement and lets users reposition existing pins.
    func replaceFloorPlanImage(_ id: UUID, image: Data) throws {
        guard canSaveFloorPlans, floorPlans.contains(where: { $0.id == id }) else {
            throw LumaError.message("Floor plan is unavailable.")
        }
        // Keep positions: image replacement is a reskin of the same floor. A new
        // floor should be imported separately so existing placements stay intact.
        try floorPlanStorage.importImage(image, id: id)
        configurationSync?.changed()
    }


    func renameFloorPlan(_ id: UUID, name: String) throws {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.count <= 64 else { throw LumaError.message("Name the floor plan using 1–64 characters.") }
        var plans = floorPlans
        guard let index = plans.firstIndex(where: { $0.id == id }) else { throw LumaError.message("Floor plan not found.") }
        plans[index].name = label
        try commitFloorPlans(plans)
    }

    func placeLight(_ deviceID: String, onFloorPlan id: UUID, x: Double, y: Double) throws {
        guard devices.contains(where: { $0.id == deviceID }) else { throw LumaError.message("Light not found.") }
        let pin = try FloorPlanPin(deviceID: deviceID, x: x, y: y)
        var plans = floorPlans
        guard let index = plans.firstIndex(where: { $0.id == id }) else { throw LumaError.message("Floor plan not found.") }
        // A physical light has one location across all floors.
        for i in plans.indices { plans[i].pins.removeAll { $0.deviceID == deviceID } }
        plans[index].pins.append(pin)
        try commitFloorPlans(plans)
    }

    func removeFloorPlanPin(_ deviceID: String, from id: UUID) throws {
        var plans = floorPlans
        guard let index = plans.firstIndex(where: { $0.id == id }) else { throw LumaError.message("Floor plan not found.") }
        plans[index].pins.removeAll { $0.deviceID == deviceID }
        try commitFloorPlans(plans)
    }

    func deleteFloorPlan(_ id: UUID) throws {
        try commitFloorPlans(floorPlans.filter { $0.id != id })
        try floorPlanStorage.removeImage(id)
    }

    private func commitFloorPlans(_ plans: [FloorPlan]) throws {
        guard canSaveFloorPlans else { throw LumaError.message("Existing floor plans could not be read and have been preserved.") }
        try floorPlanStorage.save(plans)
        floorPlans = plans
        configurationSync?.changed()
    }

    /// Gate for iCloud-triggered reconnects: true when one may run now, and schedules the next.
    func retryCloudInBackground(key: String, now: Date = Date()) -> Bool {
        guard key != cloudRetry.rejectedKey, now >= cloudRetry.at else { return false }
        cloudRetry.at = now.addingTimeInterval(cloudRetry.delay); cloudRetry.delay = min(cloudRetry.delay * 2, 1800)
        return true
    }
    /// `background` retries log failures without raising the notice banner.
    func connectCloud(key: String, background: Bool = false) async {
        guard !demo, !busy else { return }
        busy = true; defer { busy = false }
        do {
            let value: String
            if key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let saved = try SecretStore.read("govee-api-key") else { throw LumaError.message("Enter your Govee API key first.") }
                value = saved
            } else { value = key.trimmingCharacters(in: .whitespacesAndNewlines) }
            let client = GoveeCloud(apiKey: value)
            Task { await client.prewarm() }
            let found = try await client.devices(priority: .interactive)
            guard !demo, !Task.isCancelled else { return }
            try SecretStore.save(value, account: "govee-api-key")
            cloud = client; cloudConnected = true; cloudRetry = (.distantPast, 30, nil)
            for device in found { merge(device) }
            persist(); log("Connected Govee cloud. Found \(found.count) lights.")
            let targets = found.compactMap { device -> (LightDevice, UInt64)? in
                if let known = home.devices.first(where: { $0.id == device.id }), known.ip != nil && known.online == true {
                    return nil
                }
                return (device, deviceRevisions[device.id, default: 0])
            }
            cloudSweepTask?.cancel()
            if !targets.isEmpty {
                cloudSweepTask = Task { [weak self] in
                    guard let self else { return }
                    await withTaskGroup(of: (String, LightDevice?, UInt64, String?).self) { group in
                        for (device, revision) in targets {
                            group.addTask {
                                do {
                                    let updated = try await client.state(for: device, priority: .background)
                                    return (device.id, updated, revision, nil)
                                } catch {
                                    return (device.id, nil, revision, error.localizedDescription)
                                }
                            }
                        }
                        for await (id, updated, revision, errorText) in group {
                            guard !Task.isCancelled else { break }
                            if let updated {
                                self.merge(updated, stateRevision: revision)
                            } else if let errorText {
                                let name = targets.first(where: { $0.0.id == id })?.0.name ?? id
                                self.log("Could not read \(name): \(errorText)")
                            }
                        }
                    }
                    self.persistTelemetry()
                }
            }
        } catch {
            // ponytail: matches GoveeCloud's HTTP 401/403 message; a typed error would mean changing LumaCore.
            if background, error.localizedDescription.contains("rejected the API key") { cloudRetry.rejectedKey = key }
            log("Cloud connection failed: \(error.localizedDescription)", error: !background)
        }
    }
    func disconnectCloud() {
        guard !demo else { return }
        cloud = nil; cloudConnected = false
        do { try SecretStore.delete("govee-api-key"); log("Cloud disconnected and API key removed.") }
        catch { log(error.localizedDescription, error: true) }
    }
    func discover() {
        if demo { refreshDemoLights(local: true) }
        else { fastDiscoverLAN() }
    }

    /// Use the normal merge path without assigning a routable address or replacing user edits.
    func refreshDemoLights(local: Bool) {
        guard demo, let lamp = home.devices.first(where: { $0.id == "demo-floor" && $0.isDemo }) else { return }
        let id = local ? "demo-lan" : "demo-cloud"
        var light = home.devices.first(where: { $0.id == id }) ?? LightDevice(
            id: id, sku: "Demo lamp", name: local ? "Window lamp" : "Reading lamp",
            capabilities: lamp.capabilities, power: true, brightness: 55, rgb: 0xFFB66A, isDemo: true)
        light.online = true
        light.lastSeen = .now
        merge(light)
        log("Demo: refreshed \(light.name) via simulated \(local ? "Wi-Fi" : "cloud") discovery.")
    }

    func fastDiscoverLAN() {
        guard !scanning else { return }
        guard !demo else { return }
        do {
            try startLAN()
            let knownIPs = home.devices.compactMap(\.lastKnownIP)
            for device in home.devices {
                if let ip = device.ip ?? device.lastKnownIP {
                    var seeded = device; seeded.ip = ip
                    lan.registerKnown(seeded)
                }
            }
            try lan.discover(knownIPs: knownIPs); scanning = true; log("Scanning home Wi-Fi for LAN-enabled Govee lights…")
            scanTask?.cancel()
            scanTask = Task { [weak self] in
                for delayMs in [150, 500] {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    guard !Task.isCancelled, let self, !self.shuttingDown else { return }
                    let retryIPs = self.home.devices.compactMap(\.lastKnownIP)
                    try? self.lan.discover(knownIPs: retryIPs)
                }
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled, let self else { return }
                self.scanning = false
                self.lanMedianRTTMs = self.lan.medianRTTMs
                self.log("LAN scan complete. \(self.devices.filter { $0.ip != nil }.count) LAN lights known.")
                for d in self.devices where d.ip != nil { try? self.lan.requestStatus(ip: d.ip!) }
            }
        } catch { scanning = false; log("LAN discovery: \(error.localizedDescription)", error: true) }
    }

    func measureLANPing() {
        guard !demo else { return }
        do {
            try startLAN()
            for device in home.devices {
                if let ip = device.ip { try? lan.requestStatus(ip: ip) }
                else if let lastIP = device.lastKnownIP { try? lan.discover(knownIPs: [lastIP]) }
            }
        } catch { log("LAN ping: \(error.localizedDescription)", error: true) }
    }
    func merge(_ packet: LightDevice, stateRevision: UInt64? = nil) {
        var incoming = packet
        // ID first: a stale light still holding a reused IP must not absorb another light's packet.
        let index = home.devices.firstIndex { $0.id.caseInsensitiveCompare(incoming.id) == .orderedSame }
            ?? incoming.ip.flatMap { ip in home.devices.firstIndex { $0.ip == ip } }
        if let index { incoming.id = home.devices[index].id }
        if let stateRevision, stateRevision != deviceRevisions[incoming.id, default: 0] { return }
        recentConfirmations = recentConfirmations.filter { $0.value.until > .now }
        // UDP status replies have no request identifier. During the brief settle
        // interval, a delayed older packet must not undo a confirmed newer edit.
        for (key, confirmation) in recentConfirmations where key.deviceID == incoming.id {
            if incoming.reportedValue(for: key.instance) != confirmation.value {
                switch key.instance {
                case "powerSwitch": incoming.power = nil
                case "brightness": incoming.brightness = nil
                case "colorRgb": incoming.rgb = nil
                case "colorTemperatureK": incoming.colorTemperature = nil
                case "dreamViewToggle": incoming.dreamView = nil
                default: break
                }
            }
        }
        if let i = index {
            var d = home.devices[i]
            if !incoming.capabilities.isEmpty { d.capabilities = mergedCapabilities(d.capabilities, incoming.capabilities); d.name = incoming.name; d.deviceType = incoming.deviceType }
            d.ip = incoming.ip ?? d.ip
            d.lastKnownIP = incoming.lastKnownIP ?? incoming.ip ?? d.lastKnownIP
            if let rtt = incoming.lanRTTMs { d.lanRTTMs = rtt }
            if !incoming.sku.isEmpty { d.sku = incoming.sku }
            if incoming.online != false {
                d.power = incoming.power ?? d.power; d.brightness = incoming.brightness ?? d.brightness
                d.rgb = incoming.rgb ?? d.rgb; d.colorTemperature = incoming.colorTemperature ?? d.colorTemperature
                d.dreamView = incoming.dreamView ?? d.dreamView
            }
            d.online = incoming.online ?? d.online; d.lastSeen = incoming.lastSeen ?? d.lastSeen
            home.devices[i] = d
        } else {
            incoming.lastKnownIP = incoming.lastKnownIP ?? incoming.ip
            home.devices.append(incoming); lightAdded = true; log("Found \(incoming.name) (\(incoming.sku)).")
        }
        if let ip = incoming.ip { for i in home.devices.indices where home.devices[i].ip == ip && home.devices[i].id != incoming.id { home.devices[i].ip = nil } }
        for (key, pending) in pendingControls where key.deviceID == incoming.id && pending.phase == .confirming {
            if incoming.online != false && incoming.reportedValue(for: key.instance) == pending.command.value {
                pendingControls.removeValue(forKey: key)
                confirmationTasks.removeValue(forKey: key)?.cancel()
                if incoming.ip != nil {
                    recentConfirmations[key] = .init(value: pending.command.value, until: .now.advanced(by: .seconds(2)))
                }
            }
        }
    }
    func refresh(_ device: LightDevice) async {
        guard !shuttingDown, !Task.isCancelled else { return }
        // Views pass display copies (custom name, pending overlay); LAN caches what it's given
        // and builds the status reply from it, so both routes use the stored copy.
        let reported = home.devices.first { $0.id == device.id } ?? device
        do {
            if reported.isDemo { log("Demo state refreshed.") }
            else if reported.ip != nil {
                try startLAN()
                try lan.requestStatus(for: reported)
            }
            else if let cloud {
                let revision = deviceRevisions[device.id, default: 0]
                let (state, values) = try await cloud.stateAndReadings(for: reported)
                readings[device.id] = values.isEmpty ? nil : (values, Date())
                merge(state, stateRevision: revision); persistTelemetry()
            }
            else { throw LumaError.message("Connect cloud or discover LAN lights to refresh state.") }
        } catch { log(error.localizedDescription, error: true) }
    }
    /// `resumeOnAccept` returns once LAN or the cloud accepted the write; readback
    /// then continues in the background. Siri and one-click scene apply use it.
    func send(_ command: CapabilityCommand, to id: String, resumeOnAccept: Bool = false) async throws {
        let operationID = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                do {
                    var operation = try prepare(command, deviceID: id, coalescible: false, operationID: operationID)
                    operation.completion = continuation
                    operation.resumeOnAccept = resumeOnAccept
                    enqueue(operation)
                } catch { continuation.resume(throwing: error) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelQueued(operationID) }
        }
        try Task.checkCancellation()
    }

    private func prepare(_ command: CapabilityCommand, deviceID: String, coalescible: Bool, operationID: UUID = UUID(), yieldEngines: Bool = true) throws -> QueuedControl {
        guard let device = home.devices.first(where: { $0.id == deviceID }) else { throw LumaError.message("Light not found.") }
        try CommandValidation.validate(command, for: device)
        // Every UI, scene, schedule and webhook write passes here. Screen Sync
        // releases the light before the write is queued, so it never fights it.
        screenSync.yield(deviceID)
        // The same write takes the light out of a running doorbell alert; it is not restored.
        doorbell.yield(deviceID)
        if yieldEngines {
            liveEffects.yield(deviceID)
            transitions.yield(deviceID)
        }
        let operation = QueuedControl(id: operationID, deviceID: deviceID, command: command, coalescible: coalescible)
        deviceRevisions[deviceID, default: 0] += 1
        if let i = home.devices.firstIndex(where: { $0.id == deviceID }) { home.devices[i].noteLook(command) }
        confirmationTasks.removeValue(forKey: operation.key)?.cancel()
        recentConfirmations.removeValue(forKey: operation.key)
        pendingControls[operation.key] = .init(id: operation.id, command: command)
        if ["colorRgb", "colorTemperatureK"].contains(command.instance) {
            let other = ControlKey(deviceID: deviceID, instance: command.instance == "colorRgb" ? "colorTemperatureK" : "colorRgb")
            pendingControls.removeValue(forKey: other)
            confirmationTasks.removeValue(forKey: other)?.cancel()
            recentConfirmations.removeValue(forKey: other)
        }
        return operation
    }

    private func enqueue(_ operation: QueuedControl) {
        // Collapse unsent UI changes to this control. Explicit scene steps retain
        // their order; an in-flight write always finishes before the next write.
        if operation.coalescible {
            commandQueues[operation.deviceID]?.removeAll { $0.coalescible && $0.key == operation.key }
        }
        commandQueues[operation.deviceID, default: []].append(operation)
        guard commandWorkers[operation.deviceID] == nil else { return }
        commandWorkers[operation.deviceID] = Task { [weak self] in
            guard let self else { return }
            defer { self.commandWorkers.removeValue(forKey: operation.deviceID) }
            while !Task.isCancelled, var queue = self.commandQueues[operation.deviceID], !queue.isEmpty {
                let next = queue.removeFirst()
                self.commandQueues[operation.deviceID] = queue
                self.inFlightControls[operation.deviceID] = next
                do {
                    try await self.transmit(next)
                    if self.resumedOnAccept.remove(next.id) == nil { next.completion?.resume() }
                } catch {
                    self.fail(next, message: error.localizedDescription)
                    if self.resumedOnAccept.remove(next.id) == nil { next.completion?.resume(throwing: error) }
                }
                self.inFlightControls.removeValue(forKey: operation.deviceID)
            }
        }
    }

    private func transmit(_ operation: QueuedControl) async throws {
        guard var device = home.devices.first(where: { $0.id == operation.deviceID }) else { throw LumaError.message("Light not found.") }
        let startedAt = ContinuousClock.now
        let command = operation.command
        let id = operation.deviceID
        if pendingControls[operation.key]?.id == operation.id { pendingControls[operation.key]?.phase = .sending }
        func accepted() {
            let elapsed = startedAt.duration(to: .now).components
            lastCommandLatencyMs = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
            guard operation.resumeOnAccept, resumedOnAccept.insert(operation.id).inserted else { return }
            operation.completion?.resume()
        }
        let lanEligible = ["powerSwitch", "brightness", "colorRgb", "colorTemperatureK"].contains(command.instance)
            && (command.instance != "colorTemperatureK" || (2000...9000).contains(command.value.number ?? 0))
        if !device.isDemo, device.ip == nil, lanEligible, let lastIP = device.lastKnownIP, (try? startLAN()) != nil {
            try? lan.discover(knownIPs: [lastIP])
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(10))
                if let refreshed = home.devices.first(where: { $0.id == id }), refreshed.ip != nil {
                    device = refreshed
                    break
                }
            }
        }
        let route: String
        var usedLAN = false
        if device.isDemo { route = "Demo" }
        else if device.ip != nil && lanEligible {
            try startLAN()
            try lan.control(device: device, command: command); route = "LAN sent; awaiting status"; usedLAN = true
            accepted()
        } else if let cloud {
            cloudInFlightCount += 1
            defer { cloudInFlightCount = max(0, cloudInFlightCount - 1) }
            try await cloud.control(device: device, command: command, priority: .control); route = "Cloud accepted"
            accepted()
            submitted(operation, cloud: cloud)
            do {
                for _ in 0..<2 {
                    guard pendingControls[operation.key]?.id == operation.id else { break }
                    // Give newer queued writes priority over confirmation reads.
                    guard commandQueues[id, default: []].isEmpty else { break }
                    let revision = deviceRevisions[id, default: 0]
                    let latest = home.devices.first { $0.id == id } ?? device
                    let read = try await cloud.state(for: latest, priority: .control)
                    merge(read, stateRevision: revision)
                    if pendingControls[operation.key] == nil { break }
                }
                persistTelemetry()
            }
            catch { log("Command accepted; state read failed for \(device.name): \(error.localizedDescription)") }
        }
        else { throw LumaError.message("Connect Govee cloud to use \(command.instance) on this light.") }
        // Only demo values are confirmed locally. Real controls keep a separate
        // requested-value overlay until telemetry confirms them or times out.
        if device.isDemo, let i = home.devices.firstIndex(where: { $0.id == id }) {
            switch command.instance {
            case "powerSwitch": home.devices[i].power = command.value.number == 1
            case "brightness": home.devices[i].brightness = command.value.number.map(Int.init)
            case "colorRgb":
                home.devices[i].rgb = command.value.number.map(Int.init)
                home.devices[i].colorTemperature = 0
            case "colorTemperatureK": home.devices[i].colorTemperature = command.value.number.map(Int.init)
            case "dreamViewToggle": home.devices[i].dreamView = command.value.number == 1
            default: break
            }
        }
        if device.isDemo {
            if pendingControls[operation.key]?.id == operation.id { pendingControls.removeValue(forKey: operation.key) }
            accepted()
        } else if usedLAN { submitted(operation) }
        log("\(device.name): \(command.instance) · \(route)")
        if let ip = device.ip { try? lan.requestStatus(ip: ip) }
    }
    /// Screen Sync's latest-only path: direct LAN datagrams with no queue,
    /// pending overlay, readback, persistence, or activity entry. Values are
    /// validated by the LAN packet encoder; demo lights only update the preview.
    func streamToLight(_ device: LightDevice, _ update: StreamUpdate) throws {
        guard !shuttingDown, !hasOrdinaryControl(for: device.id) else { return }
        guard !device.isDemo else { return }
        guard device.ip != nil else { throw LumaError.message("Screen Sync needs local (LAN) control for this light.") }
        try startLAN()
        if update.sendsColor { try lan.control(device: device, command: .rgb(update.target.rgb)) }
        if update.sendsBrightness { try lan.control(device: device, command: .brightness(update.target.brightness)) }
    }
    /// Screen Sync's restore on Stop: LAN only, never cloud.
    func restoreToLight(_ device: LightDevice, _ commands: [CapabilityCommand]) throws {
        guard !shuttingDown, !device.isDemo else { return }
        guard device.ip != nil else { throw LumaError.message("Restoring needs local (LAN) control for this light.") }
        try startLAN()
        for command in commands { try lan.control(device: device, command: command) }
    }
    func startLAN() throws {
        try lan.start(onDevice: { [weak self] incoming in self?.lanStatus(incoming) }, onError: { [weak self] message in self?.log(message, error: true) })
    }
    func lanStatus(_ incoming: LightDevice) { guard !demo else { return }; merge(incoming); lanMedianRTTMs = lan.medianRTTMs; persistTelemetry() }
    func perform(_ command: CapabilityCommand, ids: [String], yieldEngines: Bool = true) {
        for id in ids {
            do { enqueue(try prepare(command, deviceID: id, coalescible: true, yieldEngines: yieldEngines)) }
            catch { log(error.localizedDescription, error: true) }
        }
    }
    private func submitted(_ operation: QueuedControl, cloud: GoveeCloud? = nil) {
        guard pendingControls[operation.key]?.id == operation.id else { return }
        // DreamView is confirmed only on lights that have reported it; otherwise an
        // unqueryable toggle would always end in a confirmation timeout.
        let reportsDreamView = operation.command.instance == "dreamViewToggle" && home.devices.first { $0.id == operation.deviceID }?.dreamView != nil
        guard reportsDreamView || ["powerSwitch", "brightness", "colorRgb", "colorTemperatureK"].contains(operation.command.instance) else {
            pendingControls.removeValue(forKey: operation.key); return
        }
        pendingControls[operation.key]?.phase = .confirming
        confirmationTasks[operation.key]?.cancel()
        confirmationTasks[operation.key] = Task { [weak self] in
            let deadline = ContinuousClock.now.advanced(by: .seconds(30))
            // Confirmation retries yield to writes. A slow cached cloud response
            // must not hold up a newer slider release in the device's write queue.
            let delays: [Duration] = cloud == nil
                ? [.milliseconds(120), .milliseconds(350), .milliseconds(900), .seconds(2), .seconds(4)]
                : [.seconds(2), .seconds(4), .seconds(8)]
            for delay in delays {
                do { try await Task.sleep(for: delay) } catch { return }
                guard let self, self.pendingControls[operation.key]?.id == operation.id else { return }
                guard self.commandWorkers[operation.deviceID] == nil,
                      let device = self.home.devices.first(where: { $0.id == operation.deviceID }) else { continue }
                do {
                    if let cloud {
                        let revision = self.deviceRevisions[device.id, default: 0]
                        self.merge(try await cloud.state(for: device), stateRevision: revision)
                        self.persistTelemetry()
                    } else if device.ip != nil { try self.lan.requestStatus(for: device) }
                } catch is CancellationError { return }
                catch { self.log("State confirmation unavailable: \(error.localizedDescription)") }
            }
            do { if deadline > .now { try await ContinuousClock().sleep(until: deadline) } } catch { return }
            guard let self, self.pendingControls[operation.key]?.id == operation.id else { return }
            self.fail(operation, message: "Could not confirm \(operation.command.instance) for this light. Showing its last reported state; use Refresh to check it.")
        }
    }
    private func cancelQueued(_ id: UUID) {
        for deviceID in Array(commandQueues.keys) {
            guard let i = commandQueues[deviceID]?.firstIndex(where: { $0.id == id }),
                  let operation = commandQueues[deviceID]?.remove(at: i) else { continue }
            if pendingControls[operation.key]?.id == id {
                pendingControls.removeValue(forKey: operation.key)
                confirmationTasks.removeValue(forKey: operation.key)?.cancel()
                // A cancelled queued step no longer supersedes an earlier write
                // which is already in flight for the same control.
                if let previous = inFlightControls[deviceID], previous.key == operation.key {
                    pendingControls[previous.key] = .init(id: previous.id, command: previous.command)
                    submitted(previous, cloud: home.devices.first(where: { $0.id == deviceID })?.ip == nil ? cloud : nil)
                }
            }
            operation.completion?.resume(throwing: CancellationError())
            return
        }
    }
    private func stopCommands() {
        for queue in commandQueues.values { for operation in queue { operation.completion?.resume(throwing: CancellationError()) } }
        commandQueues.removeAll()
        for worker in commandWorkers.values { worker.cancel() }
        for task in confirmationTasks.values { task.cancel() }
        confirmationTasks.removeAll()
        pendingControls.removeAll()
        recentConfirmations.removeAll()
    }
    private func fail(_ operation: QueuedControl, message: String) {
        if pendingControls[operation.key]?.id == operation.id {
            pendingControls.removeValue(forKey: operation.key)
            confirmationTasks.removeValue(forKey: operation.key)?.cancel()
            log(message, error: true)
        } else { log(message) }
    }
    /// Empty, or the light's own name, clears the custom name.
    func rename(_ name: String, id: String) {
        guard let i = home.devices.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
        home.devices[i].customName = trimmed.isEmpty || trimmed == home.devices[i].name ? nil : trimmed
        persist()
    }
    func assignRoom(_ room: String, id: String) {
        guard let i = home.devices.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = room.trimmingCharacters(in: .whitespacesAndNewlines)
        home.devices[i].room = trimmed.isEmpty ? "Unassigned" : trimmed
        persist()
    }
    // MARK: Govee Home account

    static let accountTokenKey = "govee-home-token"
    private static let accountExpiryKey = "govee-home-token-expires"
    private static let accountClientKey = "govee-home-client-id"
    /// Tests swap in a stub session.
    var accountSession: URLSession = .shared

    private func account() throws -> GoveeAccount {
        // One stable client ID: a new one per sign-in makes Govee email a code every time.
        let id = try SecretStore.read(Self.accountClientKey) ?? {
            let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
            try SecretStore.save(id, account: Self.accountClientKey); return id
        }()
        return GoveeAccount(clientID: id, session: accountSession)
    }

    /// Returns false when Govee emailed a code and wants sign-in repeated with it.
    /// The password and code are never stored or logged.
    func signInToGoveeHome(email: String, password: String, code: String?) async throws -> Bool {
        guard !demo else { throw LumaError.message("Leave the demo to sign in to Govee Home.") }
        switch try await account().login(email: email.trimmingCharacters(in: .whitespacesAndNewlines), password: password, code: code) {
        case .needsCode: return false
        case .signedIn(let session):
            try SecretStore.save(session.token, account: Self.accountTokenKey)
            if let expires = session.expires { try SecretStore.save(String(expires.timeIntervalSince1970), account: Self.accountExpiryKey) }
            else { try SecretStore.delete(Self.accountExpiryKey) }
            accountSignedIn = true
            log("Signed in to Govee Home.")
            return true
        }
    }

    /// Reads the device list and returns a preview. Never changes the home by itself.
    func previewGoveeHomeImport() async throws -> GoveeHomeImport.Plan {
        if demo {
            let data = Data(#"""
            {"devices":[
                {"device":"demo-desk","sku":"Demo light bars","groupId":1,"deviceName":"Desk lights"},
                {"device":"demo-tv","sku":"Demo TV backlight","groupId":2,"deviceName":"TV backlight"},
                {"device":"demo-cloud","sku":"Demo lamp","groupId":1,"deviceName":"Reading lamp"},
                {"device":"demo-lan","sku":"Demo lamp","groupId":2,"deviceName":"Window lamp"}
            ],"groups":[{"groupId":1,"groupName":"Study"},{"groupId":2,"groupName":"Living room"}]}
            """#.utf8)
            var plan = try previewImport(data)
            plan.groups = accountGroups
            plan.automations = accountAutomations
            return plan
        }
        guard let token = try SecretStore.read(Self.accountTokenKey) else { accountSignedIn = false; throw GoveeAccount.SessionExpired() }
        if let expires = try SecretStore.read(Self.accountExpiryKey).flatMap(Double.init), Date(timeIntervalSince1970: expires) < .now {
            signOutOfGoveeHome(); throw GoveeAccount.SessionExpired()
        }
        do {
            let account = try account()
            var plan = try previewImport(try await account.deviceList(token: token))
            // Groups and automations are extras: a failure there keeps the room import.
            do { plan.groups = try GoveeHomeImport.parseGroups(try await account.groups(token: token)) }
            catch let error as GoveeAccount.SessionExpired { throw error } catch { plan.unavailable.append("DreamView groups") }
            do { plan.automations = try GoveeHomeImport.parseAutomations(try await account.automations(token: token)) }
            catch let error as GoveeAccount.SessionExpired { throw error } catch { plan.unavailable.append("automations") }
            accountGroups = plan.groups; accountAutomations = plan.automations; persist()
            return plan
        } catch let error as GoveeAccount.SessionExpired { signOutOfGoveeHome(); throw error }
    }

    /// Refreshes only the DreamView/control groups, for the DreamView card.
    func refreshAccountGroups() async throws {
        guard !demo else { return }
        guard let token = try SecretStore.read(Self.accountTokenKey) else { accountSignedIn = false; throw GoveeAccount.SessionExpired() }
        do { accountGroups = try GoveeHomeImport.parseGroups(await account().groups(token: token)); persist() }
        catch let error as GoveeAccount.SessionExpired { signOutOfGoveeHome(); throw error }
    }

    /// The account's DreamView group whose main light is this one, if imported.
    func dreamViewGroup(for controllerID: String) -> GoveeHomeImport.HomeGroup? {
        accountGroups.first { $0.isDreamView && $0.mainDevice?.caseInsensitiveCompare(controllerID) == .orderedSame }
    }

    var scheduleConflicts: [GoveeHomeImport.Conflict] {
        GoveeHomeImport.conflicts(accountAutomations, schedules: home.schedules, scenes: home.scenes, devices: home.devices)
    }

    func previewImport(_ data: Data) throws -> GoveeHomeImport.Plan {
        let plan = GoveeHomeImport.plan(try GoveeHomeImport.parse(data), devices: home.devices)
        accountEntries = plan.matched
        return plan
    }

    func signOutOfGoveeHome() {
        guard !demo else { return }
        do {
            try SecretStore.delete(Self.accountTokenKey); try SecretStore.delete(Self.accountExpiryKey)
            accountSignedIn = false; accountEntries = [:]; accountGroups = []; accountAutomations = []; persist()
            log("Signed out of Govee Home.")
        } catch { log(error.localizedDescription, error: true) }
    }

    func dreamViewDraft(for controllerID: String) -> DreamViewDraft { home.dreamViewDrafts?[controllerID] ?? DreamViewDraft() }
    func saveDreamViewDraft(_ draft: DreamViewDraft, for controllerID: String) {
        var drafts = home.dreamViewDrafts ?? [:]
        drafts[controllerID] = draft.members.isEmpty ? nil : draft
        home.dreamViewDrafts = drafts.isEmpty ? nil : drafts
        persist()
    }

    /// Applies the rows a person kept selected in the Govee Home import preview.
    func applyRoomImport(_ changes: [GoveeHomeImport.RoomChange]) {
        var applied = 0
        for change in changes {
            guard let i = home.devices.firstIndex(where: { $0.id == change.deviceID }) else { continue }
            home.devices[i].room = change.goveeRoom; applied += 1
        }
        guard applied > 0 else { return }
        persist(); log("Imported Govee Home rooms for \(applied) light\(applied == 1 ? "" : "s").")
    }
    func saveScene(_ scene: LightScene) throws {
        try CommandValidation.validateScene(scene, devices: devices)
        if let i = home.scenes.firstIndex(where: { $0.id == scene.id }) { home.scenes[i] = scene }
        else { home.scenes.append(scene) }
        persist(); log("Saved scene: \(scene.name).")
    }
    /// A scene file never replaces an existing scene: a clashing ID gets a fresh one.
    func importScene(_ scene: LightScene) throws {
        var scene = scene
        if home.scenes.contains(where: { $0.id == scene.id }) { scene.id = UUID() }
        try saveScene(scene)
    }
    func captureScene(name: String, ids: [String]) throws {
        try saveScene(.init(name: name, steps: snapshotSteps(ids)))
    }
    /// Steps that put lights back to their last known state. Unknown power is skipped.
    func snapshotSteps(_ ids: some Collection<String>) -> [SceneStep] {
        var steps: [SceneStep] = []
        for device in home.devices where ids.contains(device.id) {
            if let power = device.power { steps.append(.init(deviceID: device.id, command: .power(power))) }
            if device.power == false { continue }
            if let b = device.brightness, b > 0, device.supports("brightness") { steps.append(.init(deviceID: device.id, command: .brightness(b))) }
            if let k = device.colorTemperature, k > 0, device.supports("colorTemperatureK") { steps.append(.init(deviceID: device.id, command: .kelvin(k))) }
            else if let rgb = device.rgb, device.supports("colorRgb") { steps.append(.init(deviceID: device.id, command: .rgb(rgb))) }
        }
        return steps
    }
    @discardableResult func runScene(_ scene: LightScene, saveRestorePoint: Bool = true) throws -> UUID {
        guard runningSceneID == nil else { throw LumaError.message("A scene is already running. Stop it before starting another.") }
        try CommandValidation.validateScene(scene, devices: devices)
        if saveRestorePoint {
            // Taken before any step is sent. Non-light steps (DreamView, effects) aren't undone.
            let steps = snapshotSteps(Set(scene.steps.map(\.deviceID)))
            restorePoint = steps.isEmpty ? nil : LightScene(name: "Before \(scene.name)", symbol: "arrow.uturn.backward", steps: steps)
        }
        let runID = UUID()
        runs.insert(.init(id: runID, sceneID: scene.id, name: scene.name, status: "running", startedAt: Date()), at: 0)
        if runs.count > 100 { runs.removeLast(runs.count - 100) }
        runningSceneID = scene.id; log("Running scene: \(scene.name).")
        sceneTask = Task { [weak self] in
            guard let self else { return }
            defer { self.runningSceneID = nil; self.sceneTask = nil }
            do {
                var deviceOrder: [String] = []
                var stepsByDevice: [String: [SceneStep]] = [:]
                for step in scene.steps {
                    if stepsByDevice[step.deviceID] == nil { deviceOrder.append(step.deviceID) }
                    stepsByDevice[step.deviceID, default: []].append(step)
                }
                let tasks: [Task<Void, any Error>] = deviceOrder.map { deviceID in
                    let steps = stepsByDevice[deviceID] ?? []
                    return Task {
                        for step in steps {
                            try Task.checkCancellation()
                            if step.delayMilliseconds > 0 { try await Task.sleep(for: .milliseconds(step.delayMilliseconds)) }
                            try await self.send(step.command, to: step.deviceID)
                        }
                    }
                }
                try await withTaskCancellationHandler {
                    for task in tasks { try await task.value }
                } onCancel: {
                    for task in tasks { task.cancel() }
                }
                self.log("Scene finished: \(scene.name).")
                self.finishRun(runID, status: "completed")
            } catch is CancellationError { self.log("Scene stopped: \(scene.name)."); self.finishRun(runID, status: "cancelled") }
            catch { self.log("Scene stopped: \(error.localizedDescription)", error: true); self.finishRun(runID, status: "failed", error: error.localizedDescription) }
        }
        return runID
    }
    func finishRun(_ id: UUID, status: String, error: String? = nil) {
        if let i = runs.firstIndex(where: { $0.id == id }) { runs[i].status = status; runs[i].finishedAt = Date(); runs[i].error = error }
    }
    func stopScene() { sceneTask?.cancel(); scheduleCoordinator?.cancel() }
    /// Sends the lights back to how they were before the last scene ran. One level: restoring doesn't save a new point.
    func restoreBeforeScene() throws {
        guard let point = restorePoint else { return }
        try runScene(point, saveRestorePoint: false)
        restorePoint = nil
    }

    /// Room white: each light gets the temperature clamped to its own advertised range.
    func performWhite(_ kelvin: Int, ids: [String], yieldEngines: Bool = true) {
        for device in home.devices where ids.contains(device.id) && device.supports("colorTemperatureK") {
            perform(.kelvin(Self.clampedKelvin(kelvin, for: device)), ids: [device.id], yieldEngines: yieldEngines)
        }
    }

    // MARK: Backup

    /// Scenes, schedules, names, rooms, and DreamView drafts. No keys, tokens, IPs, or webhook settings.
    func backup() -> HomeBackup {
        HomeBackup(exportedAt: Date(), scenes: home.scenes, schedules: home.schedules,
                   lights: home.devices.filter { !$0.isDemo }.map { .init(id: $0.id, sku: $0.sku, customName: $0.customName, room: $0.room) },
                   dreamViewDrafts: home.dreamViewDrafts)
    }

    /// Replaces scenes, schedules, and drafts; applies names and rooms only to lights Luma
    /// already knows (same ID and model). The current home is saved beside home.json first.
    @discardableResult func restore(_ backup: HomeBackup) throws -> HomeBackup.Result {
        guard backup.format == HomeBackup.formatName, backup.version <= HomeBackup.currentVersion else {
            throw LumaError.message("That isn't a Luma home backup this version can read.")
        }
        guard runningSceneID == nil else { throw LumaError.message("Stop the running scene before restoring.") }
        if !demo { try scheduleSync.assertMayReplaceAll() }
        if !demo { try storage.saveCopy(home, named: "home-before-restore.json") }
        var result = HomeBackup.Result()
        for label in backup.lights {
            guard let i = home.devices.firstIndex(where: { $0.id == label.id && $0.sku.caseInsensitiveCompare(label.sku) == .orderedSame }) else { result.lightsNotFound += 1; continue }
            home.devices[i].customName = label.customName; home.devices[i].room = label.room; result.lightsUpdated += 1
        }
        let sceneIDs = Set(backup.scenes.map(\.id))
        home.scenes = backup.scenes
        home.schedules = backup.schedules.filter { sceneIDs.contains($0.sceneID) }
        let known = Set(home.devices.map(\.id))
        home.dreamViewDrafts = backup.dreamViewDrafts?.filter { known.contains($0.key) }
        result.scenes = home.scenes.count; result.schedules = home.schedules.count
        result.scenesWithMissingLights = home.scenes.filter { $0.steps.contains { !known.contains($0.deviceID) } }.count
        persist(); log("Restored backup: \(result.scenes) scenes, \(result.schedules) schedules, \(result.lightsUpdated) lights.")
        return result
    }
    func loadDeviceScenes(_ device: LightDevice, diy: Bool) async {
        guard cloud != nil else { log("Connect Govee cloud to load device effects.", error: true); return }
        do { try await fetchScenes(device, diy: diy); persist(); log("Loaded \(diy ? "DIY" : "dynamic") effects for \(device.name).") }
        catch { log(error.localizedDescription, error: true) }
    }
    private func fetchScenes(_ device: LightDevice, diy: Bool) async throws {
        guard let cloud else { return }
        let caps = try await cloud.scenes(for: device, diy: diy)
        if let i = home.devices.firstIndex(where: { $0.id == device.id }) {
            // The DIY endpoint is the whole DIY list: replace it so a DIY scene deleted
            // in Govee Home disappears instead of lingering as an option Govee rejects.
            // Built-in lists still merge: the device list and scene endpoint each carry part.
            if diy { home.devices[i].capabilities.removeAll { cap in caps.contains { $0.id == cap.id } } }
            home.devices[i].capabilities = mergedCapabilities(home.devices[i].capabilities, caps)
        }
    }

    /// Lights whose model advertises Govee's built-in scenes (`lightScene`) or DIY scenes.
    var sceneCapableLights: [LightDevice] { home.devices.filter { !$0.isDemo && ($0.supports("lightScene") || $0.supports("diyScene")) } }
    /// Built-in plus DIY scene options already downloaded, across all lights.
    var loadedSceneCount: Int {
        home.devices.reduce(0) { total, device in
            total + device.capabilities.filter { ["lightScene", "diyScene"].contains($0.instance) }.reduce(0) { $0 + ($1.parameters?["options"]?.array?.count ?? 0) }
        }
    }
    var sceneLoadProgress: (done: Int, total: Int)?

    /// Downloads every light's built-in and DIY scene lists, one light at a time so a
    /// large home stays under Govee's per-minute limit. A failing light is skipped.
    func loadAllDeviceScenes(spacing: Duration = .milliseconds(700)) async {
        guard cloud != nil, sceneLoadProgress == nil else { return }
        let lights = sceneCapableLights
        sceneLoadProgress = (0, lights.count)
        var failed: [String] = []
        for (index, device) in lights.enumerated() {
            do {
                if device.supports("lightScene") { try await fetchScenes(device, diy: false); try await Task.sleep(for: spacing) }
                if device.supports("diyScene") { try await fetchScenes(device, diy: true); try await Task.sleep(for: spacing) }
            } catch is CancellationError { break }
            catch { failed.append(device.customName ?? device.name) }
            sceneLoadProgress = (index + 1, lights.count)
        }
        sceneLoadProgress = nil
        persist()
        let skipped = failed.isEmpty ? "." : ". Couldn't load: \(failed.joined(separator: ", "))."
        log("Loaded Govee scenes for \(lights.count - failed.count) of \(lights.count) lights" + skipped, error: !failed.isEmpty)
    }
    func tickSchedules(now: Date = Date()) {
        // Advanced even while shared sync runs schedules, so turning it off doesn't report a backlog as missed.
        let previous = lastScheduleTick; lastScheduleTick = now
        // Shared schedules run only on the selected computer; a paired device never runs them.
        if scheduleSync.tick(now) { queuedSchedules.removeAll(); return }
        // Coordinated schedules never run on the legacy path, even offline. Unreadable ownership runs nothing.
        // Every minute since the last tick, so a 7:00 run is seen after waking at 7:01 (sleep, App Nap).
        var due: [(index: Int, occ: ScheduleSync.Occurrence)] = []
        for i in home.schedules.indices where isLegacyHere(home.schedules[i]) {
            for occ in ScheduleSync.occurrences(.init(home.schedules[i]), lastTick: previous, now: now) where !occ.paused && home.schedules[i].lastRunMinute != occ.key { due.append((i, occ)) }
        }
        for (i, occ) in due.sorted(by: { ($0.occ.at, $0.index) < ($1.occ.at, $1.index) }) {
            home.schedules[i].lastRunMinute = occ.key
            persist()
            if occ.late > ScheduleSync.runGrace { log("Missed a schedule: Luma was asleep or closed until \(Int(occ.late / 60)) min after the scheduled time.", error: true); continue }
            queuedSchedules.append((home.schedules[i].id, occ.key, occ.at))
        }
        runQueuedSchedules(now: now)
        tickCoordinated()
    }
    /// Starts queued legacy runs in due order once no scene is running. Each must still exist, be enabled, run here
    /// and be unpaused; one that couldn't start within the grace is logged missed and dropped.
    /// ponytail: drained on the 15 s tick, so a queued run starts up to 15 s after the scene ahead of it ends,
    /// and one freed in the last 15 s of the grace is reported missed; draining on scene end would close that.
    private func runQueuedSchedules(now: Date) {
        while let next = queuedSchedules.first {
            guard let schedule = home.schedules.first(where: { $0.id == next.id }), schedule.enabled, isLegacyHere(schedule),
                  schedule.lastRunMinute == next.key, !(schedule.pausedUntil.map { $0 > next.at } ?? false) else { queuedSchedules.removeFirst(); continue }
            let late = now.timeIntervalSince(next.at)
            if late > ScheduleSync.runGrace {
                queuedSchedules.removeFirst()
                log("Missed a schedule: another scene was still running \(Int(late / 60)) min after the scheduled time.", error: true); continue
            }
            guard runningSceneID == nil else { return }
            queuedSchedules.removeFirst()
            guard let scene = home.scenes.first(where: { $0.id == schedule.sceneID }) else { log("Scheduled scene no longer exists.", error: true); continue }
            do { try runScene(scene, saveRestorePoint: false) } catch { log("Schedule skipped: \(error.localizedDescription)", error: true) }
        }
    }
    private func isLegacyHere(_ schedule: SceneSchedule) -> Bool {
        canSaveSchedules && coordinations[schedule.id] == nil && (scheduleOwners[schedule.id] == nil || scheduleOwners[schedule.id] == installationID)
    }
    func startWebhooks() {
        do {
            if webhookToken.isEmpty {
                if demo { webhookToken = try SecretStore.token() }
                else if let saved = try SecretStore.read("webhook-token") { webhookToken = saved }
                else { webhookToken = try SecretStore.token(); try SecretStore.save(webhookToken, account: "webhook-token") }
            }
            // HTTPS only, on loopback and LAN alike; there is no plain-HTTP fallback.
            let tls = try WebhookTLS.load(demo: demo, extraNames: home.allowLAN ? LocalCertificate.lanNames() : [])
            webhookCertificate = (tls.fingerprint, tls.spkiPin ?? "", tls.pem)
            try server.start(port: home.webhookPort, allowLAN: home.allowLAN, token: webhookToken, identity: tls.identity, handler: { [weak self] request in
                guard let self else { return WebhookResponse(status: 503, json: .object(["error": .string("App shutting down")])) }
                return await self.handle(request)
            }, onState: { [weak self] state in
                self?.webhookStatus = state
                let lower = state.lowercased()
                self?.webhookRunning = lower.contains("ready") || lower.contains("listening") || lower.contains("running")
            })
            persist(); log("Webhook listener starting on port \(home.webhookPort).")
        } catch { webhookRunning = false; log("Webhooks: \(error.localizedDescription)", error: true) }
    }
    func stopWebhooks() {
        server.stop(); webhookRunning = false; webhookStatus = "Stopped"; log("Webhook listener stopped.")
        if demo && webhookCertificate != nil { try? WebhookTLS.delete(demo: true); webhookCertificate = nil }
    }
    func rotateToken() {
        stopWebhooks()
        do {
            webhookToken = try SecretStore.token()
            if !demo { try SecretStore.save(webhookToken, account: "webhook-token") }
            log("Webhook token rotated. Update your callers.")
        } catch { log(error.localizedDescription, error: true) }
    }
    func handle(_ request: WebhookRequest) async -> WebhookResponse {
        let path = request.path.split(separator: "?")[0].split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
        do {
            if let response = doorbell.handle(request, path: path) { return response }
            if request.method == "GET", path == ["health"] { return .init(status: 200, json: .object(["status": .string("ok"), "demo": .bool(demo)])) }
            if request.method == "GET", path == ["v1", "devices"] { return .init(status: 200, body: try JSONEncoder.pretty.encode(home.devices)) }
            if request.method == "GET", path == ["v1", "scenes"] { return .init(status: 200, body: try JSONEncoder.pretty.encode(home.scenes)) }
            if request.method == "GET", path == ["v1", "runs"] { return .init(status: 200, body: try JSONEncoder.pretty.encode(runs)) }
            if request.method == "GET", path.count == 3, path[0...1] == ["v1", "runs"], let id = UUID(uuidString: path[2]), let run = runs.first(where: { $0.id == id }) { return .init(status: 200, body: try JSONEncoder.pretty.encode(run)) }
            if request.method == "POST", path.count == 4, path[0...1] == ["v1", "scenes"], path[3] == "run" {
                guard let id = UUID(uuidString: path[2]), let scene = home.scenes.first(where: { $0.id == id }) else { return .init(status: 404, json: .object(["error": .string("Scene not found")])) }
                return accepted(try runScene(scene, saveRestorePoint: false))
            }
            if request.method == "POST", path.count == 4, path[0...1] == ["v1", "devices"], path[3] == "commands" {
                let command = try JSONDecoder().decode(CapabilityCommand.self, from: request.body)
                return accepted(try runScene(.init(name: "Webhook command", steps: [.init(deviceID: path[2], command: command)]), saveRestorePoint: false))
            }
            if request.method == "POST", path == ["v1", "actions"] {
                let action = try JSONDecoder().decode(AutomationAction.self, from: request.body)
                let ids = try action.deviceIDs(in: devices)
                let commands = try action.commands()
                // Validate the entire action before sending any commands.
                for id in ids {
                    guard let device = devices.first(where: { $0.id == id }) else { continue }
                    for command in commands { try CommandValidation.validate(command, for: device) }
                }
                let steps = ids.flatMap { id in commands.map { SceneStep(deviceID: id, command: $0) } }
                return accepted(try runScene(.init(name: "Webhook action", steps: steps), saveRestorePoint: false))
            }
            return .init(status: 404, json: .object(["error": .string("Route not found")]))
        } catch {
            log("Webhook failed: \(error.localizedDescription)", error: true)
            return .init(status: 400, json: .object(["error": .string(error.localizedDescription), "note": .string("An earlier command in a multi-light action may already have been submitted.")]))
        }
    }
    func accepted(_ runID: UUID) -> WebhookResponse {
        .init(status: 202, json: .object(["accepted": .bool(true), "runID": .string(runID.uuidString), "statusURL": .string("/v1/runs/\(runID.uuidString)"), "note": .string("Commands run asynchronously. Completed means submitted, not hardware-confirmed.")]))
    }
    func shutdown() {
        flushTelemetry()
        liveEffects.shutdown(); circadian.shutdown(); transitions.shutdown()
        stopPathMonitor(); cloudSweepTask?.cancel()
        screenSync.shutdown(); doorbell.shutdown(); configurationSync?.stop(); scheduleCoordinator?.cancel(); shuttingDown = true; scheduleSync.stop(); server.stop()
        if demo && webhookCertificate != nil { try? WebhookTLS.delete(demo: true) }
        lan.stop(); timerTask?.cancel(); sceneTask?.cancel(); scanTask?.cancel(); reconnectTask?.cancel(); stopCommands()
    }
    func loadDemo() {
        reconnectTask?.cancel(); cloudSweepTask?.cancel(); scanTask?.cancel()
        scanning = false
        lan.stop()
        accountEntries = [:]
        home = SavedHome()
        liveEffects.stop(); transitions.shutdown(); circadian.configure(enabled: false)
        configurationSync?.stop(); configurationSync = nil
        scheduleCoordinator?.cancel(); scheduleCoordinator = nil
        scheduleStatus = [:]
        // Explore Demo can enter from a real home with a chosen or running
        // capture. Detach first so demo content and tuning remain isolated.
        screenSync.usePreferences(nil)
        let caps = [Capability(type: "devices.capabilities.on_off", instance: "powerSwitch"), Capability(type: "devices.capabilities.range", instance: "brightness"), Capability(type: "devices.capabilities.color_setting", instance: "colorRgb"), Capability(type: "devices.capabilities.color_setting", instance: "colorTemperatureK")]
        // Govee's documented segment schema, so the demo strip shows the segment painter and a gradient.
        let demoSegments = Capability(type: "devices.capabilities.segment_color_setting", instance: "segmentedColorRgb", parameters: .object([
            "dataType": .string("STRUCT"), "fields": .array([
                .object(["fieldName": .string("segment"), "dataType": .string("Array"), "elementType": .string("INTEGER"), "required": .bool(true),
                         "size": .object(["min": .number(1), "max": .number(15)]), "elementRange": .object(["min": .number(0), "max": .number(14)])]),
                .object(["fieldName": .string("rgb"), "dataType": .string("INTEGER"), "required": .bool(true), "range": .object(["min": .number(0), "max": .number(16777215)])])])]))
        home.devices = [
            .init(id: "demo-floor", sku: "Demo lamp", name: "Corner glow", room: "Living room", capabilities: caps, power: true, brightness: 65, rgb: 0xFFB66A, online: true, isDemo: true),
            .init(id: "demo-strip", sku: "Demo strip", name: "Behind the sofa", room: "Living room", capabilities: caps + [demoSegments], power: true, brightness: 42, rgb: 0xCA8BFF, online: true, isDemo: true),
            .init(id: "demo-desk", sku: "Demo light bars", name: "Desk lights", room: "Office", capabilities: caps, power: true, brightness: 80, rgb: 0x89CBD2, online: true, isDemo: true),
            .init(id: "demo-bed", sku: "Demo bulb", name: "Bedside", room: "Bedroom", capabilities: caps, power: false, brightness: 25, rgb: 0xFFC58B, online: true, isDemo: true),
            // Documented cloud toggle shape, so the DreamView card can be explored without a TV.
            .init(id: "demo-tv", sku: "Demo TV backlight", name: "TV backlight", room: "Living room",
                  capabilities: caps + [Capability(type: "devices.capabilities.toggle", instance: DreamView.instance, parameters: .object(["dataType": .string("ENUM"), "options": .array([.object(["name": .string("on"), "value": .number(1)]), .object(["name": .string("off"), "value": .number(0)])])]))],
                  power: true, brightness: 70, rgb: 0x7FA8FF, online: true, isDemo: true, dreamView: false)
        ]
        // Sample Govee scene lists in the documented shape, so the scene browser and
        // Siri's Govee scene action can be tried without an account.
        func sceneList(_ instance: String, _ names: [String], base: Int) -> Capability {
            Capability(type: "devices.capabilities.dynamic_scene", instance: instance, parameters: .object(["dataType": .string("ENUM"), "options": .array(names.enumerated().map { i, name in
                .object(["name": .string(name), "value": instance == "lightScene" ? .object(["id": .number(Double(base + i)), "paramId": .number(Double(base + 100 + i))]) : .number(Double(base + i))])
            })]))
        }
        let builtIn = ["Sunrise", "Sunset", "Aurora", "Candlelight", "Ocean", "Forest", "Fireplace", "Rainbow", "Starry Sky", "Reading", "Movie", "Romantic"]
        for id in ["demo-floor", "demo-strip", "demo-bed"] {
            guard let i = home.devices.firstIndex(where: { $0.id == id }) else { continue }
            home.devices[i].capabilities.append(sceneList("lightScene", id == "demo-bed" ? Array(builtIn.prefix(6)) : builtIn, base: 1000))
        }
        if let i = home.devices.firstIndex(where: { $0.id == "demo-strip" }) {
            home.devices[i].capabilities.append(sceneList("diyScene", ["Party Pulse", "Slow Fade"], base: 5000))
            home.devices[i].palette = [0xFF5E62, 0xFF5E62, 0xFF7A6B, 0xFF9966, 0xFFB36B, 0xE98AA8, 0xCA8BFF, 0xB07CFF, 0x9A6BFF, 0x8A5CF6, 0x6F7CF7, 0x559CF6, 0x3FA9F5, 0x3FC4E8, 0x3FD9D9]
        }
        home.scenes = [LightScene(name: "Evening unwind", symbol: "moon.stars", steps: home.devices.prefix(2).flatMap { [.init(deviceID: $0.id, command: .power(true)), .init(deviceID: $0.id, command: .brightness(35)), .init(deviceID: $0.id, command: .rgb(0xFFAE64))] }), LightScene(name: "Focus time", symbol: "sun.max", steps: [.init(deviceID: "demo-desk", command: .power(true)), .init(deviceID: "demo-desk", command: .kelvin(4500))])]
        // Sample Govee Home data, as a signed-in import would show it.
        accountGroups = [.init(id: 1, name: "Living Room Dream View", enabled: true, reportedLightCount: 3, mainDevice: "demo-tv", mainSKU: "Demo TV backlight", isDreamView: true)]
        accountAutomations = [.init(id: 1, name: "Good Morning", enabled: true, times: [.init(hour: 7, minute: 0)], repeatDays: Array(1...7),
                                    targets: [.init(sku: "Demo light bars", name: "Desk lights", isDreamView: false)])]
        log("Demo home loaded. These are sample lights; no real devices are controlled.")
        doorbell.attach(self)
        attachEngines()
    }
    func leaveDemo() {
        liveEffects.stop(); transitions.shutdown(); circadian.configure(enabled: false)
        flushTelemetry(); screenSync.usePreferences(screenSyncDefaults); stopWebhooks(); stopScene(); stopCommands(); webhookToken = ""; demo = false
        restorePoint = nil
        accountEntries = [:]
        home = SavedHome()
        do { home = try storage.load(); for i in home.devices.indices { home.devices[i].ip = nil; home.devices[i].online = nil } }
        catch { canSave = false; log("Saved home could not be loaded. Your file was preserved.", error: true) }
        accountGroups = home.goveeHomeGroups ?? []; accountAutomations = home.goveeHomeAutomations ?? []
        // Never project sample floor plans or schedule ownership into the real ledger.
        floorPlans = []
        do { floorPlans = try floorPlanStorage.load(); canSaveFloorPlans = true }
        catch { canSaveFloorPlans = false; log("Could not read floor plans. Existing files have been preserved.", error: true) }
        do {
            scheduleOwners = try Self.readIfPresent([UUID: String].self, storage.folder.appending(path: "schedule-owners.json")) ?? [:]
            coordinations = try Self.readIfPresent([UUID: ScheduleCoordination].self, storage.folder.appending(path: "schedule-coordination.json")) ?? [:]
            canSaveSchedules = true
        } catch { canSaveSchedules = false }
        startCloudSync()
        log("Demo closed. Connect your Govee account or discover LAN lights.")
        doorbell.attach(self)
        attachEngines()
    }
}

func mergedCapabilities(_ existing: [Capability], _ incoming: [Capability]) -> [Capability] {
    var result = existing
    for capability in incoming {
        guard let i = result.firstIndex(where: { $0.id == capability.id }) else { result.append(capability); continue }
        if let oldOptions = result[i].parameters?["options"]?.array, let newOptions = capability.parameters?["options"]?.array, case .object(var parameters) = capability.parameters {
            var options = newOptions
            for option in oldOptions where !options.contains(where: { $0["value"] == option["value"] }) { options.append(option) }
            parameters["options"] = .array(options)
            var merged = capability; merged.parameters = .object(parameters); result[i] = merged
        } else { result[i] = capability }
    }
    return result
}

private struct SyncedPin: Codable {
    let floor: UUID
    let pin: FloorPlanPin
}

extension HomeStore {
    func refreshICloud() {
        guard !demo else { return }
        Task { [weak self] in await self?.configurationSync?.exchange() }
    }

    /// Nil when the file doesn't exist; throws when it exists but can't be read or decoded.
    static func readIfPresent<T: Decodable>(_ type: T.Type, _ file: URL) throws -> T? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        return try JSONDecoder().decode(type, from: Data(contentsOf: file))
    }

    /// Replaces entries in place by ID, removes tombstones (nil), and appends new entries sorted by ID,
    /// so iCloud's unordered records never reorder the list or order it differently per device.
    static func upsert<T: Identifiable>(_ items: inout [T], _ changes: [(T.ID, T?)]) where T.ID == UUID {
        var added: [T] = []
        for (id, value) in changes {
            guard let value else { items.removeAll { $0.id == id }; continue }
            if let i = items.firstIndex(where: { $0.id == id }) { items[i] = value } else { added.append(value) }
        }
        items += added.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    func syncSnapshot() throws -> [String: Data] {
        // An unreadable home, floor plan list or schedule sidecar would look like deletions to the
        // coordinator and be uploaded as tombstones, so sync pauses instead.
        guard canSave, canSaveFloorPlans, canSaveSchedules else { throw LumaError.message("Saved settings could not be read; iCloud sync is paused.") }
        var values: [String: Data] = [:]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for device in home.devices where !device.isDemo {
            let id = Data(device.id.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
            values["device:\(id)/room"] = try encoder.encode(device.room)
            if let name = device.customName { values["device:\(id)/name"] = try encoder.encode(name) }
        }
        for scene in home.scenes { values["scene:\(scene.id)/value"] = try encoder.encode(scene) }
        for var schedule in home.schedules {
            schedule.lastRunMinute = nil
            values["schedule:\(schedule.id)/value"] = try encoder.encode(schedule)
            // Older builds run a schedule only when owner == their installation; the sentinel stops them once synced.
            values["schedule:\(schedule.id)/owner"] = try encoder.encode(coordinations[schedule.id] != nil ? "coordinated" : scheduleOwners[schedule.id] ?? installationID)
            if let coordination = coordinations[schedule.id] { values["schedule:\(schedule.id)/coordination"] = try encoder.encode(coordination) }
        }
        if configurationSync != nil {
            values["scheduler:\(installationID)/name"] = try encoder.encode(thisSchedulerDevice.name)
        }
        for plan in floorPlans {
            values["floor:\(plan.id)/name"] = try encoder.encode(plan.name)
            values["floor:\(plan.id)/image"] = try Data(contentsOf: floorPlanImageURL(plan.id))
            for pin in plan.pins {
                let id = Data(pin.deviceID.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
                values["pin:\(id)/value"] = try encoder.encode(SyncedPin(floor: plan.id, pin: pin))
            }
        }
        return values
    }

    private func applySync(_ records: [String: SyncMutation]) throws {
        guard canSave, canSaveFloorPlans, canSaveSchedules, !demo else { return }
        let decoder = JSONDecoder()
        // A record this build can't decode (say, from a newer client) is skipped and the local value kept,
        // so one bad record can't stop every later exchange. Each key is logged once per launch.
        func decode<T: Decodable>(_ type: T.Type, _ data: Data, _ key: String) -> T? {
            do { return try decoder.decode(type, from: data) } catch {
                if skippedSyncKeys.insert(key).inserted { log("Skipped an iCloud item this version can't read (\(key)). The copy on this device is kept.") }
                return nil
            }
        }
        let originalHome = home
        let originalOwners = scheduleOwners
        let originalCoordinations = coordinations
        var committed = false
        defer { if !committed { home = originalHome; scheduleOwners = originalOwners; coordinations = originalCoordinations } }
        for i in home.devices.indices {
            let id = Data(home.devices[i].id.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
            if let mutation = records["device:\(id)/name"] {
                if let data = mutation.value { if let name = decode(String.self, data, "device:\(id)/name") { home.devices[i].customName = name } }
                else { home.devices[i].customName = nil }
            }
            if let data = records["device:\(id)/room"]?.value, let room = decode(String.self, data, "device:\(id)/room") { home.devices[i].room = room }
        }
        var scenes: [(UUID, LightScene?)] = []
        for mutation in records.values where mutation.field == "value" && mutation.entity.hasPrefix("scene:") {
            guard let id = UUID(uuidString: String(mutation.entity.dropFirst(6))) else { continue }
            guard let data = mutation.value else { scenes.append((id, nil)); continue }
            if let scene = decode(LightScene.self, data, "\(mutation.entity)/value") { scenes.append((id, scene)) }
        }
        Self.upsert(&home.scenes, scenes)
        var schedules: [(UUID, SceneSchedule?)] = []
        for mutation in records.values where mutation.field == "value" && mutation.entity.hasPrefix("schedule:") {
            guard let id = UUID(uuidString: String(mutation.entity.dropFirst(9))) else { continue }
            guard let data = mutation.value else { schedules.append((id, nil)); continue }
            guard var schedule = decode(SceneSchedule.self, data, "\(mutation.entity)/value") else { continue }
            schedule.lastRunMinute = home.schedules.first { $0.id == id }?.lastRunMinute
            schedules.append((id, schedule))
            // An absent/invalid owner cannot silently enable execution here.
            scheduleOwners[id] = records["schedule:\(id)/owner"]?.value.flatMap { try? decoder.decode(String.self, from: $0) } ?? "unassigned"
        }
        Self.upsert(&home.schedules, schedules)
        for id in home.schedules.map(\.id) {
            guard let mutation = records["schedule:\(id)/coordination"] else { continue }
            // Undecodable keeps the existing value: nil would hand a coordinated schedule to the legacy scheduler.
            if let data = mutation.value { if let coordination = decode(ScheduleCoordination.self, data, "schedule:\(id)/coordination") { coordinations[id] = coordination } }
            else { coordinations[id] = nil }
        }
        coordinations = coordinations.filter { id, _ in home.schedules.contains { $0.id == id } }
        var devices = [thisSchedulerDevice]
        for mutation in records.values where mutation.field == "name" && mutation.entity.hasPrefix("scheduler:") {
            let id = String(mutation.entity.dropFirst(10))
            guard id != installationID, let data = mutation.value, let name = try? decoder.decode(String.self, from: data) else { continue }
            devices.append(SchedulerDevice(id: id, name: name))
        }
        schedulerDevices = devices
        var plans = floorPlans
        for mutation in records.values where mutation.entity.hasPrefix("floor:") && mutation.field == "name" {
            guard let id = UUID(uuidString: String(mutation.entity.dropFirst(6))) else { continue }
            if let data = mutation.value {
                guard let name = decode(String.self, data, "floor:\(id)/name") else { continue }
                if let image = records["floor:\(id)/image"]?.value {
                    if (try? Data(contentsOf: floorPlanImageURL(id))) != image {
                        try floorPlanStorage.importSyncedImage(image, id: id)
                    }
                }
                if let i = plans.firstIndex(where: { $0.id == id }) { plans[i].name = name }
                else { plans.append(FloorPlan(id: id, name: name)) }
            } else {
                plans.removeAll { $0.id == id }
                // Keep private orphan assets until cleanup; failed merges never destroy originals.
            }
        }
        for mutation in records.values where mutation.entity.hasPrefix("pin:") && mutation.field == "value" {
            let encoded = String(mutation.entity.dropFirst(4)).replacingOccurrences(of: "_", with: "/")
            guard let raw = Data(base64Encoded: encoded), let deviceID = String(data: raw, encoding: .utf8) else { continue }
            var placement: SyncedPin?
            if let data = mutation.value { guard let decoded = decode(SyncedPin.self, data, "\(mutation.entity)/value") else { continue }; placement = decoded }
            for i in plans.indices { plans[i].pins.removeAll { $0.deviceID == deviceID } }
            if let placement, let i = plans.firstIndex(where: { $0.id == placement.floor }) { plans[i].pins.append(placement.pin) }
        }
        // Every exchange applies the whole ledger; only files whose contents changed are written.
        if home.devices != originalHome.devices || home.scenes != originalHome.scenes || home.schedules != originalHome.schedules { try storage.save(home) }
        if plans != floorPlans { try floorPlanStorage.save(plans); floorPlans = plans }
        if scheduleOwners != originalOwners {
            try JSONEncoder().encode(scheduleOwners).write(to: storage.folder.appending(path: "schedule-owners.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        }
        if coordinations != originalCoordinations { try saveCoordinations() }
        committed = true
    }
}

// MARK: - Coordinated schedules

extension HomeStore: ScheduleHost {
    var thisSchedulerID: String { installationID }
    var coordinatedSchedulingAvailable: Bool { scheduleCoordinator != nil }
    var thisSchedulerDevice: SchedulerDevice {
#if os(macOS)
        SchedulerDevice(id: installationID, name: Host.current().localizedName ?? "Mac")
#else
        SchedulerDevice(id: installationID, name: UIDevice.current.name)
#endif
    }

    /// Enables (or, with nil, ends) coordinated mode. Ending it keeps the schedule on this installation.
    func setCoordination(_ coordination: ScheduleCoordination?, for id: UUID) {
        guard home.schedules.contains(where: { $0.id == id }) else { return }
        guard canSaveSchedules else { log("Schedule failover settings could not be read, so they can't be changed. The files were preserved.", error: true); return }
        coordinations[id] = coordination
        if coordination == nil { scheduleOwners[id] = installationID; scheduleStatus[id] = nil }
        do {
            try saveCoordinations()
            // Same guard as saveCoordinations: a demo store (tests included) never writes the real owners file.
            if canSave, !demo { try JSONEncoder().encode(scheduleOwners).write(to: storage.folder.appending(path: "schedule-owners.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]) }
        } catch { log("Could not save schedule failover: \(error.localizedDescription)", error: true) }
        persist()
    }

    private func saveCoordinations() throws {
        guard canSave, canSaveSchedules, !demo else { return }
        try JSONEncoder().encode(coordinations).write(to: storage.folder.appending(path: "schedule-coordination.json"), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    func tickCoordinated() {
        let mine = home.schedules.compactMap { schedule in coordinations[schedule.id].map { (schedule, $0) } }
#if os(macOS)
        // App Nap could delay ticks for minutes; sleep is still allowed and no wake is promised.
        let hasRole = home.schedules.contains { $0.enabled && isLegacyHere($0) }
            || (scheduleCoordinator != nil && mine.contains { ScheduleFailover.role(of: installationID, in: $0.1) != nil })
        if hasRole, schedulerActivity == nil {
            schedulerActivity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Running Luma schedules")
        } else if !hasRole, let activity = schedulerActivity {
            ProcessInfo.processInfo.endActivity(activity); schedulerActivity = nil
        }
#endif
        guard let scheduleCoordinator else {
            // No cloud claim is possible, so coordinated schedules must not run here at all.
            for (schedule, _) in mine { scheduleStatus[schedule.id] = "Paused: iCloud is unavailable in this build" }
            return
        }
        guard !mine.isEmpty else { return }
        Task { await scheduleCoordinator.tick(mine) }
    }

    func coordinatedSchedule(_ id: UUID) -> (SceneSchedule, ScheduleCoordination, LightScene)? {
        guard let schedule = home.schedules.first(where: { $0.id == id }), schedule.enabled,
              let coordination = coordinations[id],
              let scene = home.scenes.first(where: { $0.id == schedule.sceneID }) else { return nil }
        return (schedule, coordination, scene)
    }

    func beginScheduledRun(_ scene: LightScene) -> UUID? {
        guard runningSceneID == nil, (try? CommandValidation.validateScene(scene, devices: devices)) != nil else { return nil }
        let runID = UUID()
        runs.insert(.init(id: runID, sceneID: scene.id, name: scene.name, status: "running", startedAt: Date()), at: 0)
        if runs.count > 100 { runs.removeLast(runs.count - 100) }
        runningSceneID = scene.id; log("Running scheduled scene: \(scene.name).")
        return runID
    }

    func endScheduledRun(_ runID: UUID, status: String, error: String?) {
        runningSceneID = nil
        finishRun(runID, status: status, error: error)
        log(error.map { "Scheduled scene \(status): \($0)" } ?? "Scheduled scene \(status).", error: status != "completed")
    }

    func sendScheduled(_ step: SceneStep) async throws {
        guard let device = home.devices.first(where: { $0.id == step.deviceID }) else { throw CommandNotSent(underlying: LumaError.message("Light not found.")) }
        do { try CommandValidation.validate(step.command, for: device) } catch { throw CommandNotSent(underlying: error) }
        // After wake the cloud may still be reconnecting: nothing has been sent, so this step may retry.
        guard cloud != nil || device.ip != nil else { throw CommandNotSent(underlying: LumaError.message("No route to the light yet.")) }
        try await send(step.command, to: step.deviceID)
    }

    // MARK: Performance & Superhuman Engines

    func lights(in room: String) -> [LightDevice] {
        lights.filter { $0.room == room }
    }

    func attachEngines() {
        liveEffects.onStart = { [weak self] deviceIDs in
            guard let self else { return }
            for id in deviceIDs {
                self.screenSync.yield(id)
                self.doorbell.yield(id)
                self.transitions.yield(id)
                if let device = self.home.devices.first(where: { $0.id == id }),
                   !device.isDemo, device.ip != nil,
                   (device.razerCapable == true || device.supportsMultiZoneLAN) {
                    self.setRazerMode(id, enabled: true)
                }
            }
        }
        liveEffects.onApply = { [weak self] deviceIDs, output in
            guard let self, !self.shuttingDown else { return }
            for id in deviceIDs {
                guard !self.hasOrdinaryControl(for: id),
                      let index = self.home.devices.firstIndex(where: { $0.id == id }) else { continue }
                let device = self.home.devices[index]
                if device.isDemo {
                    self.home.devices[index].power = true
                    self.home.devices[index].brightness = output.brightness
                    self.home.devices[index].rgb = output.rgb
                    self.home.devices[index].colorTemperature = 0
                } else if device.ip != nil {
                    if device.razerCapable == true || device.supportsMultiZoneLAN {
                        self.streamRazerToLight(id, colors: output.colors)
                    } else if (try? self.startLAN()) != nil {
                        try? self.lan.control(device: device, command: .rgb(output.rgb))
                        try? self.lan.control(device: device, command: .brightness(output.brightness))
                    }
                }
            }
        }
        liveEffects.onStop = { [weak self] deviceIDs in
            guard let self else { return }
            for id in deviceIDs where self.activeRazerDeviceIDs.contains(id) {
                self.setRazerMode(id, enabled: false)
            }
        }

        circadian.onApply = { [weak self] target, deviceIDs in
            guard let self, !self.shuttingDown else { return }
            let ids = deviceIDs.isEmpty
                ? self.lights.filter { ($0.online ?? true) && $0.power != false && $0.supports("colorTemperatureK") }.map(\.id)
                : deviceIDs
            self.performWhite(target.kelvin, ids: ids, yieldEngines: false)
            let brightness = max(1, min(100, target.brightness))
            for device in self.home.devices where ids.contains(device.id) && device.supports("brightness") {
                if device.brightness != brightness {
                    self.perform(.brightness(brightness), ids: [device.id], yieldEngines: false)
                }
            }
        }

        transitions.onStart = { [weak self] deviceIDs in
            guard let self else { return }
            for id in deviceIDs {
                self.screenSync.yield(id)
                self.doorbell.yield(id)
                self.liveEffects.yield(id)
            }
        }
        transitions.onApply = { [weak self] deviceIDs, commands in
            guard let self, !self.shuttingDown else { return }
            for id in deviceIDs {
                guard let device = self.home.devices.first(where: { $0.id == id }) else { continue }
                for command in commands {
                    if command.instance == "colorTemperatureK" {
                        guard device.supports("colorTemperatureK"), let k = command.value.number.map(Int.init) else { continue }
                        self.perform(.kelvin(Self.clampedKelvin(k, for: device)), ids: [id], yieldEngines: false)
                    } else if device.supports(command.instance) {
                        self.perform(command, ids: [id], yieldEngines: false)
                    }
                }
            }
        }
    }

    private func startPathMonitor() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        pathWasSatisfied = false
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = path.status == .satisfied
            let wifi = path.usesInterfaceType(.wifi)
            let wired = path.usesInterfaceType(.wiredEthernet)
            let constrained = path.isConstrained
            let label = !satisfied ? "Offline" : (wifi ? (constrained ? "Wi-Fi (Constrained)" : "Wi-Fi / Online") : (wired ? "Ethernet / Online" : "Online"))
            Task { @MainActor [weak self] in
                guard let self, !self.shuttingDown else { return }
                let becameSatisfied = satisfied && !self.pathWasSatisfied
                self.pathWasSatisfied = satisfied
                self.networkPathSummary = label
                guard becameSatisfied else { return }
                self.pathDebounceTask?.cancel()
                self.pathDebounceTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled, let self, !self.shuttingDown else { return }
                    self.fastDiscoverLAN()
                    if let client = self.cloud { Task { await client.prewarm() } }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "app.luma.network-path", qos: .utility))
    }

    func stopPathMonitor() {
        pathDebounceTask?.cancel()
        pathDebounceTask = nil
        pathMonitor?.cancel()
        pathMonitor = nil
        pathWasSatisfied = false
    }

    func setRazerCapable(_ capable: Bool, id: String) {
        guard let i = home.devices.firstIndex(where: { $0.id == id }) else { return }
        home.devices[i].razerCapable = capable ? true : false
        if !capable, activeRazerDeviceIDs.contains(id) { setRazerMode(id, enabled: false) }
        persist()
    }

    func setRazerMode(_ deviceID: String, enabled: Bool) {
        guard let device = home.devices.first(where: { $0.id == deviceID }), !device.isDemo, device.ip != nil else {
            if !enabled { activeRazerDeviceIDs.remove(deviceID) }
            return
        }
        guard (try? startLAN()) != nil else { return }
        try? lan.setRazerMode(device: device, enabled: enabled)
        if enabled { activeRazerDeviceIDs.insert(deviceID) } else { activeRazerDeviceIDs.remove(deviceID) }
    }

    func streamRazerToLight(_ deviceID: String, colors: [Int]) {
        guard !shuttingDown, !hasOrdinaryControl(for: deviceID),
              let device = home.devices.first(where: { $0.id == deviceID }),
              !device.isDemo, device.ip != nil else { return }
        guard (try? startLAN()) != nil else { return }
        if !activeRazerDeviceIDs.contains(deviceID) {
            try? lan.setRazerMode(device: device, enabled: true)
            activeRazerDeviceIDs.insert(deviceID)
        }
        try? lan.streamRazer(device: device, colors: colors)
    }

    func restoreToLight(_ deviceID: String, rgb: Int, brightness: Int) {
        guard let device = home.devices.first(where: { $0.id == deviceID }) else { return }
        if activeRazerDeviceIDs.contains(deviceID) { setRazerMode(deviceID, enabled: false) }
        try? restoreToLight(device, [.brightness(max(1, min(100, brightness))), .rgb(rgb)])
    }

    private func shouldSendManualStream(for id: String) -> Bool {
        let now = ContinuousClock.now
        if let last = lastManualStreamAt[id], last.duration(to: now) < .milliseconds(50) { return false }
        lastManualStreamAt[id] = now
        return true
    }

    func streamManualBrightness(_ brightness: Int, to id: String) {
        let clamped = max(1, min(100, brightness))
        if let i = home.devices.firstIndex(where: { $0.id == id }), home.devices[i].isDemo {
            home.devices[i].brightness = clamped; home.devices[i].power = true; return
        }
        guard shouldSendManualStream(for: id),
              let device = home.devices.first(where: { $0.id == id }),
              !device.isDemo, device.ip != nil else { return }
        screenSync.yield(id); doorbell.yield(id); liveEffects.yield(id); transitions.yield(id)
        if (try? startLAN()) != nil { try? lan.control(device: device, command: .brightness(clamped)) }
    }

    func streamManualRGB(_ rgb: Int, to id: String) {
        let clamped = max(0, min(0xFFFFFF, rgb))
        if let i = home.devices.firstIndex(where: { $0.id == id }), home.devices[i].isDemo {
            home.devices[i].rgb = clamped; home.devices[i].colorTemperature = 0; home.devices[i].power = true; return
        }
        guard shouldSendManualStream(for: id),
              let device = home.devices.first(where: { $0.id == id }),
              !device.isDemo, device.ip != nil else { return }
        screenSync.yield(id); doorbell.yield(id); liveEffects.yield(id); transitions.yield(id)
        if (try? startLAN()) != nil { try? lan.control(device: device, command: .rgb(clamped)) }
    }

    func streamManualKelvin(_ kelvin: Int, to id: String) {
        if let i = home.devices.firstIndex(where: { $0.id == id }), home.devices[i].isDemo {
            home.devices[i].colorTemperature = Self.clampedKelvin(kelvin, for: home.devices[i]); home.devices[i].power = true; return
        }
        guard shouldSendManualStream(for: id),
              let device = home.devices.first(where: { $0.id == id }),
              !device.isDemo, device.ip != nil else { return }
        screenSync.yield(id); doorbell.yield(id); liveEffects.yield(id); transitions.yield(id)
        if (try? startLAN()) != nil { try? lan.control(device: device, command: .kelvin(Self.clampedKelvin(kelvin, for: device))) }
    }

    var commandQuickActions: [QuickAction] {
        CommandPaletteEngine.actions(devices: devices, scenes: home.scenes)
    }

    func executeQuickAction(_ action: QuickAction) {
        switch action.kind {
        case .devicePower(let id, let on):
            perform(.power(on), ids: [id])
        case .roomPower(let room, let on):
            let ids = lights(in: room).filter { $0.online != false }.map(\.id)
            perform(.power(on), ids: ids)
        case .allPower(let on):
            let ids = lights.filter { $0.online != false }.map(\.id)
            perform(.power(on), ids: ids)
        case .scene(let id):
            if let scene = home.scenes.first(where: { $0.id == id }) {
                do { try runScene(scene) } catch { log(error.localizedDescription, error: true) }
            }
        case .liveEffect(let preset):
            let ids = lights.filter { $0.online != false }.map(\.id)
            guard !ids.isEmpty else { return }
            var config = liveEffects.config
            config.preset = preset
            liveEffects.start(targetID: "all", title: "All Lights", deviceIDs: ids, config: config)
        case .transition(let kind):
            let ids = lights.filter { $0.online != false }.map(\.id)
            guard !ids.isEmpty else { return }
            transitions.start(targetID: "all", title: "All Lights", deviceIDs: ids, plan: TransitionPlan(kind: kind))
        case .circadian(let preset):
            circadian.setPreset(preset, enable: true)
        }
    }
}

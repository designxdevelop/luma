import Foundation

public enum RequestPriority: Int, Sendable, Comparable {
    case background = 0, interactive = 1, control = 2
    public static func < (l: Self, r: Self) -> Bool { l.rawValue < r.rawValue }
}

/// Concurrent HTTP requests share paced dispatch slots. Commands are never retried automatically.
/// Reads get one paced retry after a transient transport failure (e.g. a stalled pooled connection).
public actor GoveeCloud {
    private let apiKey: String
    private let session: URLSession
    private struct Waiter {
        let sequence: UInt64
        let priority: RequestPriority
        let deviceID: String?
        let readKey: String?
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var sequence: UInt64 = 0
    private var waiters: [Waiter] = []
    private var wake: Task<Void, Never>?
    private var nextAccount = ContinuousClock.now
    private var nextDevice: [String: ContinuousClock.Instant] = [:]
    private var nextRead: [String: ContinuousClock.Instant] = [:]

    private let canPrewarm: Bool

    public static func makeDefaultSession() -> URLSession {
        let configuration = URLSessionConfiguration.default
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.timeoutIntervalForRequest = 20
        configuration.waitsForConnectivity = false
        return URLSession(configuration: configuration)
    }

    public init(apiKey: String, session: URLSession? = nil) {
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        self.session = session ?? Self.makeDefaultSession()
        self.canPrewarm = session == nil
    }

    public func prewarm() async {
        guard canPrewarm, !apiKey.isEmpty,
              let url = URL(string: "https://openapi.api.govee.com/") else { return }
        var request = URLRequest(url: url, timeoutInterval: 3)
        request.httpMethod = "HEAD"
        _ = try? await session.data(for: request)
    }

    public func devices(priority: RequestPriority = .interactive) async throws -> [LightDevice] {
        let root = try await request(path: "user/devices", priority: priority)
        guard let rows = root["data"]?.array else { throw LumaError.message("Govee returned an invalid device list.") }
        return try rows.compactMap { row in
            guard let id = row["device"]?.string, let sku = row["sku"]?.string else {
                throw LumaError.message("Govee returned a device without an ID or model.")
            }
            // Appliances and sensors are listed with their type so bulk light actions can skip them.
            let type = row["type"]?.string.flatMap { DeviceReadings.isLight(type: $0) || $0.count > 128 ? nil : $0 }
            let capabilities = try row["capabilities"].map(decodeCapabilities) ?? []
            return LightDevice(id: id, sku: sku, name: row["deviceName"]?.string ?? sku, capabilities: capabilities, deviceType: type)
        }
    }

    public func state(for device: LightDevice, priority: RequestPriority = .interactive) async throws -> LightDevice { try await stateAndReadings(for: device, priority: priority).device }

    /// State plus readable values with no dedicated control (sensor readings, appliance modes). None for offline devices.
    public func stateAndReadings(for device: LightDevice, priority: RequestPriority = .interactive) async throws -> (device: LightDevice, readings: [DeviceReadings.Reading]) {
        let root = try await request(path: "device/state", device: device, priority: priority)
        guard let payload = root["payload"], let capabilities = payload["capabilities"]?.array else {
            throw LumaError.message("Govee returned invalid device state.")
        }
        try validateIdentity(payload, device: device)
        var updated = device
        if let value = capabilities.first(where: { $0["instance"]?.string == "online" })?["state"]?["value"], case .bool(let online) = value {
            updated.online = online
        }
        // Govee explicitly identifies offline state as historical; do not present it as fresh telemetry.
        guard updated.online != false else { return (updated, []) }
        for capability in capabilities {
            guard let instance = capability["instance"]?.string, let value = capability["state"]?["value"]?.number,
                  value.isFinite, value.rounded() == value, value >= 0, value <= Double(Int32.max) else { continue }
            switch instance {
            case "powerSwitch" where value <= 1: updated.power = value == 1
            case "brightness" where value <= 100: updated.brightness = Int(value)
            case "colorRgb" where value <= 0xFFFFFF: updated.rgb = Int(value)
            case "colorTemperatureK": updated.colorTemperature = Int(value)
            case "dreamViewToggle" where value <= 1: updated.dreamView = value == 1
            default: break
            }
        }
        if updated.online == true { updated.lastSeen = Date() }
        return (updated, DeviceReadings.parse(payload, capabilities: device.capabilities))
    }

    public func control(device: LightDevice, command: CapabilityCommand, priority: RequestPriority = .control) async throws {
        _ = try await request(path: "device/control", device: device, command: command, priority: priority)
    }

    public func scenes(for device: LightDevice, diy: Bool = false, priority: RequestPriority = .background) async throws -> [Capability] {
        let root = try await request(path: diy ? "device/diy-scenes" : "device/scenes", device: device, priority: priority)
        guard let payload = root["payload"] else { throw LumaError.message("Govee returned invalid scene data.") }
        try validateIdentity(payload, device: device)
        if let capabilities = payload["capabilities"] { return try decodeCapabilities(capabilities) }
        // The dynamic-scene documentation also shows a single capability/value payload.
        if let type = payload["type"]?.string, let instance = payload["instance"]?.string, let value = payload["value"] {
            return [Capability(type: type, instance: instance, parameters: .object([
                "dataType": .string("ENUM"), "options": .array([.object(["name": .string(instance), "value": value])])
            ]))]
        }
        throw LumaError.message("Govee returned invalid scene capabilities.")
    }

    private func decodeCapabilities(_ value: JSONValue) throws -> [Capability] {
        guard let values = value.array else { throw LumaError.message("Govee returned invalid capabilities.") }
        return try values.map { row in
            guard let type = row["type"]?.string, let instance = row["instance"]?.string else {
                throw LumaError.message("Govee returned an incomplete capability.")
            }
            return Capability(type: type, instance: instance, parameters: row["parameters"])
        }
    }

    private func validateIdentity(_ payload: JSONValue, device: LightDevice) throws {
        if let id = payload["device"]?.string, id != device.id { throw LumaError.message("Govee returned state for a different device.") }
        if let sku = payload["sku"]?.string, sku != device.sku { throw LumaError.message("Govee returned a different device model.") }
    }

    private func request(path: String, device: LightDevice? = nil, command: CapabilityCommand? = nil,
                         priority: RequestPriority) async throws -> JSONValue {
        var attempt = 1
        while true {
            do { return try await execute(path: path, device: device, command: command, priority: priority) }
            catch let error as URLError {
                try Task.checkCancellation()
                guard attempt == 1, command == nil, Self.transient.contains(error.code) else {
                    throw Self.describe(error, path: path, attempts: attempt)
                }
                attempt += 1
            }
        }
    }

    private func reserve(deviceID: String?, readKey: String?, priority: RequestPriority) async throws {
        let id = sequence
        sequence += 1
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(Waiter(sequence: id, priority: priority, deviceID: deviceID, readKey: readKey,
                                      continuation: continuation))
                schedule()
            }
        } onCancel: {
            Task { await self.cancel(sequence: id) }
        }
    }

    private func cancel(sequence: UInt64) {
        guard let index = waiters.firstIndex(where: { $0.sequence == sequence }) else { return }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
        schedule()
    }

    private func earliestSlot(_ waiter: Waiter) -> ContinuousClock.Instant {
        max(nextAccount, waiter.deviceID.flatMap { nextDevice[$0] } ?? nextAccount,
            waiter.readKey.flatMap { nextRead[$0] } ?? nextAccount)
    }

    /// Only grant a slot when it is usable. A cooling device never owns a future account slot.
    private func schedule() {
        wake?.cancel()
        wake = nil
        let now = ContinuousClock.now
        var selected: Int?
        for i in waiters.indices where earliestSlot(waiters[i]) <= now {
            // Array order is arrival order, including after cancellation and retry.
            if selected.map({ waiters[$0].priority < waiters[i].priority }) ?? true { selected = i }
        }
        if let selected {
            let waiter = waiters.remove(at: selected)
            nextAccount = now.advanced(by: .milliseconds(84))
            if let id = waiter.deviceID { nextDevice[id] = now.advanced(by: .seconds(1)) }
            if let key = waiter.readKey { nextRead[key] = now.advanced(by: .seconds(2)) }
            waiter.continuation.resume()
        }
        guard let next = waiters.map(earliestSlot).min() else { return }
        wake = Task {
            do { try await ContinuousClock().sleep(until: next) } catch { return }
            guard !Task.isCancelled else { return }
            schedule()
        }
    }

    private func pauseAccount(for seconds: Double) {
        nextAccount = max(nextAccount, .now.advanced(by: .seconds(seconds)))
        schedule()
    }

    static let transient: Set<URLError.Code> = [.timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost]

    /// Names the step and URLError code only: never the key, payload, device ID, or device name.
    static func describe(_ error: URLError, path: String, attempts: Int) -> Error {
        if error.code == .cancelled { return CancellationError() }
        let step = switch path {
        case "user/devices": "listing devices"
        case "device/state": "reading light state"
        case "device/control": "sending a command"
        default: "reading scenes"
        }
        let reason = switch error.code {
        case .timedOut: "received no response for 20 seconds"
        case .notConnectedToInternet: "found no internet connection"
        case .dnsLookupFailed, .cannotFindHost: "could not resolve openapi.api.govee.com"
        case .cannotConnectToHost: "could not connect to openapi.api.govee.com"
        case .networkConnectionLost: "lost the network connection"
        case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
            "could not establish a trusted TLS connection (check VPN, proxy, or network filters)"
        default: "failed"
        }
        let tries = attempts > 1 ? " after \(attempts) attempts" : ""
        let outcome = path == "device/control" ? " Govee may or may not have applied it; it was not retried." : ""
        return LumaError.message("Govee cloud \(reason) while \(step)\(tries) (URLError \(error.code.rawValue)).\(outcome) LAN control is unaffected.")
    }

    private func execute(path: String, device: LightDevice?, command: CapabilityCommand?, priority: RequestPriority) async throws -> JSONValue {
        guard !apiKey.isEmpty else { throw LumaError.message("Add your Govee API key in Settings first.") }
        let readKey = path + ":" + (device?.id ?? "account")
        guard let url = URL(string: "https://openapi.api.govee.com/router/api/v1/" + path) else {
            throw LumaError.message("Invalid Govee endpoint.")
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(apiKey, forHTTPHeaderField: "Govee-API-Key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let device {
            request.httpMethod = "POST"
            var payload: [String: JSONValue] = ["sku": .string(device.sku), "device": .string(device.id)]
            if let command {
                payload["capability"] = .object(["type": .string(command.type), "instance": .string(command.instance), "value": command.value])
            }
            request.httpBody = try JSONEncoder().encode(JSONValue.object(["requestId": .string(UUID().uuidString), "payload": .object(payload)]))
        } else { request.httpMethod = "GET" }
        try await reserve(deviceID: device?.id, readKey: command == nil ? readKey : nil, priority: priority)
        try Task.checkCancellation()
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else { throw LumaError.message("Govee did not return an HTTP response.") }
        if response.statusCode == 429 {
            let seconds = min(3600, max(2, Double(response.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 60))
            pauseAccount(for: seconds)
        }
        guard (200..<300).contains(response.statusCode) else {
            switch response.statusCode {
            case 401, 403: throw LumaError.message("Govee rejected the API key (HTTP \(response.statusCode)). Check your key in Settings.")
            case 429: throw LumaError.message("Govee's rate limit was reached. Requests are paused; try again later.")
            default: throw LumaError.message("Govee request failed (HTTP \(response.statusCode)).")
            }
        }
        guard data.count <= 8 * 1024 * 1024 else { throw LumaError.message("Govee response is too large.") }
        let root = try JSONDecoder().decode(JSONValue.self, from: data)
        guard root["code"]?.number == 200 else {
            if root["code"]?.number == 429 { pauseAccount(for: 60) }
            let code = root["code"]?.number.map { String($0) } ?? "missing code"
            // Avoid echoing arbitrary remote response text, which may include account details.
            throw LumaError.message("Govee rejected the request (\(code)).")
        }
        return root
    }
}

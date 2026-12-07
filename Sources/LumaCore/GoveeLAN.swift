import Foundation
import Darwin

/// The documented, basic Govee UDP protocol. A successful send is not a device acknowledgment.
@MainActor public final class GoveeLAN {
    private var descriptor: Int32 = -1
    private var source: (any DispatchSourceRead)?
    private var onDevice: (@MainActor (LightDevice) -> Void)?
    private var onError: (@MainActor (String) -> Void)?
    private var knownByIP: [String: LightDevice] = [:]

    private var probeSentAt: [String: ContinuousClock.Instant] = [:]
    public private(set) var rttByIP: [String: Double] = [:]
    public var medianRTTMs: Double? {
        let values = rttByIP.values.sorted()
        guard !values.isEmpty else { return nil }
        return (values[(values.count - 1) / 2] + values[values.count / 2]) / 2
    }

    public init() {}

    deinit { source?.cancel() }

    public func start(onDevice: @escaping @MainActor (LightDevice) -> Void,
                      onError: @escaping @MainActor (String) -> Void) throws {
        if descriptor >= 0 {
            self.onDevice = onDevice; self.onError = onError
            return
        }
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw socketError("create socket") }
        do {
            var enabled: Int32 = 1
            for option in [SO_REUSEADDR, SO_REUSEPORT, SO_BROADCAST] {
                guard setsockopt(fd, SOL_SOCKET, option, &enabled, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                    throw socketError("configure socket")
                }
            }
            var address = try Self.address(ip: "0.0.0.0", port: 4002)
            let bound = withUnsafePointer(to: &address) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard bound == 0 else { throw socketError("listen on UDP port 4002") }
            var membership = ip_mreq()
            membership.imr_multiaddr.s_addr = inet_addr("239.255.255.250")
            membership.imr_interface.s_addr = INADDR_ANY
            guard setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &membership, socklen_t(MemoryLayout<ip_mreq>.size)) == 0 else {
                throw socketError("join Govee multicast group")
            }
            var ttl: UInt8 = 1
            guard setsockopt(fd, IPPROTO_IP, IP_MULTICAST_TTL, &ttl, socklen_t(MemoryLayout<UInt8>.size)) == 0,
                  fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw socketError("configure UDP socket") }
        } catch {
            Darwin.close(fd)
            throw error
        }
        self.onDevice = onDevice; self.onError = onError; descriptor = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.receive() }
        }
        source.setCancelHandler { Darwin.close(fd) }
        self.source = source
        source.resume()
    }

    public func registerKnown(_ device: LightDevice) {
        guard let ip = device.ip, LANPacket.isUnicastIPv4(ip) else { return }
        knownByIP[ip] = device
    }

    public func discover(knownIPs: [String] = []) throws {
        try discover(knownIPs: knownIPs, broadcasts: Self.interfaceBroadcasts(), sendPacket: send)
    }

    func discover(knownIPs: [String], broadcasts: Set<String>,
                  sendPacket: (Data, String, UInt16) throws -> Void) throws {
        let packet = try LANPacket.envelope(command: "scan", data: ["account_topic": .string("reserve")])
        let group = "239.255.255.250"
        let broadcasts = broadcasts.union(["255.255.255.255"])
        let peers = Set(knownIPs.filter(LANPacket.isUnicastIPv4)).subtracting(broadcasts)
        var sent = false
        var lastError: (any Error)?
        for ip in peers.sorted() + [group] + broadcasts.sorted() {
            do {
                try sendPacket(packet, ip, 4001)
                if peers.contains(ip) { probeSentAt[ip] = .now }
                sent = true
            } catch { lastError = error }
        }
        if !sent, let lastError { throw lastError }
    }

    private static func interfaceBroadcasts() -> Set<String> {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return [] }
        defer { freeifaddrs(head) }
        var result = Set<String>()
        var cursor: UnsafeMutablePointer<ifaddrs>? = head
        while let current = cursor {
            let interface = current.pointee
            cursor = interface.ifa_next
            let required = UInt32(IFF_UP | IFF_BROADCAST)
            // Darwin exposes ifa_broadaddr as ifa_dstaddr for broadcast interfaces.
            guard interface.ifa_flags & required == required, interface.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  interface.ifa_addr?.pointee.sa_family == sa_family_t(AF_INET), let dst = interface.ifa_dstaddr,
                  dst.pointee.sa_family == AF_INET else { continue }
            var address = dst.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var buffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            if inet_ntop(AF_INET, &address, &buffer, socklen_t(buffer.count)) != nil {
                result.insert(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
            }
        }
        return result
    }

    public func requestStatus(ip: String) throws {
        try requestStatus(ip: ip, sendPacket: send)
    }

    func requestStatus(ip: String, sendPacket: (Data, String, UInt16) throws -> Void) throws {
        guard LANPacket.isUnicastIPv4(ip) else { throw LumaError.message("A valid device IPv4 address is required.") }
        try sendPacket(LANPacket.envelope(command: "devStatus", data: [:]), ip, 4003)
        probeSentAt[ip] = .now
    }

    /// Register a cached device before requesting status so its reply retains identity and metadata.
    public func requestStatus(for device: LightDevice) throws {
        guard descriptor >= 0 else { throw LumaError.message("Start LAN discovery first.") }
        guard let ip = device.ip, LANPacket.isUnicastIPv4(ip) else {
            throw LumaError.message("This light has no valid LAN address.")
        }
        knownByIP[ip] = device
        try requestStatus(ip: ip)
    }

    public func control(device: LightDevice, command: CapabilityCommand) throws {
        try sendControl(LANPacket.control(command), device: device)
    }

    public func setRazerMode(device: LightDevice, enabled: Bool) throws {
        try sendControl(enabled ? LANPacket.razerEnable() : LANPacket.razerDisable(), device: device)
    }

    public func streamRazer(device: LightDevice, colors: [Int]) throws {
        try sendControl(LANPacket.razerFrame(colors), device: device)
    }

    public func sendRawFrames(device: LightDevice, frames: [[UInt8]]) throws {
        try sendControl(LANPacket.ptReal(frames), device: device)
    }

    private func sendControl(_ data: Data, device: LightDevice) throws {
        guard let ip = device.ip, LANPacket.isUnicastIPv4(ip) else { throw LumaError.message("This light has no discovered LAN address.") }
        knownByIP[ip] = device
        try send(data, ip: ip, port: 4003)
    }

    public func stop() {
        source?.cancel()
        source = nil; descriptor = -1
        onDevice = nil; onError = nil
        knownByIP.removeAll()
        rttByIP.removeAll()
        probeSentAt.removeAll()
    }

    private func send(_ data: Data, ip: String, port: UInt16) throws {
        guard descriptor >= 0 else { throw LumaError.message("Start LAN discovery first.") }
        var address = try Self.address(ip: ip, port: port)
        let sent = data.withUnsafeBytes { bytes in
            withUnsafePointer(to: &address) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.sendto(descriptor, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
        }
        guard sent == data.count else { throw socketError("send Govee UDP packet") }
    }

    private func receive() {
        guard descriptor >= 0 else { return }
        // Bound parsing and work per queue event; oversized datagrams are discarded.
        for _ in 0..<64 {
            var bytes = [UInt8](repeating: 0, count: 8193)
            var sender = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = bytes.withUnsafeMutableBytes { buffer in
                withUnsafeMutablePointer(to: &sender) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.recvfrom(descriptor, buffer.baseAddress, buffer.count, 0, $0, &length) }
                }
            }
            if count < 0 {
                if errno != EAGAIN && errno != EWOULDBLOCK { onError?(socketError("receive Govee UDP packet").localizedDescription) }
                return
            }
            guard count > 0, count <= 8192, sender.sin_family == AF_INET else { continue }
            var address = sender.sin_addr
            var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard inet_ntop(AF_INET, &address, &text, socklen_t(text.count)) != nil else { continue }
            let ip = String(decoding: text.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard let packet = try? LANPacket.parse(Data(bytes.prefix(count)), sourceIP: ip) else { continue }
            guard let light = apply(packet, from: ip) else { continue }
            onDevice?(light)
            if case .discovery = packet {
                do { try requestStatus(ip: ip) } catch { onError?(error.localizedDescription) }
            }
        }
    }

    func apply(_ packet: LANPacket.Received, from ip: String) -> LightDevice? {
        if let sent = probeSentAt.removeValue(forKey: ip) {
            let elapsed = sent.duration(to: .now).components
            rttByIP[ip] = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
        }
        var light: LightDevice
        switch packet {
        case .discovery(let discovered):
            light = knownByIP[ip].flatMap { $0.id.caseInsensitiveCompare(discovered.id) == .orderedSame ? $0 : nil } ?? discovered
        case .status(let status):
            guard let known = knownByIP[ip] else { return nil }
            light = known
            light.power = status.power; light.brightness = status.brightness
            light.rgb = status.rgb; light.colorTemperature = status.kelvin
        }
        light.ip = ip; light.lastKnownIP = ip; light.online = true; light.lastSeen = Date()
        if let rtt = rttByIP[ip] { light.lanRTTMs = rtt }
        knownByIP[ip] = light
        return light
    }

    private static func address(ip: String, port: UInt16) throws -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &address.sin_addr) == 1 else { throw LumaError.message("Invalid IPv4 address.") }
        return address
    }

    private func socketError(_ operation: String) -> LumaError {
        .message("Could not \(operation): \(String(cString: strerror(errno))).")
    }
}

/// Pure wire helpers are independently testable without sending commands to real lights.
public enum LANPacket: Sendable {
    struct Status: Equatable { let power: Bool; let brightness: Int; let rgb: Int; let kelvin: Int }
    enum Received { case discovery(LightDevice), status(Status) }

    static func envelope(command: String, data: [String: JSONValue]) throws -> Data {
        try JSONEncoder().encode(JSONValue.object(["msg": .object(["cmd": .string(command), "data": .object(data)])]))
    }

    static func isUnicastIPv4(_ ip: String) -> Bool {
        let components = ip.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 4, components.allSatisfy({ UInt8($0) != nil }),
              let first = UInt8(components[0]), first > 0, first < 224, first != 127 else { return false }
        var address = in_addr()
        return inet_pton(AF_INET, ip, &address) == 1
    }

    public static func razerEnable() -> Data {
        Data(#"{"msg":{"cmd":"razer","data":{"pt":"uwABsQEK"}}}"#.utf8)
    }

    public static func razerDisable() -> Data {
        Data(#"{"msg":{"cmd":"razer","data":{"pt":"uwABsQAL"}}}"#.utf8)
    }

    public static func razerFrame(_ colors: [Int]) throws -> Data {
        guard (1...100).contains(colors.count), colors.allSatisfy({ (0...0xFFFFFF).contains($0) }) else {
            throw LumaError.message("A Razer frame requires 1–100 RGB colors.")
        }
        let length = 2 + 3 * colors.count
        var bytes: [UInt8] = [0xBB, UInt8(length >> 8), UInt8(length & 255), 0xB0, 1, UInt8(colors.count)]
        bytes.reserveCapacity(7 + 3 * colors.count)
        for color in colors {
            bytes.append(UInt8(color >> 16))
            bytes.append(UInt8((color >> 8) & 255))
            bytes.append(UInt8(color & 255))
        }
        bytes.append(GoveeBLE.checksum(bytes))
        return try envelope(command: "razer", data: ["pt": .string(Data(bytes).base64EncodedString())])
    }

    public static func ptReal(_ frames: [[UInt8]]) throws -> Data {
        guard !frames.isEmpty, frames.allSatisfy(GoveeBLE.isValidFrame) else {
            throw LumaError.message("ptReal requires complete 20-byte frames with valid checksums.")
        }
        return try envelope(command: "ptReal", data: ["command": .array(frames.map { .string(Data($0).base64EncodedString()) })])
    }

    static func control(_ command: CapabilityCommand) throws -> Data {
        guard let number = command.value.number, number.isFinite, number.rounded() == number,
              number >= 0, number <= 0xFFFFFF else { throw LumaError.message("LAN commands require a valid integer value.") }
        let value = Int(number)
        switch (command.type, command.instance) {
        case ("devices.capabilities.on_off", "powerSwitch") where (0...1).contains(value):
            return try envelope(command: "turn", data: ["value": .number(number)])
        case ("devices.capabilities.range", "brightness") where (1...100).contains(value):
            return try envelope(command: "brightness", data: ["value": .number(number)])
        case ("devices.capabilities.color_setting", "colorRgb"):
            return try envelope(command: "colorwc", data: ["color": .object([
                "r": .number(Double((value >> 16) & 255)), "g": .number(Double((value >> 8) & 255)), "b": .number(Double(value & 255))
            ]), "colorTemInKelvin": .number(0)])
        case ("devices.capabilities.color_setting", "colorTemperatureK") where (2000...9000).contains(value):
            return try envelope(command: "colorwc", data: ["color": .object(["r": .number(0), "g": .number(0), "b": .number(0)]), "colorTemInKelvin": .number(number)])
        default: throw LumaError.message("This command or value is not supported by Govee's LAN API. Use cloud control for scenes and advanced capabilities.")
        }
    }

    static func parse(_ data: Data, sourceIP: String) throws -> Received {
        guard data.count <= 8192, isUnicastIPv4(sourceIP) else { throw LumaError.message("Invalid LAN datagram.") }
        let root = try JSONDecoder().decode(JSONValue.self, from: data)
        guard let message = root["msg"], let command = message["cmd"]?.string, let body = message["data"] else {
            throw LumaError.message("Invalid LAN envelope.")
        }
        switch command {
        case "scan":
            guard let ip = body["ip"]?.string, ip == sourceIP,
                  let id = body["device"]?.string, !id.isEmpty, id.count <= 128,
                  let sku = body["sku"]?.string, !sku.isEmpty, sku.count <= 32 else { throw LumaError.message("Invalid Govee discovery response.") }
            return .discovery(LightDevice(id: id, sku: sku, name: "Govee \(sku)", ip: ip))
        case "devStatus":
            guard let power = integer(body["onOff"], range: 0...1),
                  let brightness = integer(body["brightness"], range: 0...100),
                  let red = integer(body["color"]?["r"], range: 0...255),
                  let green = integer(body["color"]?["g"], range: 0...255),
                  let blue = integer(body["color"]?["b"], range: 0...255),
                  let kelvin = integer(body["colorTemInKelvin"], range: 0...9000), kelvin == 0 || kelvin >= 2000 else {
                throw LumaError.message("Invalid Govee status response.")
            }
            return .status(Status(power: power == 1, brightness: brightness, rgb: red << 16 | green << 8 | blue, kelvin: kelvin))
        default: throw LumaError.message("Unsupported LAN response.")
        }
    }

    private static func integer(_ value: JSONValue?, range: ClosedRange<Int>) -> Int? {
        guard let number = value?.number, number.isFinite, number.rounded() == number,
              number >= Double(range.lowerBound), number <= Double(range.upperBound) else { return nil }
        return Int(number)
    }
}

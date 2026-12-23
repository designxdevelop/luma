import SwiftUI
import LumaCore

struct PerformanceDiagnosticsView: View {
    let store: HomeStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeader(title: "Performance & Transport")
                Card {
                    VStack(alignment: .leading, spacing: 12) {
                        LabeledContent("Median LAN RTT", value: latency(store.lanMedianRTTMs))
                        LabeledContent("Last command latency", value: latency(store.lastCommandLatencyMs))
                        LabeledContent("Network path", value: store.networkPathSummary)
                        LabeledContent("Cloud requests in flight", value: String(store.cloudInFlightCount))
                    }.monospacedDigit()
                }
                ViewThatFits(in: .horizontal) {
                    HStack { scanButton; pingButton }
                    VStack(alignment: .leading) { scanButton; pingButton }
                }
                SectionHeader("Devices", detail: "\(store.devices.count)")
                if store.devices.isEmpty {
                    EmptyState(icon: "network", title: "No devices", message: "Scan the local network to find lights.")
                } else {
                    Card(padding: 12) {
                        ViewThatFits(in: .horizontal) {
                            table.fixedSize(horizontal: true, vertical: false)
                            compactRows
                        }
                    }
                }
            }
            .pagePadding().frame(maxWidth: 960, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var scanButton: some View {
        Button { store.fastDiscoverLAN() } label: {
            Label(store.scanning ? "Scanning…" : "Fast LAN Burst Scan", systemImage: "antenna.radiowaves.left.and.right")
        }.prominentButton().disabled(store.demo || store.scanning)
    }

    private var pingButton: some View {
        Button { store.measureLANPing() } label: { Label("Ping Lights", systemImage: "waveform.path.ecg") }
            .buttonStyle(.bordered).disabled(store.demo || !store.devices.contains { $0.ip != nil || $0.lastKnownIP != nil })
    }

    private var table: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
            GridRow {
                Text("Name"); Text("Model"); Text("IP address"); Text("LAN RTT"); Text("Razer"); Text("State")
            }.font(.caption.weight(.semibold)).foregroundStyle(Color.inkSecondary)
            ForEach(store.devices) { device in
                Divider()
                GridRow {
                    Text(device.name)
                    Text(device.sku)
                    address(device)
                    rtt(device)
                    razer(device)
                    online(device)
                }.font(.subheadline)
            }
        }
    }

    private var compactRows: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(store.devices) { device in
                if device.id != store.devices.first?.id { Divider() }
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(device.name).font(.headline)
                        Spacer()
                        online(device)
                    }
                    Text(device.sku).font(.caption).foregroundStyle(Color.inkSecondary)
                    LabeledContent("IP address") { address(device) }
                    LabeledContent("LAN RTT") { rtt(device) }
                    if device.supportsMultiZoneLAN || device.razerCapable == true { razer(device) }
                }.font(.subheadline)
            }
        }
    }

    private func address(_ device: LightDevice) -> some View {
        let value = device.ip ?? device.lastKnownIP.map { "\($0) (last known)" } ?? "—"
        return Text(value).monospacedDigit().textSelection(.enabled)
    }

    private func latency(_ ms: Double?) -> String {
        guard let ms, ms.isFinite, ms >= 0 else { return "—" }
        return ms.formatted(.number.precision(.fractionLength(0...1))) + " ms"
    }

    private func rtt(_ device: LightDevice) -> some View {
        let ms = device.lanRTTMs
        let color: Color = if let ms, ms.isFinite, ms >= 0 {
            ms < 50 ? .success : ms < 150 ? .warning : .danger
        } else { .inkSecondary }
        return Text(latency(ms)).foregroundStyle(color).monospacedDigit()
    }

    @ViewBuilder private func razer(_ device: LightDevice) -> some View {
        if device.supportsMultiZoneLAN || device.razerCapable == true {
            StatusPill(text: "Razer", tint: .lumaAccent)
        } else {
            Text("—").foregroundStyle(Color.inkSecondary)
        }
    }

    private func online(_ device: LightDevice) -> some View {
        switch device.online {
        case true: StatusPill(text: "Online", tint: .success)
        case false: StatusPill(text: "Offline", tint: .danger)
        default: StatusPill(text: "Unknown")
        }
    }
}

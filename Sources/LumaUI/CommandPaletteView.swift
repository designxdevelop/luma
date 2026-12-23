import SwiftUI
import LumaCore

struct CommandPaletteView: View {
    let store: HomeStore
    @State private var query = ""
    @State private var selection: String?
    @FocusState private var focused: Bool
    @Environment(\.dismiss) private var dismiss

    private var matches: [QuickAction] { CommandPaletteEngine.search(query, in: store.commandQuickActions) }

    var body: some View {
        let results = matches
        let selected = results.first { $0.id == selection } ?? results.first
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.inkSecondary)
                TextField("Search commands", text: $query)
                    .textFieldStyle(.plain).font(.title3).focused($focused)
                    .submitLabel(.go).onSubmit { if let selected { execute(selected) } }
                    .onKeyPress(.downArrow) { move(1, in: results, from: selected); return .handled }
                    .onKeyPress(.upArrow) { move(-1, in: results, from: selected); return .handled }
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).foregroundStyle(Color.inkSecondary).accessibilityLabel("Close command palette")
                    .keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            if results.isEmpty {
                EmptyState(icon: "magnifyingglass", title: "No matching commands", message: "Try a light, room, scene, or effect name.")
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(results) { action in
                                let badge = category(action.kind)
                                Button { execute(action) } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: badge.icon).foregroundStyle(Color.inkSecondary).frame(width: 20)
                                        Text(action.title).multilineTextAlignment(.leading)
                                        Spacer()
                                        StatusPill(text: badge.title)
                                    }.padding(10).contentShape(Rectangle())
                                        .background(action.id == selected?.id ? Color.well : .clear,
                                                    in: RoundedRectangle(cornerRadius: 8))
                                }
                                .buttonStyle(.plain).id(action.id)
                                .accessibilityAddTraits(action.id == selected?.id ? .isSelected : [])
                            }
                        }.padding(8)
                    }
                    .onChange(of: selected?.id) { _, id in if let id { proxy.scrollTo(id) } }
                }
            }
        }
        .background(Color.surface)
        .onAppear { focused = true }
        .onChange(of: query) { _, _ in selection = nil }
        #if os(macOS)
        .frame(minWidth: 380, idealWidth: 520, minHeight: 270, idealHeight: 420)
        #endif
    }

    private func move(_ offset: Int, in results: [QuickAction], from current: QuickAction?) {
        guard let current, let index = results.firstIndex(where: { $0.id == current.id }) else { return }
        selection = results[min(results.count - 1, max(0, index + offset))].id
    }

    private func execute(_ action: QuickAction) {
        store.executeQuickAction(action)
        dismiss()
    }

    private func category(_ kind: QuickActionKind) -> (title: String, icon: String) {
        switch kind {
        case .devicePower: ("Light", "lightbulb")
        case .roomPower: ("Room", "door.left.hand.open")
        case .allPower: ("Home", "house")
        case .scene: ("Scene", "sparkles.rectangle.stack")
        case .liveEffect: ("Effect", "waveform")
        case .transition: ("Transition", "timer")
        case .circadian: ("Daylight", "sun.max")
        }
    }
}

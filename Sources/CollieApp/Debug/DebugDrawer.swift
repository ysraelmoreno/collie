#if COLLIE_INTERNAL
import AppKit
import SwiftUI
import CollieClient
import CollieProtocol
import CollieTheme

extension View {
    /// The Debug Mode drawer on the right edge of the window's content (internal builds only: `DebugPanelModel`).
    func debugDrawer(client: DaemonClient) -> some View { modifier(DebugDrawerHost(client: client)) }
}

/// Hosts the drawer over the content beside the sidebar: a grip on the right edge while closed, D toggles it, Esc
/// closes the innermost layer, ⌘1…⌘8 pick a tab. Keys are taken only while nothing that types has the focus (a
/// terminal, a field, a web panel keep their D and Esc) and no sheet is up.
struct DebugDrawerHost: ViewModifier {
    @State private var model: DebugPanelModel
    @State private var width = DebugPanel.defaultWidth
    @State private var content: CGFloat = 1_200
    @State private var monitor: Any?

    init(client: DaemonClient) {
        _model = State(initialValue: DebugPanelModel(call: { cmd, args throws(ProtocolError) in try await client.adminCall(cmd, args) }))
    }

    func body(content view: Content) -> some View {
        let w = model.expanded ? DebugPanel.maxWidth(content: content) : DebugPanel.clamp(width, content: content)
        view
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { content = $0 }
            .overlay {
                if model.isOpen && model.expanded {
                    Color.collieScrim.opacity(0.55).contentShape(Rectangle())
                        .onTapGesture { model.expanded = false }
                        .accessibilityLabel(Text(verbatim: "Collapse the Debug panel"))
                }
            }
            .overlay(alignment: .trailing) {
                if model.isOpen {
                    DebugDrawer(model: model, width: $width, content: content).frame(width: w)
                        .transition(.move(edge: .trailing))
                } else {
                    grip
                }
            }
            .animation(.easeOut(duration: 0.18), value: model.isOpen)
            .animation(.easeOut(duration: 0.18), value: model.expanded)
            .onAppear {
                guard monitor == nil else { return }
                let m = model
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
                    MainActor.assumeIsolated { Self.handle(e, m) } ? nil : e
                }
            }
            .onDisappear { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil; model.isOpen = false }
    }

    private var grip: some View {
        Button { model.isOpen = true } label: {
            RoundedRectangle(cornerRadius: 3).fill(Color.collieBorder).frame(width: 5, height: 44)
                .padding(.horizontal, 4).padding(.vertical, 8).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(Text(verbatim: "Debug panel (D)"))
        .accessibilityLabel(Text(verbatim: "Open the Debug panel"))
    }

    /// true: the key was the panel's (consumed).
    static func handle(_ e: NSEvent, _ m: DebugPanelModel) -> Bool {
        guard let win = e.window, win.isMainWindow, win.attachedSheet == nil else { return false }
        let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if mods == .command, m.isOpen, let tab = DebugPanel.Tab.forKey(e.charactersIgnoringModifiers ?? "") { m.tab = tab; return true }
        guard mods.isEmpty, !typing(win.firstResponder) else { return false }
        if e.keyCode == 53 { return m.escape() }   // Esc
        if e.charactersIgnoringModifiers == "d" { m.isOpen.toggle(); return true }
        return false
    }

    /// Something that takes text has the focus: a field's editor, a terminal, a web view (all `NSTextInputClient`).
    static func typing(_ r: NSResponder?) -> Bool {
        if r is NSTextInputClient { return true }
        guard let v = r as? NSView else { return false }
        return sequence(first: v, next: { $0.superview }).contains { $0 is NSTextInputClient }
    }
}

/// The drawer: header, tabs, the tab's pane (with a detail layer over it), footer.
struct DebugDrawer: View {
    @Bindable var model: DebugPanelModel
    @Binding var width: CGFloat
    let content: CGFloat
    @State private var dragFrom: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            header
            tabs
            Rectangle().fill(Color.collieBorder).frame(height: 1)
            ZStack(alignment: .bottom) {
                pane.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                if let d = model.detail {
                    DebugDetailLayer(model: model, detail: d).transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeOut(duration: 0.15), value: model.detail)
            footer
        }
        .background(Color.collieSurface)
        .overlay(alignment: .leading) { Rectangle().fill(Color.collieBorder).frame(width: 1) }
        .overlay(alignment: .leading) { resizeHandle }
        .shadow(color: .black.opacity(0.25), radius: 18, x: -4)
    }

    private var resizeHandle: some View {
        Color.clear.frame(width: 7).contentShape(Rectangle())
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { g in
                    if dragFrom == nil {
                        dragFrom = model.expanded ? DebugPanel.maxWidth(content: content) : DebugPanel.clamp(width, content: content)
                        model.expanded = false
                    }
                    width = DebugPanel.clamp((dragFrom ?? width) - g.translation.width, content: content)
                }
                .onEnded { _ in dragFrom = nil })
            .accessibilityLabel(Text(verbatim: "Resize the Debug panel"))
    }

    private var header: some View {
        HStack(spacing: CollieSpace.m) {
            Text(verbatim: "Debug").font(.collieUI(15, .semibold)).foregroundStyle(Color.collieText)
            Text(verbatim: "INTERNAL BUILD").font(.collieMono(10, .medium)).foregroundStyle(Color.collieAttention)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.collieAttentionTint))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.collieAttention.opacity(0.6), lineWidth: 1))
            phaseBadge
            Spacer()
            Button { model.expanded.toggle() } label: {
                Image(systemName: model.expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .buttonStyle(CollieButtonStyle(.quiet, iconOnly: true)).help(Text(verbatim: model.expanded ? "Collapse" : "Expand"))
            .accessibilityLabel(Text(verbatim: model.expanded ? "Collapse the Debug panel" : "Expand the Debug panel"))
            Button { model.isOpen = false } label: { Image(systemName: "xmark") }
                .buttonStyle(CollieButtonStyle(.quiet, iconOnly: true)).help(Text(verbatim: "Close (Esc)"))
                .accessibilityLabel(Text(verbatim: "Close the Debug panel"))
        }
        .padding(.horizontal, CollieSpace.l).padding(.vertical, CollieSpace.m)
    }

    @ViewBuilder private var phaseBadge: some View {
        let (text, color): (String, Color) = switch model.phase {
        case .live: (model.status?.on == false ? "paused" : "1 Hz", model.status?.on == false ? .collieAttention : .collieAccent)
        case .connecting: ("…", .collieMuted)
        case .off: ("off", .collieMuted)
        case .failed: ("error", .collieDanger)
        }
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text(verbatim: text).font(.collieMono(11)).foregroundStyle(Color.collieMuted)
        }
    }

    private var tabs: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(DebugPanel.Tab.allCases) { t in
                    Button { model.tab = t } label: {
                        HStack(spacing: 4) {
                            Text(verbatim: t.title)
                            if t == .commands { Text(verbatim: "\(model.spans.filter(\.isCommand).count)").foregroundStyle(Color.collieMuted) }
                        }
                        .font(.collieUI(12, model.tab == t ? .semibold : .regular))
                        .foregroundStyle(model.tab == t ? Color.collieText : Color.collieTextSecondary)
                        .padding(.horizontal, 8).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(model.tab == t ? Color.collieRaised : .clear))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(Text(verbatim: "⌘\(t.rawValue + 1)"))
                    .accessibilityAddTraits(model.tab == t ? .isSelected : [])
                }
            }
            .padding(.horizontal, CollieSpace.m).padding(.bottom, CollieSpace.s)
        }
    }

    @ViewBuilder private var pane: some View {
        switch model.phase {
        case .off:
            DebugNotice(title: "Debug off: start collied with COLLIE_DEBUG=1",
                        message: "The daemon has no debug.* commands. Debug Mode needs an internal build (COLLIE_INTERNAL=1) of collied started with COLLIE_DEBUG=1.")
        case .failed(let m) where model.spans.isEmpty:
            DebugNotice(title: "The daemon did not answer", message: m)
        default:
            switch model.tab {
            case .overview: DebugOverview(model: model)
            case .commands: DebugCommandsTab(model: model)
            case .resources: DebugResourcesTab(model: model)
            case .trace: DebugTraceTab(model: model)
            case .loop: DebugLoopTab(model: model)
            case .sessions: DebugSessionsTab(model: model)
            case .memory: DebugMemoryTab(model: model)
            case .timeline: DebugTimelineTab(model: model)
            }
        }
    }

    private var footer: some View {
        HStack {
            if let s = model.status {
                Text(verbatim: "ring \(Int(s.spans.count))/\(Int(s.spans.maxCount)) spans · \(DebugFormat.bytes(s.spans.bytes + s.samples.bytes)) / \(DebugFormat.bytes(s.spans.maxBytes + s.samples.maxBytes))"
                     + (s.spans.dropped + s.samples.dropped > 0 ? " · \(Int(s.spans.dropped + s.samples.dropped)) dropped" : ""))
            }
            if case .failed(let m) = model.phase, !model.spans.isEmpty {
                Text(verbatim: "last poll failed: \(m)").foregroundStyle(Color.collieDanger).lineLimit(1)
            }
            Spacer()
            Text(verbatim: "⌘1…8 · D · Esc")
        }
        .font(.collieMono(11)).foregroundStyle(Color.collieMuted)
        .padding(.horizontal, CollieSpace.l).padding(.vertical, CollieSpace.s)
        .overlay(alignment: .top) { Rectangle().fill(Color.collieBorder).frame(height: 1) }
    }
}

struct DebugNotice: View {
    let title: String, message: String
    var body: some View {
        VStack(alignment: .leading, spacing: CollieSpace.s) {
            Text(verbatim: title).font(.collieUI(14, .semibold)).foregroundStyle(Color.collieText)
            Text(verbatim: message).font(.collieUI(12)).foregroundStyle(Color.collieTextSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(CollieSpace.xl).frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Numbers as the panel prints them.
enum DebugFormat {
    static func ms(_ v: Double) -> String {
        if v < 1 { return String(format: "%.1f ms", v) }
        if v < 1_000 { return "\(Int(v.rounded())) ms" }
        if v < 60_000 { return String(format: "%.1f s", v / 1_000) }
        return "\(Int(v / 60_000))m \(Int(v / 1_000) % 60)s"
    }
    static func bytes(_ v: Double) -> String {
        v >= 1_048_576 ? String(format: "%.1f MB", v / 1_048_576) : v >= 1_024 ? String(format: "%.1f KB", v / 1_024) : "\(Int(v)) B"
    }
    static func rate(_ r: Double) -> String { "\(Int(r))/min" }
    static func color(_ h: DebugPanel.Health) -> Color {
        switch h {
        case .idle: .collieMuted
        case .ok: .collieAccent
        case .slow: .collieAttention
        case .over: .collieDanger
        }
    }
    static func color(ms: Double) -> Color { ms >= 5_000 ? .collieDanger : ms >= 500 ? .collieAttention : .collieText }
}
#endif

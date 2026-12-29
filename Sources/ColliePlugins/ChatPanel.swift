import AppKit
import Foundation
import CollieCore
import CollieProtocol
import CollieTheme
import SwiftUI

/// One terminal the panel can read (`terminal.chat.list`).
public struct ChatTerminal: Decodable, Identifiable, Equatable, Sendable {
    public let id: UUID, name: String
}

/// State and daemon calls of the Conversa panel (terminal chat, slice 2): a Claude terminal's conversation, read from its
/// transcript through `terminal.chat` and kept current by the `chat.changed` event. Read only: only `terminal.chat*`
/// calls, nothing a remote client couldn't do. The compositor is slice 3.
@MainActor public final class ChatPanelModel: ObservableObject {
    @Published public private(set) var terminals: [ChatTerminal] = []
    @Published public private(set) var selected: UUID?
    /// Oldest first, at most `cap`: the panel is not a log viewer.
    @Published public private(set) var entries: [ChatEntry] = []
    /// `check`'s `now:` for the selected terminal: idle, thinking 12s, running Bash 4s, starting, unknown.
    @Published public private(set) var now: String?
    @Published public private(set) var error: String?
    @Published public private(set) var loading = false

    public static let cap = 1_000
    static let firstRead = 300

    private let call: PanelHostContext.Call
    private var coalescer: RefreshCoalescer?
    /// The `next` of the last read of `selected`, for `since`.
    private var cursor: String?
    /// Bumped by each selection: a read that started for an earlier one is dropped when it lands.
    private var epoch = 0

    public init(call: @escaping PanelHostContext.Call, window: Duration = .milliseconds(300)) {
        self.call = call
        coalescer = RefreshCoalescer(window: window) { [weak self] in await self?.reload() }
    }

    public var selectedName: String? { selected.flatMap { id in terminals.first { $0.id == id }?.name } }

    // MARK: events

    /// `chat.changed {terminal}`: the transcript of that terminal grew. Anything else is ignored.
    public func handleEvent(_ name: String, _ payload: JSONValue) async {
        guard name == "chat.changed", case .object(let o) = payload, case .string(let t)? = o["terminal"],
              let id = UUID(uuidString: t), id == selected else { return }
        await coalescer?.fire()
    }

    /// The panel closed: events no longer refresh.
    public func stop() { coalescer?.cancel() }

    // MARK: loading

    /// The terminals list, then the selected one's conversation (the first terminal when none is chosen, or the chosen one
    /// is gone).
    public func refresh() async {
        error = nil
        do throws(ProtocolError) {
            terminals = try await fetch([ChatTerminal].self, "terminal.chat.list", [:])
        } catch { self.error = Self.describe(error); return }
        if let s = selected, !terminals.contains(where: { $0.id == s }) { clear(); selected = nil }
        if selected == nil, let first = terminals.first { await select(first.id) }
    }

    public func select(_ id: UUID) async {
        guard id != selected || cursor == nil else { return }
        clear()
        selected = id
        await read(since: nil)
    }

    /// Re-reads what came after the last read.
    func reload() async {
        guard selected != nil else { return }
        await read(since: cursor)
    }

    private func clear() { entries = []; now = nil; cursor = nil; epoch += 1 }

    private func read(since: String?) async {
        guard let id = selected else { return }
        epoch += 1
        let mine = epoch
        loading = true
        defer { if mine == epoch { loading = false } }
        var args: [String: JSONValue] = ["terminal": .string(id.uuidString.lowercased())]
        if let since { args["since"] = .string(since) } else { args["lines"] = .number(Double(Self.firstRead)) }
        do throws(ProtocolError) {
            let r = try await fetch(Reply.self, "terminal.chat", args)
            guard mine == epoch, id == selected else { return }   // another terminal was chosen while this one was read
            apply(r, fromScratch: since == nil)
            error = r.note.map { tr("Sem conversa lida: \($0)", "No conversation read: \($0)") }
        } catch {
            guard mine == epoch else { return }
            self.error = Self.describe(error)
        }
    }

    struct Reply: Decodable {
        var entries: [ChatEntry]
        var settled: [String: ChatEntry.ToolState]?
        var next: String?
        var now: String?
        var reset: Bool?
        var note: String?
    }

    /// Entries not seen yet are appended; a tool whose row is already here is settled by `settled`; `reset` (the transcript
    /// was replaced) or a first read starts over.
    func apply(_ r: Reply, fromScratch: Bool) {
        if fromScratch || r.reset == true { entries = [] }
        let known = Set(entries.map(\.id))
        entries += r.entries.filter { !known.contains($0.id) }
        for (tool, state) in r.settled ?? [:] {
            if let i = entries.firstIndex(where: { $0.id == "tool:" + tool }) { entries[i].state = state }
        }
        if entries.count > Self.cap { entries.removeFirst(entries.count - Self.cap) }
        if let n = r.next { cursor = n }
        now = r.now
    }

    // MARK: plumbing

    private func fetch<T: Decodable>(_ t: T.Type, _ command: String, _ args: [String: JSONValue]) async throws(ProtocolError) -> T {
        let v = try await call(command, args)
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        guard let r = try? d.decode(t, from: JSONEncoder().encode(v)) else {
            throw ProtocolError(code: .internal, message: tr("Resposta inválida de \(command).", "Invalid response from \(command)."))
        }
        return r
    }

    /// The daemon's English errors in Portuguese.
    static func describe(_ e: ProtocolError) -> String {
        if e.message.contains("only Claude terminals") { return tr("Só terminais Claude têm conversa estruturada.", "Only Claude terminals have a structured conversation.") }
        if e.message.contains("No terminal") { return tr("Esse terminal não existe mais.", "That terminal is gone.") }
        return e.message
    }

    /// `now` for people: idle / thinking 12s / running Bash 4s / starting / unknown.
    public static func nowText(_ now: String?) -> String? {
        guard let now, !now.isEmpty else { return nil }
        let parts = now.split(separator: " ", maxSplits: 1).map(String.init)
        switch parts[0] {
        case "idle": return tr("ocioso", "idle")
        case "starting": return tr("iniciando", "starting")
        case "unknown": return tr("estado desconhecido", "state unknown")
        case "thinking": return tr("pensando", "thinking") + (parts.count > 1 ? " " + parts[1] : "")
        case "running": return tr("rodando", "running") + (parts.count > 1 ? " " + parts[1] : "")
        default: return now
        }
    }
}

/// The Conversa plug-in: a Claude terminal's conversation beside its TUI, over `terminal.chat*`. No agent commands.
@MainActor public final class ChatPanel: PluginPanelView {
    let model: ChatPanelModel
    public let view: NSView
    public init(panel: Panel, host: PanelHostContext) {
        model = ChatPanelModel(call: host.call)
        view = NSHostingView(rootView: ChatView(model: model))
    }
    public func handle(_ command: String, _ args: [String: JSONValue]) async throws(ProtocolError) -> JSONValue {
        throw ProtocolError(code: .notFound, message: "chat has no commands")
    }
    public func close() { model.stop() }
    public func receive(event: String, payload: JSONValue) { Task { [model] in await model.handleEvent(event, payload) } }
}

// MARK: - View

struct ChatView: View {
    @ObservedObject var model: ChatPanelModel

    var body: some View {
        VStack(spacing: 0) {
            PanelHeader(tr("Conversa", "Conversation"), subtitle: model.selectedName) {
                HStack(spacing: 8) {
                    if model.loading { ProgressView().controlSize(.small) }
                    picker
                    Button { Task { await model.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(CollieButtonStyle(.quiet)).help(tr("Atualizar", "Refresh")).accessibilityLabel(tr("Atualizar", "Refresh"))
                }
            }
            if let e = model.error {
                Text(e).font(.collieUI(12)).foregroundStyle(Color.collieAttention).textSelection(.enabled)
                    .padding(.horizontal, 16).padding(.top, 8).frame(maxWidth: .infinity, alignment: .leading)
            }
            if model.terminals.isEmpty {
                empty(tr("Nenhum terminal Claude para ler.", "No Claude terminal to read."))
            } else if model.entries.isEmpty {
                empty(model.loading ? tr("Lendo…", "Reading…") : tr("Ainda sem conversa.", "No conversation yet."))
            } else {
                conversation
            }
            PanelFooter(ChatPanelModel.nowText(model.now) ?? "", trailing: model.selectedName)
        }
        .background(Color.collieSidebar)
        .task { await model.refresh() }
    }

    private var picker: some View {
        Menu {
            ForEach(model.terminals) { t in
                Button(t.name) { Task { await model.select(t.id) } }
            }
        } label: { Image(systemName: "terminal") }
        .menuStyle(.borderlessButton).fixedSize().disabled(model.terminals.isEmpty)
        .help(tr("Escolher o terminal", "Choose the terminal")).accessibilityLabel(tr("Escolher o terminal", "Choose the terminal"))
    }

    private func empty(_ text: String) -> some View {
        Text(text).font(.collieUI(13)).foregroundStyle(Color.collieMuted)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(model.entries, id: \.id) { row($0).id($0.id) }
                }
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: model.entries.last?.id) { _, last in
                if let last { withAnimation(.easeOut(duration: 0.15)) { proxy.scrollTo(last, anchor: .bottom) } }
            }
            .onAppear { if let last = model.entries.last?.id { proxy.scrollTo(last, anchor: .bottom) } }
        }
    }

    @ViewBuilder private func row(_ e: ChatEntry) -> some View {
        switch e.kind {
        case .user:
            Text(e.text).font(.collieUI(13)).foregroundStyle(Color.collieOnAccent).textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.collieAccent))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .assistant:
            Text(e.text).font(.collieUI(13)).foregroundStyle(Color.collieText).textSelection(.enabled)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.collieSurface))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.collieBorder, lineWidth: 1))
                .frame(maxWidth: .infinity, alignment: .leading)
        case .tool:
            toolRow(e)
        case .notice:
            Text("— " + noticeText(e.text) + " —").font(.collieMono(11)).foregroundStyle(Color.collieMuted)
                .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private func toolRow(_ e: ChatEntry) -> some View {
        HStack(spacing: 6) {
            switch e.state ?? .running {
            case .running: ProgressView().controlSize(.mini)
            case .ok: Image(systemName: "checkmark").foregroundStyle(Color.collieMuted)
            case .error: Image(systemName: "xmark").foregroundStyle(Color.collieAttention)
            }
            Text(e.tool ?? "?").font(.collieMono(12, .semibold)).foregroundStyle(Color.collieTextSecondary)
            if let l = e.label, !l.isEmpty { Text(l).font(.collieMono(12)).foregroundStyle(Color.collieMuted).lineLimit(1).truncationMode(.middle) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.collieSunken))
        .help([e.tool, e.label].compactMap { $0 }.joined(separator: " · "))
    }

    private func noticeText(_ t: String) -> String {
        switch t {
        case "compacted": tr("conversa compactada", "conversation compacted")
        case "resumed": tr("conversa retomada", "conversation resumed")
        default: t
        }
    }
}

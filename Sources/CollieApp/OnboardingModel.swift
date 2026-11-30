import Foundation
import Observation
import CollieClient
import CollieCore
import CollieProtocol

/// `agents.status`, decoded tolerantly (like `AndroidSetupStatus.from`): nil only when it is not an object or `items`
/// is missing; an item without `id` or `state` is dropped; unknown fields are ignored; missing `plan`/`command` are "".
struct AgentsStatusDTO: Equatable {
    struct Item: Equatable { var id, state: String; var version, path: String?; var plan, command: String }
    struct Job: Equatable { var id, phase: String; var lines: [String]; var error: String? }
    var brew: Bool, npm: Bool, items: [Item], job: Job?

    static func from(_ v: JSONValue) -> AgentsStatusDTO? {
        guard case .object(let o) = v, case .array(let raw)? = o["items"] else { return nil }
        func s(_ d: [String: JSONValue], _ k: String) -> String? { if case .string(let x)? = d[k] { x } else { nil } }
        let items = raw.compactMap { v -> Item? in
            guard case .object(let i) = v, let id = s(i, "id"), let state = s(i, "state") else { return nil }
            return Item(id: id, state: state, version: s(i, "version"), path: s(i, "path"), plan: s(i, "plan") ?? "", command: s(i, "command") ?? "")
        }
        var job: Job?
        if case .object(let j)? = o["job"], let phase = s(j, "phase") {
            var lines: [String] = []
            if case .array(let a)? = j["lines"] { lines = a.compactMap { if case .string(let x) = $0 { x } else { nil } } }
            job = Job(id: s(j, "id") ?? "", phase: phase, lines: lines, error: s(j, "error"))
        }
        return AgentsStatusDTO(brew: o["brew"] == .bool(true), npm: o["npm"] == .bool(true), items: items, job: job)
    }
}

enum OnboardingGate {
    static let doneKey = "onboarding.done"

    /// Connected, not done, no terminal in the workspace and `new.preset` not yet written.
    static func shows(done: Bool, connected: Bool, terminals: [TerminalRecord], hasNewPreset: Bool) -> Bool {
        connected && !done && terminals.isEmpty && !hasNewPreset
    }

    /// An existing user (already has a terminal or `new.preset`) not yet marked: the caller writes done without showing.
    static func markDoneSilently(done: Bool, terminals: [TerminalRecord], hasNewPreset: Bool) -> Bool {
        !done && (!terminals.isEmpty || hasNewPreset)
    }
}

enum OnboardingPrefs {
    /// Keys of `TerminalSheet` (new.preset / new.command).
    static let presetKey = "new.preset", commandKey = "new.command"

    /// A selected one is ready ("custom" counts when `customFound`; the others when their item has state "ok") and nothing is checking.
    static func canContinue(status: AgentsStatusDTO, selected: Set<String>, customFound: Bool, checking: Bool) -> Bool {
        guard !checking else { return false }
        return selected.contains { id in
            id == "custom" ? customFound : status.items.contains { $0.id == id && $0.state == "ok" }
        }
    }

    /// Writes onboarding.done = true and new.preset; with "custom", new.command = the trimmed command; otherwise new.command is untouched.
    static func finish(defaultId: String, customCommand: String?, defaults: UserDefaults) {
        defaults.set(true, forKey: OnboardingGate.doneKey)
        defaults.set(defaultId, forKey: presetKey)
        if defaultId == Preset.custom.rawValue, let customCommand {
            defaults.set(customCommand.trimmingCharacters(in: .whitespacesAndNewlines), forKey: commandKey)
        }
    }

    /// Only onboarding.done = true.
    static func skip(defaults: UserDefaults) { defaults.set(true, forKey: OnboardingGate.doneKey) }
}

/// The onboarding screen's state. Polls `agents.status` (1 s while a job runs, 3 s otherwise) only while `run()` is
/// awaited, i.e. from the view's `.task` (like `AndroidPreferences`). Untested here: the logic lives in the enums above.
@MainActor @Observable final class OnboardingModel {
    struct Which: Equatable { var found: Bool; var path: String?; var version: String? }

    let client: DaemonClient
    var step = 1
    var selected: Set<String> = []
    var defaultId = Preset.claude.rawValue
    var customCommand = ""
    var customWhich: Which?
    var checking = false
    var status: AgentsStatusDTO?
    var error: String?
    @ObservationIgnored private var checkTask: Task<Void, Never>?

    init(client: DaemonClient) { self.client = client }

    var canContinue: Bool {
        guard let status else { return false }
        return OnboardingPrefs.canContinue(status: status, selected: selected, customFound: customWhich?.found == true, checking: checking)
    }

    /// Call from the view's `.task`: ends when the task is cancelled (the screen went away).
    func run() async {
        while !Task.isCancelled {
            await refresh()
            try? await Task.sleep(for: .seconds(status?.job?.phase == "running" ? 1 : 3))
        }
        checkTask?.cancel()
    }

    func refresh() async {
        do {
            guard let s = AgentsStatusDTO.from(try await client.adminCall("agents.status", [:])) else {
                error = tr("agents.status: resposta inesperada", "agents.status: unexpected reply"); return
            }
            status = s; error = nil
        } catch { self.error = (error as? ProtocolError)?.message ?? "\(error)" }
    }

    func install(_ id: String) {
        Task {
            do { _ = try await client.adminCall("agents.install", ["id": .string(id)]) } catch { self.error = (error as? ProtocolError)?.message ?? "\(error)" }
            await refresh()
        }
    }

    /// `agents.which` on the command's first word, debounced 400 ms; a newer call cancels the pending one.
    func check(custom: String) {
        customCommand = custom
        checkTask?.cancel()
        let bin = custom.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: " ").first.map(String.init) ?? ""
        guard !bin.isEmpty else { customWhich = nil; checking = false; return }
        checking = true
        checkTask = Task {
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            var which: Which?
            if case .object(let o)? = try? await client.adminCall("agents.which", ["bin": .string(bin)]) {
                func s(_ k: String) -> String? { if case .string(let x)? = o[k] { x } else { nil } }
                which = Which(found: o["found"] == .bool(true), path: s("path"), version: s("version"))
            }
            guard !Task.isCancelled else { return }
            customWhich = which ?? Which(found: false)
            checking = false
        }
    }

    func finish(defaults: UserDefaults = .standard) {
        OnboardingPrefs.finish(defaultId: defaultId, customCommand: defaultId == Preset.custom.rawValue ? customCommand : nil, defaults: defaults)
    }

    func skip(defaults: UserDefaults = .standard) { OnboardingPrefs.skip(defaults: defaults) }
}

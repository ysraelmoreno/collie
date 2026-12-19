import Foundation
import CollieCore
import CollieProtocol

public struct FabItem: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let continuous: Bool
    public let steps: Int
    public let lanes: Int
    public let errors: Int
    public let warnings: Int
    public let running: Bool
}

public struct FabDetail: Decodable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let doc: FabDoc
    public let text: String
    public let issues: [FabIssue]
    public let worstCaseTerminals: Int?
}

public enum FabRunPhase: String, Decodable, Sendable { case waiting, running, passed, failed, blocked, human, done }

public enum FabRunMode: String, Decodable, Sendable { case off, awaitingAllow, running, paused }

public struct FabRunItem: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let step: String
    public let phase: FabRunPhase
    public let note: String?
    public let lane: String?
    public let log: [String]

    public init(id: String, step: String, phase: FabRunPhase, note: String? = nil, lane: String? = nil, log: [String] = []) {
        self.id = id; self.step = step; self.phase = phase; self.note = note; self.lane = lane; self.log = log
    }

    private enum Keys: String, CodingKey { case id, step, phase, note, lane, log }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        step = try c.decode(String.self, forKey: .step)
        phase = (try? c.decode(FabRunPhase.self, forKey: .phase)) ?? .waiting
        note = try? c.decodeIfPresent(String.self, forKey: .note)
        lane = try? c.decodeIfPresent(String.self, forKey: .lane)
        log = (try? c.decode([String].self, forKey: .log)) ?? []
    }
}

public struct FabRunStatus: Decodable, Equatable, Sendable {
    public let id: String
    public let mode: FabRunMode
    public let awaitingCard: Bool
    public let items: [FabRunItem]
    public let sourceError: String?
    public let daily: Int

    public init(id: String, mode: FabRunMode, awaitingCard: Bool = false, items: [FabRunItem] = [], sourceError: String? = nil, daily: Int = 0) {
        self.id = id; self.mode = mode; self.awaitingCard = awaitingCard; self.items = items; self.sourceError = sourceError; self.daily = daily
    }

    private enum Keys: String, CodingKey { case id, status, awaitingCard, items, sourceError, daily }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        mode = (try? c.decode(FabRunMode.self, forKey: .status)) ?? .off
        awaitingCard = (try? c.decode(Bool.self, forKey: .awaitingCard)) ?? false
        items = (try? c.decode([FabRunItem].self, forKey: .items)) ?? []
        sourceError = try? c.decodeIfPresent(String.self, forKey: .sourceError)
        if let n = try? c.decode(Int.self, forKey: .daily) {
            daily = n
        } else if let m = try? c.decode([String: Int].self, forKey: .daily) {
            daily = m.values.reduce(0, +)
        } else {
            daily = 0
        }
    }

    public var byStep: [(step: String, items: [FabRunItem])] {
        var order: [String] = []
        var groups: [String: [FabRunItem]] = [:]
        for i in items {
            if groups[i.step] == nil { order.append(i.step) }
            groups[i.step, default: []].append(i)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }
}

public extension FabDetail {
    var hasNoItemBudget: Bool { issues.contains { $0.step == nil && $0.message.contains("(budget: attempts") } }
    var hasNoDailyCap: Bool { issues.contains { $0.step == nil && $0.message.contains("budget.daily") } }
    var hasNoLimit: Bool { hasNoItemBudget || hasNoDailyCap }
}

@MainActor public final class FabModel: ObservableObject {
    @Published public private(set) var items: [FabItem] = []
    @Published public private(set) var listWarnings: [String] = []
    @Published public private(set) var selected: FabDetail?
    @Published public private(set) var error: String?
    @Published public private(set) var busy = false
    @Published public private(set) var run: FabRunStatus?
    @Published public private(set) var runBusy = false
    @Published public private(set) var runError: String?
    @Published public private(set) var places: [FabPlace] = []
    @Published public private(set) var needsPlace = false

    @Published public private(set) var creating = false
    @Published public private(set) var createError: String?

    private var made: [FabPlace] = []
    private var choices: [String: String] = [:]
    private var currentPlace: String?
    private let call: PanelHostContext.Call
    private var listed: String?
    private var opening: String?

    public init(call: @escaping PanelHostContext.Call) { self.call = call }

    private func send(_ command: String, _ args: [String: JSONValue]) async -> JSONValue? {
        do { return try await call(command, args) } catch { self.error = error.message; return nil }
    }

    private func decode<T: Decodable>(_: T.Type, _ v: JSONValue) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(v))
    }

    public func reload(cwd: String) async {
        listed = cwd
        guard let v = await send("fab.list", ["cwd": .string(cwd), "warnings": .bool(true)]), cwd == listed else { return }
        struct Listed: Decodable { let items: [FabItem]; let warnings: [String] }
        do {
            let l = if case .array = v { Listed(items: try decode([FabItem].self, v), warnings: []) } else { try decode(Listed.self, v) }
            items = l.items; listWarnings = l.warnings; error = nil
            if let current = selected, !l.items.contains(where: { $0.id == current.id }) { selected = nil }
        } catch { self.error = tr("lista inválida", "invalid list") }
    }

    public func open(_ id: String, cwd: String) async {
        opening = id
        busy = true
        defer { busy = false }
        guard let v = await send("fab.get", ["id": .string(id), "cwd": .string(cwd)]), opening == id else { return }
        do { selected = try decode(FabDetail.self, v); error = nil } catch { self.error = tr("fábrica inválida", "invalid factory") }
    }

    public func refreshRun(_ id: String, cwd: String) async {
        let v: JSONValue
        do { v = try await call("fab.status", ["id": .string(id), "cwd": .string(cwd)]) } catch {
            if error.code == .notFound { run = nil } else { runError = error.message }
            return
        }
        do { run = try decode(FabRunStatus.self, v); runError = nil } catch { runError = tr("estado inválido", "invalid status") }
    }

    public func clearRun() { run = nil; runError = nil; needsPlace = false }

    public func setPlaces(_ options: [FabPlace], current: String?) {
        made.removeAll { m in options.contains { $0.paddock == m.paddock } }
        places = options + made
        currentPlace = current
    }

    public static func defaultPlaceName(for flow: String) -> String { PaddockName.slug("fabrica-" + flow) ?? "fabrica" }

    @discardableResult
    public func createPlace(for flow: String, name typed: String, repo: String) async -> Bool {
        guard !creating else { return false }
        let name = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let slug = PaddockName.slug(name), slug == name else {
            createError = tr("Nome de cercado inválido: use só letras minúsculas, números e hífen (ex.: \(Self.defaultPlaceName(for: flow))).",
                             "Invalid paddock name: use only lowercase letters, numbers and hyphens (e.g. \(Self.defaultPlaceName(for: flow))).")
            return false
        }
        creating = true
        createError = nil
        defer { creating = false }
        let reply: JSONValue
        do { reply = try await call("paddock.create", ["name": .string(name), "repo": .string(repo)]) } catch {
            createError = error.message
            return false
        }
        let who = String(("pastor-" + name).prefix(40))
        var spawn: [String: JSONValue] = ["name": .string(who), "preset": .string("claude"), "shepherd": .bool(true),
                                          "sandbox": .string("sandboxed"), "paddock": .string(name)]
        if case .object(let o) = reply, case .string(let path)? = o["path"] { spawn["cwd"] = .string(path) }
        do { _ = try await call("admin.spawn", spawn) } catch {
            createError = tr("O cercado '\(name)' foi criado, mas o Pastor não abriu: \(error.message)",
                             "Paddock '\(name)' was created, but the Shepherd did not open: \(error.message)")
            return false
        }
        let place = FabPlace(paddock: name, shepherd: who)
        if !places.contains(where: { $0.paddock == name }) {
            made.append(place)
            places.append(place)
        }
        choices[flow] = name
        return true
    }

    public func clearCreateError() { createError = nil }

    public func place(for flow: String) -> FabPlace? {
        for name in [choices[flow], currentPlace] {
            if let name, let p = places.first(where: { $0.paddock == name }) { return p }
        }
        return places.first
    }

    public func choose(_ paddock: String, for flow: String) { choices[flow] = paddock }

    public func startRun(_ id: String, cwd: String) async {
        let extra: [String: JSONValue] = place(for: id).map { ["shepherd": .string($0.shepherd)] } ?? [:]
        await act("fab.start", id, cwd, extra)
    }
    public func pauseRun(_ id: String, cwd: String) async { await act("fab.pause", id, cwd) }
    public func resumeRun(_ id: String, cwd: String) async { await act("fab.resume", id, cwd) }
    public func stopRun(_ id: String, cwd: String) async { await act("fab.stop", id, cwd) }

    /// Puts a stuck (blocked or failed) item back in the queue; the run keeps its passed steps.
    public func retry(item: String, flow id: String, cwd: String) async {
        await act("fab.item.retry", id, cwd, ["item": .string(item)])
    }

    private func act(_ command: String, _ id: String, _ cwd: String, _ extra: [String: JSONValue] = [:]) async {
        guard !runBusy else { return }
        runBusy = true
        defer { runBusy = false }
        do {
            _ = try await call(command, ["id": .string(id), "cwd": .string(cwd)].merging(extra) { a, _ in a })
            runError = nil
            needsPlace = false
        } catch {
            runError = error.message
            needsPlace = command == "fab.start" && error.code == .notShepherd
        }
        await refreshRun(id, cwd: cwd)
    }
}

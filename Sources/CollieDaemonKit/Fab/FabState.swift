import Foundation
import CollieCore

struct FabEvent: Codable, Sendable, Equatable {
    var at: Date
    var text: String
}

struct FabItemState: Codable, Sendable, Equatable {
    enum Phase: String, Codable, Sendable { case waiting, running, passed, failed, blocked, human, done }
    var id: String
    var flow: String
    var step: String
    var phase: Phase
    var attempts: [String: Int]
    var loops: [String: Int]
    var bayId: UUID?
    var workId: UUID?
    var note: String?
    var events: [FabEvent]
    var cursor: FabItemCursor?
    var bay: BayRef?
    var item: FabItem?
    var failure: String?
    var lane: String?
    var expanded: [String: [FabStep]]?
}

struct FabRunState: Codable, Sendable, Equatable {
    enum Status: String, Codable, Sendable { case off, awaitingAllow, running, paused }
    var flow: String
    var cwd: String
    var status: Status
    var items: [FabItemState]
    var daily: [String: Int]
    var seen: [String: String]?
    var sourceError: String?
    var closed: [String]?
}

actor FabState {
    static let maxEvents = 500
    static let maxFinished = 200
    static let maxClosed = 5000
    static let separator = "\u{0}"
    let dir: URL
    private let now: @Sendable () -> Date
    private var runs: [String: FabRunState] = [:]
    private var versions: [String: Int] = [:]
    private var waiters: [String: [UUID: CheckedContinuation<Void, Never>]] = [:]

    var waiterCount: Int { waiters.values.reduce(0) { $0 + $1.count } }

    init(dir: URL, now: @escaping @Sendable () -> Date) { self.dir = dir; self.now = now }

    private var file: URL { dir.appendingPathComponent("state.json") }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder(); e.dateEncodingStrategy = .iso8601; e.outputFormatting = [.sortedKeys]; return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d
    }()

    func load() {
        guard let data = try? Data(contentsOf: file) else { runs = [:]; return }
        if let decoded = try? Self.decoder.decode([String: FabRunState].self, from: data) { runs = decoded; return }
        let stamp = Int(now().timeIntervalSince1970)
        let backup = dir.appendingPathComponent("state.json.corrupt-\(stamp)")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.moveItem(at: file, to: backup)
        runs = [:]
    }

    static func key(_ cwd: String, _ flow: String) -> String { cwd.isEmpty ? flow : cwd + separator + flow }

    static func id(of key: String) -> String {
        guard let r = key.range(of: separator, options: .backwards) else { return key }
        return String(key[r.upperBound...])
    }

    func get(_ flow: String) -> FabRunState? { runs[flow] }
    func all() -> [FabRunState] { runs.values.sorted { $0.flow < $1.flow } }
    func entries() -> [(key: String, run: FabRunState)] { runs.keys.sorted().compactMap { k in runs[k].map { (key: k, run: $0) } } }
    func keys(of flow: String) -> [String] { runs.keys.filter { Self.id(of: $0) == flow }.sorted() }

    func adopt(cwd: String, flow: String) -> String {
        let key = Self.key(cwd, flow)
        guard key != flow, runs[key] == nil, let legacy = runs[flow], legacy.cwd == cwd, ![.running, .paused].contains(legacy.status) else { return key }
        runs[key] = legacy
        runs[flow] = nil
        persist()
        for k in [key, flow] {
            versions[k, default: 0] += 1
            waiters.removeValue(forKey: k)?.values.forEach { $0.resume() }
        }
        return key
    }

    static func trim(_ run: inout FabRunState) {
        let finished = run.items.indices.filter { [.done, .failed].contains(run.items[$0].phase) }
        guard finished.count > maxFinished else { return }
        let gone = Set(finished.prefix(finished.count - maxFinished))
        var closed = run.closed ?? []
        closed += gone.sorted().map { run.items[$0].id }
        run.items = run.items.enumerated().filter { !gone.contains($0.offset) }.map(\.element)
        if closed.count > maxClosed {
            let dropped = closed.prefix(closed.count - maxClosed)
            closed.removeFirst(dropped.count)
            let still = Set(closed).union(run.items.map(\.id))
            for id in dropped where !still.contains(id) { run.seen?[id] = nil }
        }
        run.closed = closed
    }
    func version(_ flow: String) -> Int { versions[flow] ?? 0 }

    func update(_ flow: String, _ change: (inout FabRunState) -> Void) {
        var run = runs[flow] ?? FabRunState(flow: flow, cwd: "", status: .off, items: [], daily: [:])
        change(&run)
        run.flow = Self.id(of: flow)
        Self.trim(&run)
        for i in run.items.indices where run.items[i].events.count > Self.maxEvents {
            run.items[i].events.removeFirst(run.items[i].events.count - Self.maxEvents)
        }
        runs[flow] = run
        persist()
        versions[flow, default: 0] += 1
        waiters.removeValue(forKey: flow)?.values.forEach { $0.resume() }
    }

    func remove(_ flow: String) {
        guard runs.removeValue(forKey: flow) != nil else { return }
        persist()
        versions[flow, default: 0] += 1
        waiters.removeValue(forKey: flow)?.values.forEach { $0.resume() }
    }

    func reconcile() {
        for flow in runs.keys.sorted() {
            guard var run = runs[flow] else { continue }
            if [.running, .paused].contains(run.status) { run.status = .awaitingAllow }
            for i in run.items.indices where run.items[i].phase == .running {
                run.items[i].phase = .waiting
                run.items[i].events.append(FabEvent(at: now(), text: "restart"))
            }
            runs[flow] = run
            versions[flow, default: 0] += 1
        }
        persist()
    }

    func changed(_ flow: String, since: Int) async -> Int {
        let token = UUID()
        while version(flow) <= since, !Task.isCancelled {
            await withTaskCancellationHandler {
                await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                    if Task.isCancelled { c.resume() } else { waiters[flow, default: [:]][token] = c }
                }
            } onCancel: { Task { await self.drop(flow, token) } }
        }
        return version(flow)
    }

    private func drop(_ flow: String, _ token: UUID) {
        waiters[flow]?.removeValue(forKey: token)?.resume()
        if waiters[flow]?.isEmpty == true { waiters[flow] = nil }
    }

    private func persist() {
        guard let data = try? Self.encoder.encode(runs) else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = chmod(dir.path, 0o700)
        let tmp = dir.appendingPathComponent("state.json.tmp")
        unlink(tmp.path)
        let fd = open(tmp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return }
        let ok = data.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) == $0.count }
        close(fd)
        guard ok else { unlink(tmp.path); return }
        if rename(tmp.path, file.path) != 0 { unlink(tmp.path) }
    }
}

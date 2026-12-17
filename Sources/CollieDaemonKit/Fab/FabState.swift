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
}

actor FabState {
    static let maxEvents = 500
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

    func get(_ flow: String) -> FabRunState? { runs[flow] }
    func all() -> [FabRunState] { runs.values.sorted { $0.flow < $1.flow } }
    func version(_ flow: String) -> Int { versions[flow] ?? 0 }

    func update(_ flow: String, _ change: (inout FabRunState) -> Void) {
        var run = runs[flow] ?? FabRunState(flow: flow, cwd: "", status: .off, items: [], daily: [:])
        change(&run)
        run.flow = flow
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
            let wasRunning = run.status == .running
            if wasRunning { run.status = .awaitingAllow }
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

import Foundation
import CollieCore
import CollieProtocol

struct FabFeed: Sendable {
    var source: any FabSource
    var accept: FabAccept
    var query: String
    var poll: Duration?

    init(source: any FabSource, accept: FabAccept, query: String = "", poll: Duration? = nil) {
        self.source = source; self.accept = accept; self.query = query; self.poll = poll
    }
}

extension FabRunner {
    static let defaultPoll: Duration = .seconds(300)
    static let minPoll: Duration = .seconds(30)
    static let maxBackoff: Duration = .seconds(900)

    static func interval(_ poll: Duration?) -> Duration { Swift.max(minPoll, poll ?? defaultPoll) }

    static func backoff(_ base: Duration, failures: Int) -> Duration {
        guard failures > 0 else { return base }
        let cap = Swift.max(base, maxBackoff)
        var wait = base
        for _ in 0..<Swift.min(failures, 16) {
            wait = wait + wait
            if wait >= cap { return cap }
        }
        return wait
    }

    @discardableResult
    func pause(_ flow: String) async -> Bool {
        guard await state.get(flow)?.status == .running else { return false }
        await state.update(flow) { if $0.status == .running { $0.status = .paused } }
        return true
    }

    @discardableResult
    func resume(flow: String) async -> Bool {
        guard docs[flow] != nil, await state.get(flow)?.status == .paused else { return false }
        await state.update(flow) { if $0.status == .paused { $0.status = .running } }
        await schedule(flow)
        restartTicker(flow)
        return true
    }

    func attach(_ flow: String, _ feed: FabFeed?) async {
        tickers.removeValue(forKey: flow)?.cancel()
        feeds[flow] = nil
        intakes[flow] = nil
        guard let feed else { return }
        let seen = await state.get(flow)?.seen ?? [:]
        do { intakes[flow] = try FabIntake(accept: feed.accept, seen: seen) } catch {
            await sourceFailed(flow, nil, error)
            return
        }
        feeds[flow] = feed
        await state.update(flow) { $0.sourceError = nil }
        restartTicker(flow)
    }

    func restartTicker(_ flow: String) {
        tickers.removeValue(forKey: flow)?.cancel()
        guard feeds[flow] != nil else { return }
        tickers[flow] = Task { [weak self] in await self?.ticking(flow) }
    }

    private func ticking(_ flow: String) async {
        var failures = 0
        while !Task.isCancelled, let feed = feeds[flow] {
            let healthy = await poll(flow)
            failures = healthy ? 0 : failures + 1
            await WorkLoop.nap(Self.backoff(Self.interval(feed.poll), failures: failures), on: clock)
        }
    }

    private func capped(_ flow: String) -> Bool {
        guard let doc = docs[flow], let cap = Self.cap(doc) else { return false }
        return (starts[flow]?[Self.day(host.now())] ?? 0) >= cap
    }

    private func poll(_ flow: String) async -> Bool {
        guard let feed = feeds[flow], let intake = intakes[flow] else { return true }
        await schedule(flow)
        guard await state.get(flow)?.status == .running, !capped(flow) else { return true }
        let raw: [FabItem]
        do { raw = try await feed.source.list(query: feed.query) } catch {
            await sourceFailed(flow, nil, error)
            return false
        }
        guard !Task.isCancelled, await state.get(flow)?.status == .running else { return true }
        let fresh = await intake.admit(raw)
        var admitted: [FabItem] = []
        var healthy = true
        for item in fresh {
            do {
                try await intake.claim(item, via: feed.source)
                admitted.append(item)
            } catch {
                await intake.forget(item.id)
                await sourceFailed(flow, nil, error)
                healthy = false
            }
        }
        if Task.isCancelled {
            for item in admitted { await intake.forget(item.id) }
            return true
        }
        let seen = await intake.seenVersions
        let clear = healthy
        await state.update(flow) { r in
            r.seen = seen
            if clear { r.sourceError = nil }
        }
        for item in admitted { await add(flow, item) }
        return healthy
    }
}

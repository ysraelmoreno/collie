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
    func attach(_ flow: String, _ feed: FabFeed?) async {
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
    }
}

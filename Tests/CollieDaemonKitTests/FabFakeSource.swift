import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

struct FabFakeSourceError: Error, CustomStringConvertible {
    var description: String { "source down" }
}

actor FabFakeSource: FabSource {
    struct Report: Equatable { var id: String; var event: FabStatusEvent; var word: String? }
    struct Close: Equatable { var id: String; var result: FabCloseResult }

    var items: [FabItem] = []
    var listFailures = 0
    var claimFailures = 0
    var listed = 0
    var claims: [String] = []
    var reports: [Report] = []
    var notes: [String] = []
    var closes: [Close] = []
    var relabels: [String] = []
    nonisolated let lists = Arrivals()
    nonisolated let reported = Arrivals()
    nonisolated let closed = Arrivals()

    func serve(_ items: [FabItem]) { self.items = items }
    func failList(_ n: Int) { listFailures = n }
    func failClaim(_ n: Int) { claimFailures = n }

    func discover() async throws -> FabDiscovery { FabDiscovery() }

    func list(query: String) async throws -> [FabItem] {
        listed += 1
        let fail = listFailures > 0
        if fail { listFailures -= 1 }
        let out = items
        await lists.hit()
        if fail { throw FabFakeSourceError() }
        return out
    }

    func claim(_ item: FabItem) async throws {
        if claimFailures > 0 {
            claimFailures -= 1
            throw FabFakeSourceError()
        }
        claims.append(item.id)
    }

    func report(_ item: FabItem, _ event: FabStatusEvent) async throws {
        reports.append(Report(id: item.id, event: event, word: nil))
        await reported.hit()
    }

    func report(_ item: FabItem, _ event: FabStatusEvent, word: String?) async throws {
        reports.append(Report(id: item.id, event: event, word: word))
        await reported.hit()
    }

    func report(_ item: FabItem, _ event: FabStatusEvent, word: String?, note: String) async throws {
        notes.append(note)
        reports.append(Report(id: item.id, event: event, word: word))
        await reported.hit()
    }

    func relabel(_ item: FabItem, add: [String], remove: [String]) async throws {
        relabels.append(item.id + " +" + add.joined(separator: ",") + " -" + remove.joined(separator: ","))
    }

    func close(_ item: FabItem, _ result: FabCloseResult) async throws {
        closes.append(Close(id: item.id, result: result))
        await closed.hit()
    }
}

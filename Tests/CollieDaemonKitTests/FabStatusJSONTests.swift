import Testing
import Foundation
import CollieCore
import CollieProtocol
import ColliePlugins
@testable import CollieDaemonKit

@Suite struct FabStatusJSONTests {
    private func decoded(_ v: JSONValue) throws -> FabRunStatus {
        try JSONDecoder().decode(FabRunStatus.self, from: JSONEncoder().encode(v))
    }

    private func clean(_ s: String) -> Bool { !s.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7f } }

    @Test func painelRecebeErroDaFonteContagemDoDiaRaiaELog() throws {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let today = FabRunner.day(now)
        let long = "fim\u{1b}[31m\n" + String(repeating: "y", count: 400)
        let events = (0..<12).map { FabEvent(at: now, text: "linha \($0)") } + [FabEvent(at: now, text: long)]
        let item = FabItemState(id: "i1", flow: "f", step: "build", phase: .running, attempts: [:], loops: [:], note: "n", events: events)
        let run = FabRunState(flow: "f", cwd: "/p", status: .running, items: [item], daily: ["2000-01-01": 9, today: 3],
                              sourceError: "fonte\n\u{1b}[31mcaiu " + String(repeating: "z", count: 900))
        let doc = FabDoc(name: "F", lanes: [FabLane(id: "dev", steps: ["build"])], steps: [FabStep(id: "build", kind: .human)])
        let s = try decoded(CommandRouter.fabStatusJSON(run, pending: true, doc: doc, now: now))
        #expect(s.mode == .running && s.awaitingCard, "\(s)")
        #expect(s.daily == 3, "\(s.daily)")
        let err = s.sourceError ?? ""
        #expect(err.hasPrefix("fonte") && err.count <= 300 && clean(err), "\(err)")
        let it = try #require(s.items.first)
        #expect(it.lane == "dev", "\(it.lane ?? "nil")")
        #expect(it.log.count == CommandRouter.fabStatusLogLines, "\(it.log)")
        #expect(it.log.first == "linha 5", "\(it.log)")
        let last = it.log.last ?? ""
        #expect(last.hasPrefix("fim") && last.count <= 200 && clean(last), "\(last)")
    }

    @Test func semFluxoCarregadoUsaARaiaGuardadaEDiaSemContagemEZero() throws {
        var item = FabItemState(id: "i1", flow: "f", step: "build", phase: .waiting, attempts: [:], loops: [:], events: [])
        item.lane = "qa"
        let run = FabRunState(flow: "f", cwd: "/p", status: .paused, items: [item], daily: ["2000-01-01": 9])
        let s = try decoded(CommandRouter.fabStatusJSON(run, pending: false, now: Date(timeIntervalSince1970: 1_800_000_000)))
        #expect(s.daily == 0 && s.sourceError == nil, "\(s)")
        #expect(s.items.first?.lane == "qa" && s.items.first?.log.isEmpty == true, "\(s.items)")
    }
}

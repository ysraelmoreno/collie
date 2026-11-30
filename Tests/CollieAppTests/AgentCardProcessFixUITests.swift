import Testing
import Foundation
import CollieProtocol
@testable import CollieCore
import CollieClient
@testable import CollieApp

private let pad = UUID()
private let alpha = UUID()
private let t0 = Date(timeIntervalSince1970: 2_100_000)

private func process(show: String = #"["state","port","log"]"#) -> String {
    #"{"v":1,"kind":"process","title":"Web","app":"web","logLines":5,"show":\#(show),"actions":["process.start","process.stop","open-url"]}"#
}
private func item(_ status: AgentCardProcessStatus?, spec raw: String = process()) throws -> AgentCardFloat.Item {
    let f = AgentCardFrame(id: UUID(), createdBy: alpha, creatorName: "agente", paddock: pad, createdAt: t0, spec: raw, process: status)
    return try #require(AgentCardFloat.make(frames: [f], terminals: [], expanded: []).first)
}
private func approved(_ phase: AgentCardProcessStatus.Phase) -> AgentCardProcessStatus {
    AgentCardProcessStatus(approval: .approved, phase: phase, reason: phase == .failed ? "exit 1" : nil, port: 5173, restartable: true)
}
private let reply: JSONValue = .object(["ok": .bool(true), "url": .string("http://127.0.0.1:5173")])
private let gone = tr("o App não está mais no ar", "the App is no longer running")

/// cd4-3: the slice-4 review fixes in the app: the open after the daemon's reply decided again with the card as it is
/// now, and the port only while the service is starting or running.
@MainActor @Suite struct AgentCardProcessFixTestsUI {
    // MARK: 3. open after the reply

    @Test func aCardClosedBetweenTheClickAndTheReplyOpensNothing() {
        var opened = 0
        let line = AgentCardFloat.openAfterReply(reply, current: nil) { _ in opened += 1 }
        #expect(opened == 0)
        #expect(line == gone)
    }

    @Test func anAppNoLongerRunningWhenTheReplyComesOpensNothing() throws {
        for s in [approved(.stopped), approved(.failed), approved(.starting),
                  AgentCardProcessStatus(approval: .pending), AgentCardProcessStatus(approval: .missing)] {
            var opened = 0
            let line = AgentCardFloat.openAfterReply(reply, current: try item(s)) { _ in opened += 1 }
            #expect(opened == 0 && line == gone, "\(s)")
        }
    }

    @Test func anAppStillRunningOpensOnceAndOnlyTheLoopbackURL() throws {
        var opened: [URL] = []
        let line = AgentCardFloat.openAfterReply(reply, current: try item(approved(.running))) { opened.append($0) }
        #expect(line == nil)
        #expect(opened.map(\.absoluteString) == ["http://127.0.0.1:5173"])
        var again = 0
        let bad: JSONValue = .object(["url": .string("http://example.com")])
        #expect(AgentCardFloat.openAfterReply(bad, current: try item(approved(.running))) { _ in again += 1 } != nil)
        #expect(again == 0)
    }

    // MARK: 4. the port

    @Test func thePortShowsOnlyWhileStartingOrRunning() throws {
        let p = try #require(try item(nil).spec?.process)
        #expect(AgentCardFloat.portText(p, approved(.stopped)) == nil)
        #expect(AgentCardFloat.portText(p, approved(.failed)) == nil)
        #expect(AgentCardFloat.portText(p, approved(.starting)) != nil)
        #expect(AgentCardFloat.portText(p, approved(.running))?.contains("5173") == true)
        let hidden = try #require(try item(nil, spec: process(show: #"["state"]"#)).spec?.process)
        #expect(AgentCardFloat.portText(hidden, approved(.running)) == nil)
    }
}

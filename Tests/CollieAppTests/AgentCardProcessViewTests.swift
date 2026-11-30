import Testing
import Foundation
import AppKit
import SwiftUI
import CollieProtocol
@testable import CollieCore
import CollieClient
@testable import CollieApp

private let pad = UUID()
private let alpha = UUID()
private let t0 = Date(timeIntervalSince1970: 2_000_000)
private let allActions = #"["process.start","process.stop","process.restart","open-url","dismiss"]"#

private func term(_ id: UUID, _ name: String) -> TerminalRecord {
    TerminalRecord(id: id, name: name, preset: .shell, command: nil, cwd: "/tmp", isShepherd: false)
}
private func spec(actions: String = allActions, logLines: Int = 20) -> String {
    #"{"v":1,"kind":"process","title":"Web","app":"web","logLines":\#(logLines),"actions":\#(actions)}"#
}
private func item(_ status: AgentCardProcessStatus?, spec raw: String = spec(), collapsed: Bool = false) throws -> AgentCardFloat.Item {
    let f = AgentCardFrame(id: UUID(), createdBy: alpha, creatorName: "agente", paddock: pad, createdAt: t0, spec: raw, process: status)
    var i = try #require(AgentCardFloat.make(frames: [f], terminals: [term(alpha, "a")], expanded: []).first)
    i.collapsed = collapsed
    return i
}
private func approved(_ phase: AgentCardProcessStatus.Phase, restartable: Bool = true) -> AgentCardProcessStatus {
    AgentCardProcessStatus(approval: .approved, phase: phase, reason: phase == .failed ? "exit 1" : nil, port: 5173,
                           log: ["vite ready", "GET /"], restartable: restartable)
}
/// The drawn buttons by action (`b[a]`: nil not drawn, else enabled).
private struct Drawn {
    let list: [(action: AgentCardAction, enabled: Bool)]
    subscript(_ a: AgentCardAction) -> Bool? { list.first { $0.action == a }?.enabled }
    var actions: [AgentCardAction] { list.map(\.action) }
}
private func buttons(_ i: AgentCardFloat.Item) throws -> Drawn {
    Drawn(list: AgentCardFloat.processButtons(try #require(i.spec?.process), i.process))
}
private let processActions: [AgentCardAction] = [.processStart, .processStop, .processRestart, .openAppURL]

@MainActor private func render(_ item: AgentCardFloat.Item) -> CGSize {
    let host = NSHostingView(rootView: AgentCardView(item: item, side: .right, onToggle: {}, send: { _ in nil }, dismiss: {}))
    let size = host.fittingSize
    host.frame = CGRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    host.display()
    return size
}

/// cd4-2: the `kind: "process"` card in the app (state, log, start/stop/restart/open).
@MainActor @Suite(.appPT) struct AgentCardProcessViewTests {
    @Test func eachApprovalDrawsItsTextAndNoProcessButtonOutsideApproved() throws {
        let cases: [(AgentCardProcessStatus.Approval, String)] = [
            (.pending, "aguardando aprovação do dono"), (.missing, "App web não encontrado"), (.noService, "o App não declara serviço"),
        ]
        for (a, text) in cases {
            let s = AgentCardProcessStatus(approval: a, phase: .running, restartable: true)
            #expect(AgentCardFloat.statusLine(s, app: "web") == text)
            let i = try item(s)
            let b = try buttons(i)
            for pa in processActions { #expect(b[pa] == nil, "\(a): \(pa) drawn") }
            #expect(b[.dismiss] == true)
            guard case .refused = AgentCardFloat.act(item: i, node: "actions", touch: .process("process.start")) else {
                Issue.record("\(a): process.start sent"); continue
            }
        }
        // not resolved yet: no process button either
        #expect(try buttons(item(nil)).actions.allSatisfy { !AgentCardFloat.isProcessAction($0) })
    }

    @Test func buttonsEnabledByPhase() throws {
        // phase → (start, stop, restart, open)
        let table: [(AgentCardProcessStatus.Phase, [Bool])] = [
            (.stopped, [true, false, false, false]),
            (.starting, [false, true, false, false]),
            (.running, [false, true, true, true]),
            (.failed, [true, false, false, false]),
        ]
        for (phase, want) in table {
            let b = try buttons(item(approved(phase)))
            #expect(processActions.map { b[$0] } == want.map(Optional.some), "\(phase)")
            for (a, ok) in zip(processActions, want) {
                #expect(AgentCardFloat.allowed(a, approved(phase)) == ok, "\(phase) \(a)")
            }
        }
    }

    @Test func restartAbsentWithoutRestartable() throws {
        let b = try buttons(item(approved(.running, restartable: false)))
        #expect(b[.processRestart] == nil)
        #expect(b[.processStop] == true)
        #expect(!AgentCardFloat.allowed(.processRestart, approved(.running, restartable: false)))
        // only the spec's actions: none the spec left out
        let few = try buttons(item(approved(.running), spec: spec(actions: #"["process.stop"]"#)))
        #expect(few.actions == [.processStop])
    }

    @Test func processStartBecomesADaemonRequest() throws {
        let i = try item(approved(.stopped))
        #expect(AgentCardFloat.act(item: i, node: "actions", touch: .process("process.start"))
                == .send(.init(id: i.id, node: "actions", action: "process.start", button: nil, values: nil)))
        let r = try item(approved(.running))
        #expect(AgentCardFloat.act(item: r, node: "actions", touch: .process("open-url"))
                == .send(.init(id: r.id, node: "actions", action: "open-url", button: nil, values: nil)))
        // not allowed by the phase: refused, not sent
        guard case .refused = AgentCardFloat.act(item: r, node: "actions", touch: .process("process.start")) else {
            Issue.record("start sent while running"); return
        }
    }

    @Test func openReplyOutsideLoopbackIsRefusedBeforeOpening() throws {
        #expect(AgentCardFloat.openReply(.object(["ok": .bool(true), "url": .string("http://127.0.0.1:5173/")]))
                == .local(.open(try #require(URL(string: "http://127.0.0.1:5173/")))))
        for bad in ["http://evil.com/", "http://127.0.0.1@evil.com/", "file:///etc/passwd", "javascript:alert(1)"] {
            guard case .refused = AgentCardFloat.openReply(.object(["url": .string(bad)])) else { Issue.record("opened \(bad)"); continue }
        }
        guard case .refused = AgentCardFloat.openReply(nil) else { Issue.record("opened nothing"); return }
        guard case .refused = AgentCardFloat.openReply(.object(["ok": .bool(true)])) else { Issue.record("opened no url"); return }
    }

    @Test func logWithBidiAndControlIsDrawnClean() throws {
        let raw = AgentCardProcessStatus(approval: .approved, phase: .running,
                                         log: ["ok \u{202E}gnp.exe\u{202C}", "a\u{0007}b\u{001B}[31mred", "x\ny", "last"])
        let text = AgentCardFloat.logBlock(raw, lines: 20)
        for bad in ["\u{202E}", "\u{202C}", "\u{0007}", "\u{001B}"] { #expect(!text.contains(bad)) }
        #expect(text.split(separator: "\n").count == 4)
        // at most logLines
        #expect(AgentCardFloat.logBlock(raw, lines: 2).split(separator: "\n").map(String.init).last == "last")
        #expect(AgentCardFloat.logBlock(raw, lines: 2).split(separator: "\n").count == 2)
        #expect(AgentCardFloat.logBlock(raw, lines: 0).isEmpty)
        #expect(render(try item(raw)).height > 0)
    }

    @Test func rendersAProcessCardInEachPhase() throws {
        var states: [AgentCardProcessStatus?] = AgentCardProcessStatus.Phase.allCases.map { approved($0) }
        states += [nil, .init(approval: .pending), .init(approval: .missing), .init(approval: .noService)]
        let big = AgentCardProcessStatus(approval: .approved, phase: .running,
                                         log: Array(repeating: String(repeating: "x", count: 290), count: 50))
        states.append(big)
        for s in states {
            let size = render(try item(s, spec: spec(logLines: 50)))
            #expect(size.width > 0 && size.height > 0, "\(String(describing: s))")
            #expect(render(try item(s, collapsed: true)).height > 0)
        }
        #expect(AgentCardCodeNode.usesTextView(AgentCardFloat.logBlock(big, lines: 50)))
    }

    @Test func pillShowsThePhase() throws {
        #expect(try item(approved(.running)).pillText == "Web · no ar · agente")
        #expect(try item(approved(.stopped)).pillText == "Web · parado · agente")
        #expect(try item(.init(approval: .pending)).pillText == "Web · aguardando aprovação · agente")
        #expect(try item(.init(approval: .missing)).accessibilityLabel.contains("App não encontrado"))
        // a kind: "card" pill has no phase
        let f = AgentCardFrame(id: UUID(), createdBy: alpha, creatorName: "agente", paddock: pad, createdAt: t0,
                               spec: #"{"v":1,"kind":"card","title":"CI","nodes":[{"id":"t","type":"text","text":"oi"}]}"#,
                               process: approved(.running))
        let c = try #require(AgentCardFloat.make(frames: [f], terminals: [], expanded: []).first)
        #expect(c.pillText == "CI · agente" && c.process == nil)
    }

    @Test func phaseHasWordsAndAThemeColorPerState() {
        var words: Set<String> = []
        for p in AgentCardProcessStatus.Phase.allCases { words.insert(AgentCardFloat.phaseText(approved(p))) }
        for a in AgentCardProcessStatus.Approval.allCases where a != .approved { words.insert(AgentCardFloat.phaseText(.init(approval: a))) }
        #expect(words.count == 7)
        #expect(AgentCardProcessView.color(approved(.running)) != AgentCardProcessView.color(approved(.failed)))
        #expect(AgentCardProcessView.color(.init(approval: .pending)) == .collieAttention)
    }
}

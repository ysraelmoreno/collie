import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private func tmpRoot() -> URL {
    let u = FileManager.default.temporaryDirectory.appendingPathComponent("wrap-unit-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

/// The pure wrap (`OutputLayers.wrap`) against a real store.
@Suite struct OutputWrapUnitTests {
    @Test func belowTheBudgetTheTextIsUntouchedAndNothingIsStored() {
        let root = tmpRoot(), p = UUID()
        let text = String(repeating: "a", count: 1500 * 4)   // exactly 1500 tokens
        #expect(OutputLayers.wrap(text, source: "check", paddock: p, budget: 1500, store: ResultStore(root: root)) == text)
        #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("results").path))
    }
    @Test func aboveTheBudgetItIsSummaryPlusFooterAndTheOriginalIsRecoverable() throws {
        let root = tmpRoot(), p = UUID(), store = ResultStore(root: root)
        let text = (1...300).map { "row \($0) with some words" }.joined(separator: "\n")
        let w = try #require(OutputLayers.wrapped(text, source: "work.list", paddock: p, budget: 1500, store: store))
        #expect(ContextBudget.tokens(w.text) <= 1500)
        #expect(w.text.hasSuffix(OutputLayers.footer(ref: w.ref)))
        #expect(w.text.hasPrefix("row 1 with some words"))
        guard case .found(let r) = store.get(w.ref.id, paddock: p) else { Issue.record("not stored"); return }
        #expect(r.full == text && r.source == "work.list")
        // R1: a `check` keeps its newest lines, right above the footer
        let c = try #require(OutputLayers.wrapped(text, source: "check", paddock: p, budget: 1500, store: store))
        #expect(c.text.hasSuffix("row 300 with some words\n" + OutputLayers.footer(ref: c.ref)))
    }
    @Test func aStoreThatFailsNeverLosesTheOutput() throws {
        let file = tmpRoot().appendingPathComponent("not-a-dir")
        try Data("x".utf8).write(to: file)
        let text = String(repeating: "b", count: 20_000)
        #expect(OutputLayers.wrap(text, source: "check", paddock: UUID(), budget: 1500, store: ResultStore(root: file)) == text)
    }
}

/// The wrap through a real daemon: C2 and the contract's rules (always on, paddock, `--json`, MCP fields, no loop).
@Suite(.serialized, .daemonPt) struct OutputWrapTests {
    private func compact(_ v: JSONValue?) -> String { CommandRouter.clientText(v ?? .null) }

    /// D9: `context.budget: false` in `collie-work.json` is no switch any more: a big read is still wrapped.
    @Test func aProjectFalseKeyNoLongerTurnsTheWrapOff() async throws {
        try await withWrapEnv(projectKey: false) { e in
            let o = wrapObj(try await wrapCall(e, e.a, "lot.board"))
            #expect(o["truncated"] == .bool(true) && ResultRef(id: wrapStr(o["ref"]) ?? "").isValid, "\(o)")
        }
    }
    @Test func aBigReadIsSummaryFooterAndRef() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let admin = try await wrapAdmin((e.d, e.p), "lot.board", ["lot": .string("L")]).result ?? .null
            let r = try await wrapCall(e, e.a, "lot.board")
            let o = wrapObj(r)
            let ref = try #require(wrapStr(o["ref"]))
            let text = try #require(wrapStr(o["output"]))
            #expect(o["truncated"] == .bool(true) && ResultRef(id: ref).isValid)
            #expect(text.hasSuffix(OutputLayers.footer(ref: ResultRef(id: ref))))
            #expect(ContextBudget.tokens(text) <= ContextBudget.limit(.commandOutput))
            // R2: the stored text is pretty JSON, one key per line, so it pages by lines
            let pretty = CommandRouter.clientText(admin, pretty: true)
            #expect(pretty.split(separator: "\n").count > 20)
            let lines = try await wrapCall(e, e.a, "result.get", ["id": .string(ref), "layer": .string("full"), "lines": .string("1:3")])
            #expect(wrapStr(wrapObj(lines)["output"]) == pretty.split(separator: "\n", omittingEmptySubsequences: false).prefix(3).joined(separator: "\n"))
            let index = try await wrapCall(e, e.a, "result.get", ["id": .string(ref), "layer": .string("index")])
            #expect((wrapStr(wrapObj(index)["output"]) ?? "").split(separator: "\n").count > 1)
            // R3: an array keeps its data beside the summary
            #expect(o["items"] == admin)
        }
    }
    @Test func aReadBelowTheBudgetIsNotWrapped() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let r = try await wrapCall(e, e.a, "lot.board", ["limit": .number(1)])
            if case .array(let rows)? = r.result { #expect(rows.count == 1) } else { Issue.record("expected the plain array: \(String(describing: r.result))") }
        }
    }
    @Test func jsonTrueIsNeverWrapped() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let baseline = try await wrapAdmin((e.d, e.p), "lot.board", ["lot": .string("L")])
            let r = try await wrapCall(e, e.a, "lot.board", ["json": .bool(true)])
            #expect(r.result == baseline.result)
            #expect(wrapObj(r)["ref"] == nil)
        }
    }
    @Test func aTerminalWithoutAPaddockIsNeverWrapped() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let baseline = try await wrapAdmin((e.d, e.p), "lot.board", ["lot": .string("L")])
            let r = try await wrapCall(e, e.pasture, "lot.board")
            #expect(r.ok && r.result == baseline.result)
        }
    }
    @Test func theAppIsNeverWrapped() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let r = try await wrapAdmin((e.d, e.p), "lot.board", ["lot": .string("L")])
            if case .array? = r.result {} else { Issue.record("admin read must stay as it is: \(String(describing: r.result))") }
        }
    }
    @Test func resultGetIsNeverWrappedAgain() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let put = try await wrapCall(e, e.a, "result.put", ["source": .string("collie_run"), "text": .string(String(repeating: "word and more\n", count: 3000))])
            let ref = try #require(wrapStr(wrapObj(put)["ref"]))
            for layer in ["index", "summary", "full"] {
                let r = try await wrapCall(e, e.a, "result.get", ["id": .string(ref), "layer": .string(layer)])
                #expect(wrapObj(r)["ref"] == nil && wrapObj(r)["truncated"] == nil, "\(layer)")
            }
        }
    }
    @Test func aWriteIsNeverWrapped() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let big = String(repeating: "x ", count: 3000)   // a write that echoes a lot is still a write
            let r = try await wrapCall(e, e.a, "lot.post", ["kind": .string("status"), "text": .string(big)])
            #expect(wrapObj(r)["ref"] == nil && wrapObj(r)["truncated"] == nil)
        }
    }
    @Test func bothCasesLeaveAMetricLine() async throws {
        try await withWrapEnv(projectKey: true) { e in
            _ = try await wrapCall(e, e.a, "lot.board")                              // wrapped
            _ = try await wrapCall(e, e.a, "lot.board", ["limit": .number(1)])       // below the budget
            let lines = wrapMetricLines(e.p).filter { ($0["source"] as? String) == "lot.board" }
            #expect(lines.count == 2)
            #expect(lines.map { $0["wrapped"] as? Bool } == [true, false])
            #expect(lines.allSatisfy { $0["budgetOn"] as? Bool == true && $0["channel"] as? String == "commandOutput" && $0["text"] == nil })
            #expect((lines[0]["bytesOut"] as? Int ?? .max) < (lines[0]["bytesIn"] as? Int ?? 0))
        }
        try await withWrapEnv(projectKey: false) { e in   // D9: the retired key changes nothing, the engine stays on
            _ = try await wrapCall(e, e.a, "lot.board")
            let lines = wrapMetricLines(e.p).filter { ($0["source"] as? String) == "lot.board" }
            #expect(lines.count == 1 && lines[0]["wrapped"] as? Bool == true && lines[0]["budgetOn"] as? Bool == true)
        }
    }
}

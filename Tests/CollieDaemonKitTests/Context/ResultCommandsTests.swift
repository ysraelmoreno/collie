import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@Suite(.serialized, .daemonPt) struct ResultCommandsTests {
    private let bigText = (1...120).map { i in i % 10 == 0 ? "## Section \(i)" : "line \(i): some output text that is long enough to count" }.joined(separator: "\n")

    private func put(_ e: WrapEnv, _ t: WrapTerm, _ text: String? = nil) async throws -> (ref: String, r: Response) {
        let r = try await wrapCall(e, t, "result.put", ["source": .string("collie_run"), "text": .string(text ?? bigText)])
        return (wrapStr(wrapObj(r)["ref"]) ?? "", r)
    }
    private func out(_ r: Response) -> String { wrapStr(wrapObj(r)["output"]) ?? "<\(r)>" }

    @Test func putThenGetAllThreeLayers() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let (ref, r) = try await put(e, e.a)
            #expect(ResultRef(id: ref).isValid, "\(r)")
            #expect(wrapStr(wrapObj(r)["footer"])?.contains("collie result get \(ref)") == true)
            #expect(ContextBudget.tokens(wrapStr(wrapObj(r)["summary"]) ?? "") <= ContextBudget.limit(.commandOutput))
            let summary = out(try await wrapCall(e, e.a, "result.get", ["id": .string(ref)]))
            #expect(summary == wrapStr(wrapObj(r)["summary"]))
            let index = out(try await wrapCall(e, e.a, "result.get", ["id": .string(ref), "layer": .string("index")]))
            #expect(index.contains("## Section 10"))
            let full = out(try await wrapCall(e, e.a, "result.get", ["id": .string(ref), "layer": .string("full")]))
            #expect(full.hasPrefix("line 1: ") && (full.contains("lines in all") || full.contains("linhas")))   // above the budget: head + how to ask for more
        }
    }
    @Test func linesSliceTheFullLayer() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let (ref, _) = try await put(e, e.a)
            let got = out(try await wrapCall(e, e.a, "result.get", ["id": .string(ref), "layer": .string("full"), "lines": .string("3:5")]))
            #expect(got == "line 3: some output text that is long enough to count\nline 4: some output text that is long enough to count\nline 5: some output text that is long enough to count")
            let past = out(try await wrapCall(e, e.a, "result.get", ["id": .string(ref), "layer": .string("full"), "lines": .string("500:510")]))
            #expect(past.contains("120"))
        }
    }
    /// P2 through the daemon: `--bytes` reads the stored full layer of a one-line result, and only with `--layer full`.
    @Test func bytesReadTheStoredOneLineResult() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let one = String(repeating: "0123456789", count: 15_500)
            let (ref, _) = try await put(e, e.a, one)
            let p = out(try await wrapCall(e, e.a, "result.get", ["id": .string(ref), "layer": .string("full"), "bytes": .string("100001:100010")]))
            #expect(p.hasPrefix("0123456789\n… bytes 100001-100010 of 155000") || p.hasPrefix("0123456789\n… bytes 100001-100010 de 155000"), "\(p)")
            #expect(try await wrapCall(e, e.a, "result.get", ["id": .string(ref), "bytes": .string("1:5")]).error?.code == .invalidArgs)
            #expect(try await wrapCall(e, e.a, "result.get", ["id": .string(ref), "layer": .string("full"), "bytes": .string("1:5"), "lines": .string("1:1")]).error?.code == .invalidArgs)
        }
    }
    /// D9 residual: each index entry names its line's bytes, and `--bytes a:b` reads that line back.
    @Test func indexEntriesCarryByteOffsetsTheFullLayerReads() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let (ref, _) = try await put(e, e.a)
            let index = out(try await wrapCall(e, e.a, "result.get", ["id": .string(ref), "layer": .string("index")]))
            let first = try #require(index.split(separator: "\n").first { $0.hasSuffix("## Section 10") })
            #expect(first.hasPrefix("["), "\(index)")
            let range = String(first.dropFirst().prefix { $0 != "]" })
            let page = out(try await wrapCall(e, e.a, "result.get", ["id": .string(ref), "layer": .string("full"), "bytes": .string(range)]))
            #expect(page.hasPrefix("## Section 10\n"), "\(page)")
        }
    }
    /// The offsets are the untrimmed line's, in UTF-8 bytes, entries matched in order (the same text twice: each its own line).
    @Test func indexOffsetsCountBytesAndKeepTheOrder() {
        let full = "é\n  ## A\nx\n## A"
        #expect(CommandRouter.indexLayer(full, index: ["## A", "## A"]) == "[4:9] ## A\n[13:16] ## A")
        let long = String(repeating: "a", count: 9_000)
        #expect(CommandRouter.indexLayer(long, index: [String(long.prefix(120))]) == "[1:\(CommandRouter.resultBytesMax)] " + long.prefix(120))
    }
    /// P8: a page boundary inside a multibyte character never breaks it, at either end, and the footer's next pages tile
    /// the text exactly; any start, even mid-character, gives no U+FFFD.
    @Test func bytePagesNeverSplitACharacterAndTile() {
        let full = String(repeating: "aé😀中", count: 9_000)   // 1 + 2 + 4 + 3 bytes: a boundary falls mid-character
        for a in 1...10 {
            let p = CommandRouter.bytePage(full, a...(a + 5_000))
            #expect(!p.contains("\u{FFFD}"), "start \(a)")
        }
        var got = "", at = 1
        while true {
            let p = CommandRouter.bytePage(full, at...(at + 4_999))
            guard let cut = p.range(of: "\n… bytes", options: .backwards) else { Issue.record("no footer: \(p.suffix(80))"); break }
            got += p[..<cut.lowerBound]
            #expect(!p.contains("\u{FFFD}"))
            guard let next = p.range(of: "--bytes ").map({ p[$0.upperBound...].prefix { $0.isNumber } }), let n = Int(next) else { break }
            at = n
        }
        #expect(got == full)
    }
    @Test func unknownAndForeignRefsReadTheSame() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let (ref, _) = try await put(e, e.a)
            let foreign = try await wrapCall(e, e.b, "result.get", ["id": .string(ref)])
            let unknown = try await wrapCall(e, e.a, "result.get", ["id": .string("r-00000000")])
            #expect(foreign.error?.code == .invalidArgs && unknown.error?.code == .invalidArgs)
            #expect(foreign.error?.message == unknown.error?.message)
            #expect(foreign.error?.message.contains("not found") == true || foreign.error?.message.contains("não encontrado") == true)
            #expect(try await wrapCall(e, e.a, "result.get", ["id": .string("../../x")]).error?.code == .invalidArgs)
        }
    }
    @Test func pastureAndAdminHaveNoResults() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let (ref, _) = try await put(e, e.a)
            let past = try await wrapCall(e, e.pasture, "result.get", ["id": .string(ref)])
            #expect(past.error?.code == .invalidArgs)
            #expect(try await wrapCall(e, e.pasture, "result.put", ["source": .string("x"), "text": .string("y")]).error?.code == .invalidArgs)
            #expect(try await wrapAdmin((e.d, e.p), "result.get", ["id": .string(ref)]).error?.code == .invalidArgs)
            #expect(try await wrapAdmin((e.d, e.p), "result.put", ["source": .string("x"), "text": .string("y")]).error?.code == .invalidArgs)
        }
    }
    @Test func badArgumentsAreInvalidArgs() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let (ref, _) = try await put(e, e.a)
            func code(_ a: [String: JSONValue]) async throws -> ErrorCode? {
                var args = a; args["id"] = .string(ref)
                return try await wrapCall(e, e.a, "result.get", args).error?.code
            }
            #expect(try await code(["layer": .string("xyz")]) == .invalidArgs)
            #expect(try await code(["layer": .string("full"), "lines": .string("5:2")]) == .invalidArgs)
            #expect(try await code(["layer": .string("full"), "lines": .string("0:2")]) == .invalidArgs)
            #expect(try await code(["layer": .string("full"), "lines": .string("1:401")]) == .invalidArgs)
            #expect(try await code(["layer": .string("full"), "lines": .string("1:400")]) == nil)
            #expect(try await code(["layer": .string("summary"), "lines": .string("1:2")]) == .invalidArgs)
            #expect(try await code(["layer": .string("full"), "lines": .string("a:b")]) == .invalidArgs)
        }
    }
    /// D9: `result.put` is always open; the retired `context.budget: false` no longer refuses it.
    @Test func putIsOpenWhateverTheProjectFileSays() async throws {
        try await withWrapEnv(projectKey: false) { e in
            let r = try await put(e, e.a)
            #expect(ResultRef(id: r.ref).isValid && wrapObj(r.r)["disabled"] == nil, "\(r.r)")
        }
    }
    @Test func putRecordsOneMetricLineWithoutText() async throws {
        try await withWrapEnv(projectKey: true) { e in
            let (ref, _) = try await put(e, e.a)
            let lines = wrapMetricLines(e.p).filter { ($0["source"] as? String) == "collie_run" }
            #expect(lines.count == 1 && lines[0]["ref"] as? String == ref && lines[0]["wrapped"] as? Bool == true && lines[0]["budgetOn"] as? Bool == true)
            #expect(!lines[0].keys.contains("text"))
        }
    }
    @Test func theCatalogHasGetForMCPAndPutOnlyOnTheCLI() {
        #expect(Commands.all.first { $0.name == "result.get" }?.mcpName == "result_get")
        let names = MCPSchema.tools().compactMap { t -> String? in if case .object(let o) = t, case .string(let n)? = o["name"] { n } else { nil } }
        #expect(names.contains("result_get") && !names.contains("result_put"))
        #expect(Commands.all.first { $0.name == "result.put" }?.exposedToMCP == false)
    }
}

/// The full layer, pure: R1 (a `check` keeps its tail) and R2 (a range never passes the budget in bytes).
@Suite struct FullLayerTests {
    private let lines = (1...300).map { "line \($0) with some words in it" }.joined(separator: "\n")
    private var cap: Int { ContextBudget.bytes(.commandOutput) }

    @Test func unrangedHeadByDefaultTailForCheck() {
        let head = CommandRouter.fullLayer(lines, nil)
        #expect(head.hasPrefix("line 1 with") && head.utf8.count <= cap)
        let tail = CommandRouter.fullLayer(lines, nil, tail: true)
        #expect(tail.hasSuffix("line 300 with some words in it") && tail.utf8.count <= cap)
        #expect(tail.contains("300 lines in all") || tail.contains("300 linhas"))
    }
    @Test func aRangeOfHugeLinesIsCappedInBytes() {
        let huge = (1...5).map { _ in String(repeating: "x", count: 100_000) }.joined(separator: "\n")
        let got = CommandRouter.fullLayer(huge, 1...5)
        #expect(got.utf8.count <= cap)
        let kept = got.split(separator: "\n").first.map { $0.utf8.count } ?? 0
        #expect(got.contains("--bytes \(kept + 1):"), "\(got.suffix(200))")   // P2: the cut says where the rest is, in bytes
    }

    /// P2 (watch 2026-12-19): a 155 KB result on one line. `--layer full` and `--lines` name `--bytes`, and the pages
    /// `--bytes` gives, put together, are the original byte for byte (multi-byte characters across page edges included).
    @Test func bytePagesGiveBackEveryByteOfOneHugeLine() throws {
        let one = String((0..<155_000).map { i -> Character in i % 997 == 0 ? "é" : i % 1499 == 0 ? "🐑" : "a" })
        let full = CommandRouter.fullLayer(one, nil)
        #expect(full.utf8.count <= cap && full.contains("--bytes"), "\(full.suffix(200))")
        #expect(CommandRouter.fullLayer(one, 1...1).contains("--bytes"))
        var got = Data(), next = 1, calls = 0
        while calls < 200 {
            calls += 1
            let page = CommandRouter.bytePage(one, try CommandRouter.parseBytes("\(next):\(next + CommandRouter.resultBytesMax - 1)"))
            #expect(page.utf8.count <= cap)
            let cut = try #require(page.range(of: "\n… bytes ", options: .backwards))
            got.append(Data(page[..<cut.lowerBound].utf8))
            let foot = String(page[cut.upperBound...])
            #expect(foot.contains("of \(one.utf8.count)") || foot.contains("de \(one.utf8.count)"), "\(foot)")
            guard let n = foot.firstMatch(of: #/--bytes (\d+):/#) else { break }
            next = Int(n.1)!
        }
        #expect(got == Data(one.utf8), "\(got.count) of \(one.utf8.count) bytes in \(calls) calls")
    }
    @Test func bytesArgumentsAreChecked() {
        #expect(throws: ProtocolError.self) { try CommandRouter.parseBytes("0:5") }
        #expect(throws: ProtocolError.self) { try CommandRouter.parseBytes("9:5") }
        #expect(throws: ProtocolError.self) { try CommandRouter.parseBytes("1:\(CommandRouter.resultBytesMax + 1)") }
        #expect(CommandRouter.bytePage("abc", 10...12).contains("3"))
    }
}

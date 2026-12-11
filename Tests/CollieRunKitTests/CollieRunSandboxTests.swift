import Testing
import Foundation
import os
import CollieProtocol
@testable import CollieRunKit

private final class Box {}

/// `collie`, built with the tests (`swift test` builds every product): next to the test bundle, else `.build/debug`.
private let collie: URL = {
    let dir = Bundle(for: Box.self).bundleURL.deletingLastPathComponent()
    if FileManager.default.isExecutableFile(atPath: dir.appendingPathComponent("collie").path) { return dir.appendingPathComponent("collie") }
    return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/debug/collie")
}()

/// The fake `Client`: every binding call, in order.
private final class Calls: Sendable {
    private let list = OSAllocatedUnfairLock<[(String, [String: JSONValue])]>(initialState: [])
    func add(_ c: String, _ a: [String: JSONValue]) { list.withLock { $0.append((c, a)) } }
    var commands: [String] { list.withLock { $0.map(\.0) } }
    var args: [[String: JSONValue]] { list.withLock { $0.map(\.1) } }
}

private let readOnly = ReadOnlyAPI.specs(Commands.all, shepherd: false)
private let never: Sandbox.Alarm = { _, _ in }

private func run(_ code: String, specs: [CommandSpec] = readOnly, shepherd: Bool = false, limits: Sandbox.Limits = .init(), alarm: @escaping Sandbox.Alarm = never,
                 calls: Calls = Calls(),
                 answer: @escaping @Sendable (String, [String: JSONValue]) throws -> JSONValue = { _, _ in .null }) async -> Sandbox.Outcome {
    await Sandbox.run(code: code, specs: specs, shepherd: shepherd, executable: collie, limits: limits, alarm: alarm) { c, a in
        calls.add(c, a)
        return try answer(c, a)
    }
}

/// The run's `value`, decoded.
private func value(_ o: Sandbox.Outcome) -> Any? {
    ((try? JSONSerialization.jsonObject(with: Data(o.text.utf8))) as? [String: Any])?["value"]
}

/// cr-2: `collie_run`'s sandbox (docs/superpowers/specs/collie-run/cr-2.md), with a fake binding and an injected alarm.
@Suite struct CollieRunSandboxTests {
    @Test func awaitChainsTwoCallsInOneRun() async {
        let calls = Calls()
        let o = await run("const hits = await collie.memory.search({ query: 'loop' });\nconst m = await collie.memory.get({ id: hits[0].id });\nreturn m.title",
                          calls: calls, answer: { c, a in
            c == "memory.search" ? .array([.object(["id": .string("ab12cd34")])]) : .object(["title": .string("T"), "id": a["id"] ?? .null])
        })
        #expect(o.text == #"{"calls":2,"logs":[],"value":"T"}"#, "\(o)")
        #expect(!o.isError)
        #expect(calls.commands == ["memory.search", "memory.get"])
        #expect(calls.args.last?["id"] == .string("ab12cd34"))
    }

    /// The measure: `fetched` counts what the bindings returned, which stays in the sandbox; `record` writes one line.
    @Test func measuresFetchedBytesAndRecordsOneLine() async throws {
        let big = String(repeating: "x", count: 5_000)
        let o = await run("const a = await collie.memory.list({}); const b = await collie.memory.list({}); return a.length + b.length",
                          answer: { _, _ in .string(big) })
        #expect(o.calls == 2)
        #expect(o.fetched > 10_000 && o.text.utf8.count < 100, "\(o)")
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("collie-run-\(UUID())/m.jsonl")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        Sandbox.record(o, to: file, at: Date(timeIntervalSince1970: 7))
        Sandbox.record(o, to: file, at: Date(timeIntervalSince1970: 8))
        let lines = try String(contentsOf: file, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 2)
        let first = try #require(try JSONSerialization.jsonObject(with: Data(lines[0].utf8)) as? [String: Any])
        #expect(first["at"] as? Int == 7 && first["ok"] as? Bool == true && first["calls"] as? Int == 2)
        #expect(first["fetched"] as? Int == o.fetched && first["returned"] as? Int == o.text.utf8.count)
    }

    @Test func forbiddenGlobalsAreUndefined() async {
        let names = ["fetch", "XMLHttpRequest", "WebSocket", "require", "module", "exports", "process", "setTimeout", "setInterval",
                     "setImmediate", "importScripts", "Deno", "Bun", "print", "readFile", "load", "os", "std", "$vm"]
        let o = await run("return \(names).map(n => n + ':' + typeof globalThis[n])")
        #expect(value(o) as? [String] == names.map { $0 + ":undefined" }, "\(o)")
    }

    @Test func importIsUnavailable() async {
        let stat = await run("import fs from 'fs';\nreturn 1")
        #expect(stat.isError, "\(stat)")
        let dynamic = await run("try { await import('fs'); return 'loaded' } catch (e) { return 'threw' }")
        #expect(!dynamic.text.contains("loaded"), "\(dynamic)")
    }

    @Test func daemonRefusalIsACatchableExceptionWithItsText() async {
        let why = "forbidden: admin commands are only accepted from the Collie app"
        let o = await run("try { await collie.list() } catch (e) { return e.message }", answer: { _, _ in throw Sandbox.Failure(why) })
        #expect(value(o) as? String == why, "\(o)")
        let uncaught = await run("await collie.work.status()", answer: { _, _ in throw Sandbox.Failure(why) })
        #expect(uncaught.isError && uncaught.text.contains(why), "\(uncaught)")
    }

    @Test func ownerOnlyRefusalComesBeforeTheBinding() async {
        let calls = Calls()
        // paddock.create is off the read list (cr-2b refuses it in run): only this test widens the list, through the
        // internal entry point
        let o = await Sandbox.run(code: "try { await collie.paddock.create({ name: 'x', factory: true }) } catch (e) { return e.message }",
                                  specs: Commands.all.filter { $0.name == "paddock.create" }, shepherd: true,   // Shepherd-only
                                  executable: collie, limits: .init(), alarm: never, kill: Sandbox.sigkill,
                                  readList: ["paddock.create"]) { c, a in calls.add(c, a); return .null }
        #expect((value(o) as? String)?.contains("owner's alone") == true, "\(o)")
        #expect(calls.commands.isEmpty)
    }

    @Test func onlyTheReadListIsInCollie() async {
        let o = await run("return [typeof collie.paddock.land, typeof collie.paddock.status, typeof collie.work.taskAdd, typeof collie.ask, typeof collie.summon, Object.keys(collie).sort().join(',')]")
        #expect(value(o) as? [String] == ["undefined", "undefined", "undefined", "undefined", "undefined", "card,device,events,list,lot,memory,paddock,work"], "\(o)")
    }

    @Test func fiftyCallsAtMost() async {
        let calls = Calls()
        let o = await run("for (let i = 0; i < 60; i++) await collie.list()", calls: calls)
        #expect(o.isError && o.text.contains("more than 50 collie calls"), "\(o)")
        #expect(calls.commands.count == 50)
    }

    @Test func outputIsCutAt64KB() async {
        let o = await run("for (let i = 0; i < 2000; i++) console.log('x'.repeat(100))\nreturn 1")
        #expect(!o.isError && o.text.contains(Sandbox.truncated), "\(o.text.suffix(200))")
        #expect(o.text.utf8.count <= 65_536 + 64)
    }

    @Test func timeLimitOnTheInjectedClock() async {
        let asked = OSAllocatedUnfairLock<Double?>(initialState: nil)
        let o = await run("while (true) {}", alarm: { s, fire in asked.withLock { $0 = s }; fire() })
        #expect(o.isError && o.text.contains("time limit of 20 s exceeded"), "\(o)")
        #expect(asked.withLock { $0 } == 20)
    }

    /// Nobody kills it (the alarm never fires): the child's own deadline ends the endless loop.
    @Test func endlessLoopEndsItselfAtTheDeadline() async {
        let o = await run("while (true) {}", limits: .init(seconds: 0.2))
        #expect(o.isError && o.text.contains("time limit of 0.2 s exceeded"), "\(o)")
    }

    /// Attempt 1's review: a parent killed mid-run left the child spinning forever. Started with no parent reading it,
    /// the child still ends.
    @Test func orphanChildEndsItself() async throws {
        let p = Process(), i = Pipe()
        p.executableURL = collie; p.arguments = [Sandbox.childArgument]; p.environment = [:]
        p.standardInput = i; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        let ended = AsyncStream<Int32> { c in p.terminationHandler = { c.yield($0.terminationStatus); c.finish() } }
        try p.run()
        let start = Sandbox.Start(code: "while (true) {}", functions: [], seconds: 0.3, memory: 256 << 20, output: 1000)
        try i.fileHandleForWriting.write(contentsOf: JSONEncoder().encode(start) + Data("\n".utf8))
        var it = ended.makeAsyncIterator()
        #expect(await it.next() == 3)
    }

    @Test func memoryIsLimited() async {
        let o = await run("const a = [];\nwhile (true) a.push(new Array(100000).fill(a.length))", limits: .init(seconds: 15, memory: 64 << 20))
        #expect(o.isError && o.text.contains("memory limit of 64 MB exceeded"), "\(o)")
    }

    @Test func syntaxErrorIsAnErrorWithItsLine() async {
        let o = await run("const a = 1;\nreturn a +;")
        #expect(o.isError && o.text.contains("SyntaxError") && o.text.contains("(line 2)"), "\(o)")
    }

    @Test func runtimeErrorIsAnErrorWithItsLine() async {
        let o = await run("const a = 1;\nconst b = null;\nreturn b.x")
        #expect(o.isError && o.text.contains("TypeError") && o.text.contains("(line 3)"), "\(o)")
    }

    @Test func readListExistsAndIsNotShepherdOnly() {
        for name in ReadOnlyAPI.commands {
            let spec = Commands.all.first { $0.name == name }
            #expect(spec != nil, "\(name) is not in Commands.all")
            #expect(spec?.shepherdOnly == false && spec?.exposedToMCP == true, "\(name)")
        }
        #expect(!ReadOnlyAPI.commands.contains("paddock.status"))   // its second argument sets the status
        #expect(readOnly.count == ReadOnlyAPI.commands.count)
    }

    /// The same script gives the same text, and the second run sees nothing the first one left (a fresh context).
    @Test func deterministicAndFreshContext() async {
        let code = "globalThis.leak = (globalThis.leak || 0) + 1;\nconsole.log('n', { b: 2, a: 1 });\nreturn { z: 1, a: [leak] }"
        let first = await run(code), second = await run(code)
        #expect(first.text == #"{"calls":0,"logs":["n {\"b\":2,\"a\":1}"],"value":{"a":[1],"z":1}}"#, "\(first)")
        #expect(second == first)
    }

    /// The target is UI-free and the sandbox has no daemon client but the binding (also `forbid-closure` in
    /// scripts/ci/architecture-rules.txt).
    @Test func kitHasNoUIAndNoOtherDaemonClient() throws {
        let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/CollieRunKit")
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).filter { $0.pathExtension == "swift" }
        #expect(files.count >= 3)
        for f in files {
            let s = try String(contentsOf: f, encoding: .utf8)
            for bad in ["import AppKit", "import SwiftUI", "import Cocoa", "import CollieClient", "Client.call(", "URLSession", "socket(", "UnixSocket"] {
                #expect(!s.contains(bad), "\(f.lastPathComponent) has \(bad)")
            }
        }
    }
}

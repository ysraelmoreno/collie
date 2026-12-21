import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// Context hardening, phase 2, task 3: a long-term memory whose body is over 600 bytes shows a first line and a pointer at
/// session start (`collie memory get <id8>` brings the whole text); a shorter one is unchanged; the brake leaves it as it was.
@Suite(.serialized, .memoryPT) struct LongTermDisclosureTests {
    private func dec(_ title: String, body: String) -> MemoryRecord {
        MemoryRecord(kind: .decision, subject: title, title: title, body: body, origin: "T (claude)")
    }
    private func lt(_ rs: [MemoryRecord]) -> [UUID: LifecycleEntry] {
        Dictionary(uniqueKeysWithValues: rs.map { ($0.id, LifecycleEntry(tier: .longTerm, tierSince: Date())) })
    }
    private func render(_ rs: [MemoryRecord], disclose: Bool = true) -> (text: String, ids: Set<UUID>) {
        MemoryService.renderLongTerm(rs, entries: lt(rs), limit: 4096, disclose: disclose)
    }
    private func id8(_ r: MemoryRecord) -> String { MemoryService.shortId(r.id) }

    @Test func longBodyIsShownAsFirstLinePlusPointer() {
        let r = dec("Quokka seed rule", body: "Seed the quokka before widening.\n" + String(repeating: "detail words ", count: 80))
        let out = render([r])
        #expect(out.ids == [r.id])
        #expect(out.text.contains("- [\(id8(r))] Quokka seed rule: Seed the quokka before widening.… (collie memory get \(id8(r)))"), "\(out.text)")
        #expect(!out.text.contains("detail words"))
    }

    @Test func shortBodyIsUnchanged() {
        let r = dec("Short rule", body: "one line\nsecond line " + String(repeating: "y", count: 200))
        let out = render([r])
        #expect(out.text.contains("- [\(id8(r))] Short rule: one line second line \(String(repeating: "y", count: 200))\n") || out.text.hasSuffix("\(String(repeating: "y", count: 200))"))
        #expect(!out.text.contains("collie memory get"))
        #expect(out.text == render([r], disclose: false).text)
    }

    @Test func aBodyAtTheLimitStaysAsItWasAndOneByteOverIsCut() {
        func body(_ n: Int) -> String { "head line\n" + String(repeating: "z", count: n - "head line ".utf8.count) }   // folded: n bytes
        let at = dec("T", body: body(600)), over = dec("T", body: body(601))
        #expect(render([at]).text == render([at], disclose: false).text)
        #expect(render([over]).text.contains("collie memory get") && !render([over], disclose: false).text.contains("collie memory get"))
    }

    @Test func multibyteFirstLineIsCutOnACharacterBoundary() {
        let first = String(repeating: "é", count: 250), r = dec("Multibyte", body: first + "\n" + String(repeating: "日本語", count: 120))
        let out = render([r])
        let line = out.text.split(separator: "\n").first { $0.contains("Multibyte") }.map(String.init) ?? ""
        #expect(line.contains(String(repeating: "é", count: 200) + "… (collie memory get \(id8(r)))"), "\(line)")
        #expect(!line.contains(String(repeating: "é", count: 201)))
        #expect(String(decoding: Data(out.text.utf8), as: UTF8.self) == out.text, "valid UTF-8, no half character")
    }

    @Test func theBrakeLeavesTheOldRendering() async throws {
        let repo = try await makeRepo()
        for on in [true, false] {
            try await withDaemon(configure: { $0.contextEngine = on }) { d, p in
                let store = await d.router.memory.repo(for: repo.path)
                let r = dec("Quokka long", body: "First line here.\n" + String(repeating: "q", count: 300))   // 317 B: fits either way
                let long = dec("Quokka longer", body: "Another first line.\n" + String(repeating: "w", count: 700))
                for x in [r, long] {
                    try await store.run { m in try m.store.write(x) }
                    await d.router.memory.lifecycle.update(x.id, now: Date()) { $0.tier = .longTerm; $0.textHash = LifecycleRules.textHash(x) }
                }
                await d.router.memory.setDisclosure(on)
                let text = await d.router.memory.contextText(cwd: repo.path, paddock: nil).text
                #expect(text.contains("First line here. " + String(repeating: "q", count: 300)), "short body unchanged, on or off")
                #expect(text.contains("collie memory get \(id8(long))") == on, "\(text)")
            }
        }
    }

    @Test func memoryGetOfACutBodyReturnsTheWholeTextAndProvenanceStillApplies() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let store = await d.router.memory.repo(for: repo.path)
            let whole = "Another first line.\n" + String(repeating: "full body words ", count: 60)
            let r = dec("Quokka longer", body: whole)
            try await store.run { m in try m.store.write(r) }
            await d.router.memory.lifecycle.update(r.id, now: Date()) { $0.tier = .longTerm; $0.textHash = LifecycleRules.textHash(r) }
            let sp = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn",
                                               args: ["name": .string("A"), "preset": .string("shell"), "cwd": .string(repo.path)]), timeoutSeconds: 60)
            guard case .object(let so)? = sp.result, case .string(let tid)? = so["id"] else { Issue.record("\(sp)"); return }
            let token = try await tokenOf(d, tid)
            func get(_ id: String) async throws -> Response {
                try await send(p, Request(id: "g", terminalId: tid, token: token, command: "memory.get", args: ["id": .string(id)]), timeoutSeconds: 60)
            }
            // the pointer's id8 is what `memory get` takes
            let text = await d.router.memory.contextText(cwd: repo.path, paddock: nil).text
            #expect(text.contains("(collie memory get \(id8(r)))"))
            let got = try await get(id8(r))
            guard case .object(let o)? = got.result, case .string(let body)? = o["body"] else { Issue.record("\(got)"); return }
            #expect(body == whole)
            // an agent does not read a memory the ledger does not vouch for, cut or not
            let planted = dec("Planted long", body: "Planted first.\n" + String(repeating: "p", count: 700))
            let file = try await store.run { $0.store.dir }.appendingPathComponent(MemoryFile.fileName(planted))
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try MemoryFile.render(planted).write(to: file, atomically: true, encoding: .utf8)
            try await store.run { m in _ = m.index() }
            let refused = try await get(planted.id.uuidString.lowercased())
            #expect(!refused.ok && refused.error?.code == .notFound, "\(refused)")
        }
    }
}

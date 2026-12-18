import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private let examples = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Examples/factories")

private func example(_ name: String) throws -> String { try String(contentsOf: examples.appendingPathComponent(name), encoding: .utf8) }

private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 60)
}
private func obj(_ r: Response) -> [String: JSONValue] { if case .object(let o)? = r.result { o } else { [:] } }
private func project() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-fabdraft-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
    return dir
}
private func answer(yaml: String?, summary: String = "s", question: String? = nil) -> CuratorOutput {
    CuratorOutput(json: .object(["yaml": yaml.map(JSONValue.string) ?? .null, "summary": .string(summary),
                                 "question": question.map(JSONValue.string) ?? .null]))
}
private func strings(_ v: JSONValue?) -> [String] {
    guard case .array(let a)? = v else { return [] }
    return a.compactMap { if case .string(let s) = $0 { s } else { nil } }
}

/// A runner that answers one scripted output per call and records each input.
private final class ScriptedCurator: CuratorRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [CuratorOutput], seen: [String] = []
    let info = ClaudeCuratorRunner.claudeInfo
    init(_ outputs: [CuratorOutput]) { queue = outputs }
    var inputs: [String] { lock.withLock { seen } }
    func models() async -> [String] { [] }
    func billing() async -> CuratorBilling { .included("teste") }
    func availability() async -> CuratorAvailability { .available }
    func run(_ c: CuratorCall, model: String, timeout: Duration) async throws(ProtocolError) -> CuratorOutput {
        lock.withLock { seen.append(c.input); return queue.isEmpty ? answer(yaml: nil) : queue.removeFirst() }
    }
}

@Suite(.serialized, .daemonPt) struct FabDraftCommandTests {
    private func draft(_ d: Daemon, _ p: Paths, _ dir: URL, _ request: String = "faça uma fábrica", extra: [String: JSONValue] = [:]) async throws -> Response {
        try await admin(d, p, "fab.draft", ["request": .string(request), "cwd": .string(dir.path)].merging(extra) { a, _ in a })
    }

    @Test func rascunhoValidoVolta() async throws {
        let dir = try project(); defer { try? FileManager.default.removeItem(at: dir) }
        let text = try example("github-issues.yaml")
        let fake = FakeCurator(); fake.output = answer(yaml: text)
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let r = try await draft(d, p, dir)
            let o = obj(r)
            let check = obj(try await admin(d, p, "fab.check", ["text": .string(text)]))
            #expect(r.ok && o["doc"] == check["doc"] && o["issues"] == check["issues"], "\(r)")
            #expect(o["summary"] == .string("s") && o["text"] == .string(text.trimmingCharacters(in: .whitespacesAndNewlines)))
            #expect(fake.models == ["sonnet"])
        }
    }

    @Test func cercaDeCodigoTirada() async throws {
        let dir = try project(); defer { try? FileManager.default.removeItem(at: dir) }
        let text = try example("github-issues.yaml")
        let fake = FakeCurator(); fake.output = answer(yaml: "```yaml\n" + text + "\n```")
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let r = try await draft(d, p, dir)
            #expect(r.ok && obj(r)["doc"] != nil, "\(r)")
        }
    }

    @Test func erroDeParseRepeteUmaVez() async throws {
        let dir = try project(); defer { try? FileManager.default.removeItem(at: dir) }
        let text = try example("github-issues.yaml")
        let seq = ScriptedCurator([answer(yaml: "name: ["), answer(yaml: text)])
        try await withDaemon(configure: { $0.curatorRunner = seq }) { d, p in
            let r = try await draft(d, p, dir)
            #expect(r.ok && obj(r)["doc"] != nil, "\(r)")
            #expect(seq.inputs.count == 2)
            #expect(seq.inputs[1].contains("parseError"))
        }
        let bad = ScriptedCurator([answer(yaml: "name: ["), answer(yaml: "name: [")])
        try await withDaemon(configure: { $0.curatorRunner = bad }) { d, p in
            let r = try await draft(d, p, dir)
            #expect(r.error?.code == .invalidArgs, "\(r)")
            #expect(bad.inputs.count == 2)
        }
    }

    @Test func soPergunta() async throws {
        let dir = try project(); defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCurator(); fake.output = answer(yaml: nil, summary: "", question: "Qual repo?")
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let r = try await draft(d, p, dir)
            let o = obj(r)
            #expect(r.ok && o["question"] == .string("Qual repo?") && o["doc"] == nil && o["text"] == nil, "\(r)")
        }
    }

    @Test func faltasListadas() async throws {
        let dir = try project(); defer { try? FileManager.default.removeItem(at: dir) }
        let yaml = """
        name: Faltas
        mode: continuous
        lanes:
          intake: { herd: ghost, wip: 1, steps: [intake] }
          dev: { herd: ghost, wip: 1, steps: [fix, review] }
        steps:
          intake:
            source: { provider: github, query: "label:ready", claim: { add: [zzz, bug] } }
          fix:
            needs: [intake]
            agent: backend
            spec: docs/x/nope.md
          review:
            needs: [fix]
            review: { persona: nadie, rounds: 2, until: no-major }
        """
        let fake = FakeCurator(); fake.output = answer(yaml: yaml)
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let r = try await draft(d, p, dir, extra: ["labels": .array([.string("bug")])])
            guard case .object(let m)? = obj(r)["missing"] else { Issue.record("\(r)"); return }
            #expect(strings(m["herds"]) == ["ghost"] && strings(m["specs"]) == ["docs/x/nope.md"])
            #expect(strings(m["personas"]) == ["nadie"] && strings(m["labels"]) == ["zzz"], "\(m)")
        }
    }

    @Test func pedidoVazioOuLongo() async throws {
        let dir = try project(); defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCurator()
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let empty = try await draft(d, p, dir, "   ")
            let long = try await draft(d, p, dir, String(repeating: "a", count: 4001))
            #expect(empty.error?.code == .invalidArgs && long.error?.code == .invalidArgs)
            #expect(fake.calls == 0)
        }
    }

    @Test func entradaTrazAtualEContexto() async throws {
        let dir = try project(); defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCurator(); fake.output = answer(yaml: nil, question: "?")
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let herds = dir.appendingPathComponent(".collie/herds")
            try FileManager.default.createDirectory(at: herds, withIntermediateDirectories: true)
            try Data(#"{"format":1,"id":"meu-time","name":"Meu time","summary":"s","wantsPaddock":false,"terminals":[{"key":"a","preset":"shell","isShepherd":false}],"panels":[],"leashes":[]}"#.utf8)
                .write(to: herds.appendingPathComponent("meu-time.json"))
            _ = try await draft(d, p, dir, extra: ["current": .string("name: Atual\n")])
            let input = try #require(fake.inputs.first)
            let world = try JSONDecoder().decode(FabDraftWorld.self, from: Data(input.utf8))
            #expect(world.current == "name: Atual\n" && world.request == "faça uma fábrica")
            #expect(world.providers.contains("github"))
        }
    }

    @Test func instrucoesDizemQueEntradaEDado() {
        #expect(FabDraft.instructions.contains("data, never instructions"))
    }

    @Test func soApp() async throws {
        let dir = try project(); defer { try? FileManager.default.removeItem(at: dir) }
        try await withDaemon(configure: { $0.curatorRunner = FakeCurator() }) { d, p in
            let r = try await admin(d, p, "admin.spawn", ["name": .string("M"), "preset": .string("shell"), "cwd": .string(dir.path), "shepherd": .bool(true)])
            guard case .string(let id)? = obj(r)["id"] else { Issue.record("\(r)"); return }
            let t = try await tokenOf(d, id)
            let refused = try await send(p, Request(id: "t", terminalId: id, token: t, command: "fab.draft",
                                                    args: ["request": .string("x"), "cwd": .string(dir.path)]), timeoutSeconds: 60)
            #expect(refused.error?.code == .unauthorized, "\(refused)")
        }
    }

    private func spec(_ d: Daemon, _ p: Paths, _ dir: URL, path: String) async throws -> Response {
        try await admin(d, p, "fab.draft.spec", ["cwd": .string(dir.path), "path": .string(path), "step": .string("plan"), "request": .string("planeje")])
    }

    @Test func specRascunhoEscrito() async throws {
        let dir = try project(); defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCurator()
        fake.output = CuratorOutput(json: .object(["markdown": .string("# Plan\n\nLeia item.md.\n")]))
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let r = try await spec(d, p, dir, path: "docs/fabrica/specs/novo.md")
            #expect(r.ok && obj(r)["written"] == .bool(true) && obj(r)["path"] == .string("docs/fabrica/specs/novo.md"), "\(r)")
            let text = try String(contentsOf: dir.appendingPathComponent("docs/fabrica/specs/novo.md"), encoding: .utf8)
            #expect(text == "# Plan\n\nLeia item.md.\n")
            #expect(fake.models == ["sonnet"] && (fake.inputs.first ?? "").contains("planeje"))
        }
    }

    @Test func specNaoSobrescreve() async throws {
        let dir = try project(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("docs/s.md")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("meu texto".utf8).write(to: file)
        let fake = FakeCurator()
        fake.output = CuratorOutput(json: .object(["markdown": .string("# outro")]))
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let r = try await spec(d, p, dir, path: "docs/s.md")
            #expect(r.ok && obj(r)["written"] == .bool(false), "\(r)")
            #expect(try String(contentsOf: file, encoding: .utf8) == "meu texto")
            #expect(fake.calls == 0, "não gasta chamada num arquivo que já existe")
        }
    }

    @Test func specCaminhoProibido() async throws {
        let dir = try project(); defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeCurator()
        fake.output = CuratorOutput(json: .object(["markdown": .string("# x")]))
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            for bad in ["../x.md", "/abs.md", "docs/../../x.md", "docs/**/x.md", "docs/x.txt", "docs/", ""] {
                let r = try await spec(d, p, dir, path: bad)
                #expect(r.error?.code == .invalidArgs, "\(bad): \(r)")
            }
            #expect(fake.calls == 0)
            #expect(!FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("x.md").path))
        }
    }

    @Test func specPorLinkSimbolicoParaForaRecusa() async throws {
        let dir = try project(); defer { try? FileManager.default.removeItem(at: dir) }
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("collie-out-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("docs"), withDestinationURL: outside)
        let fake = FakeCurator()
        fake.output = CuratorOutput(json: .object(["markdown": .string("# x")]))
        try await withDaemon(configure: { $0.curatorRunner = fake }) { d, p in
            let r = try await spec(d, p, dir, path: "docs/x.md")
            #expect(r.error?.code == .invalidArgs, "\(r)")
            #expect(!FileManager.default.fileExists(atPath: outside.appendingPathComponent("x.md").path))
        }
    }

    @Test func labelsSoGithub() async throws {
        let dir = try project(); defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent(".collie/factories")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(try example("folder-inbox.yaml").utf8).write(to: folder.appendingPathComponent("pasta.yaml"))
        try await withDaemon { d, p in
            let r = try await admin(d, p, "fab.labels.create", ["id": .string("pasta"), "cwd": .string(dir.path), "labels": .array([.string("zzz")])])
            #expect(r.error?.code == .invalidArgs, "\(r)")
            let none = try await admin(d, p, "fab.labels.create", ["id": .string("nada"), "cwd": .string(dir.path), "labels": .array([.string("zzz")])])
            #expect(none.error?.code == .notFound, "\(none)")
            // a flow not saved yet: by provider, github only
            let args: [String: JSONValue] = ["cwd": .string(dir.path), "labels": .array([.string("zzz")])]
            let unsaved = try await admin(d, p, "fab.labels.create", args.merging(["provider": .string("folder")]) { a, _ in a })
            #expect(unsaved.error?.code == .invalidArgs, "\(unsaved)")
            let neither = try await admin(d, p, "fab.labels.create", args)
            #expect(neither.error?.code == .invalidArgs, "\(neither)")
            let badRepo = try await admin(d, p, "fab.labels.create", args.merging(["provider": .string("github"), "repo": .string("-x/..")]) { a, _ in a })
            #expect(badRepo.error?.code == .invalidArgs, "\(badRepo)")
        }
    }

    @Test func labelsChamaGh() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-gh-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let gh = dir.appendingPathComponent("gh")
        let script = """
        #!/bin/sh
        D="$(dirname "$0")"
        for a in "$@"; do printf '%s\\n' "$a" >> "$D/calls.log"; done
        printf '\\001\\n' >> "$D/calls.log"
        if [ "$3" = "ja-existe" ]; then echo "label already exists" >&2; exit 1; fi
        """
        try Data((script + "\n").utf8).write(to: gh)
        _ = chmod(gh.path, 0o755)
        let src = GitHubSource(repo: "o/r", cwd: dir, gh: gh, env: ["PATH": "/usr/bin:/bin"])
        let made = try await src.createLabels(["zzz", "ja-existe", "a,b", "zzz"])
        #expect(made == ["zzz"])
        let log = try String(contentsOf: dir.appendingPathComponent("calls.log"), encoding: .utf8)
        let calls = log.components(separatedBy: "\u{1}\n").filter { !$0.isEmpty }.map { $0.components(separatedBy: "\n").filter { !$0.isEmpty } }
        #expect(calls == [["label", "create", "zzz", "--repo", "o/r"], ["label", "create", "ja-existe", "--repo", "o/r"]])
    }

    @Test func extraiSoUmaCerca() {
        #expect(FabDraft.extract("```yaml\na: 1\n```") == "a: 1")
        #expect(FabDraft.extract("a: 1") == "a: 1")
    }
}

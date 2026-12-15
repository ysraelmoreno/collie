import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

extension CommandRouter {
    /// Test fixture: a panel (and leashes to terminals) put straight in the workspace.
    func testAdd(_ p: Panel, leashes: [UUID] = []) {
        ws.panels.append(p)
        for c in leashes { ws.connections.append(Connection(a: c, b: p.id)) }
    }
}

private func admin(_ d: Daemon, _ p: Paths, _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "a", token: d.adminToken, command: cmd, args: args), timeoutSeconds: 60)
}
private func term(_ d: Daemon, _ p: Paths, _ name: String, shepherd: Bool = false) async throws -> (id: String, token: String) {
    let r = try await admin(d, p, "admin.spawn", ["name": .string(name), "preset": .string("shell"), "cwd": .string("/tmp"), "shepherd": .bool(shepherd)])
    guard case .object(let o)? = r.result, case .string(let id)? = o["id"] else { throw ProtocolError(code: .internal, message: "\(r)") }
    return (id, try await tokenOf(d, id))
}
private func asTerm(_ p: Paths, _ t: (id: String, token: String), _ cmd: String, _ args: [String: JSONValue] = [:]) async throws -> Response {
    try await send(p, Request(id: "t", terminalId: t.id, token: t.token, command: cmd, args: args), timeoutSeconds: 60)
}
private func obj(_ r: Response) -> [String: JSONValue] { if case .object(let o)? = r.result { o } else { [:] } }
private func ids(_ r: Response) -> [String] {
    guard case .array(let a)? = r.result else { return [] }
    return a.compactMap { if case .object(let o) = $0, case .string(let i)? = o["id"] { i } else { nil } }
}
private func tmpDir() -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("collie-pt-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}
private func sample(_ id: String = "mine", name: String = "Minha") -> Herd {
    Herd(id: id, name: name, summary: "s", terminals: [HerdTerminal(key: "a", preset: .shell), HerdTerminal(key: "b", preset: .shell)],
              panels: [HerdPanel(key: "web", pluginId: "browser", state: ["url": .string("https://x.dev")])], leashes: [["a", "b"], ["a", "web"]])
}

@Suite(.serialized, .daemonPt) struct HerdStoreTests {
    @Test func factoryListedAndReadOnly() async throws {
        let dir = tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let s = HerdStore(dir: dir)
        #expect(await s.list().map(\.id) == Herd.factory.sorted { $0.name.lowercased() < $1.name.lowercased() }.map(\.id))
        #expect(await s.get("feature-fullstack")?.builtIn == true)
        var f = Herd.factory[0]; f.name = "Outro"
        await #expect(throws: ProtocolError.self) { try await s.put(f) }
        await #expect(throws: ProtocolError.self) { try await s.setAside(f.id) }
        #expect(await s.get(f.id)?.name != "Outro")
    }

    @Test func putGetListAtomic0600() async throws {
        let dir = tmpDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let s = HerdStore(dir: dir)
        try await s.put(sample())
        let got = await s.get("mine"), all = await s.list()
        #expect(got == sample() && all.contains { $0.id == "mine" })
        let f = dir.appendingPathComponent("mine.collieherd")
        #expect(try FileManager.default.attributesOfItem(atPath: f.path)[.posixPermissions] as? Int == 0o600)
        #expect(await s.get("../x") == nil)
        var bad = sample("bad"); bad.leashes = [["a", "zz"]]
        await #expect(throws: ProtocolError.self) { try await s.put(bad) }
    }

    @Test func removeSetsAside() async throws {
        try await withDaemon { d, p in
            try await d.router.herds.put(sample())
            let dir = p.root.appendingPathComponent("herds")
            #expect(try await admin(d, p, "herd.remove", ["id": .string("mine")]).ok)
            #expect(await d.router.herds.get("mine") == nil)
            let kept = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent(".removed").path)
            #expect(kept.count == 1 && kept[0].hasPrefix("mine-") && kept[0].hasSuffix(".collieherd"))
            // set aside twice in the same millisecond: both kept
            for _ in 0..<2 { try await d.router.herds.put(sample()); try await d.router.herds.setAside("mine") }
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent(".removed").path).count == 3)
            #expect(try await admin(d, p, "herd.remove", ["id": .string("mine")]).error?.code == .notFound)
            #expect(try await admin(d, p, "herd.remove", ["id": .string("investigar-bug")]).error?.code == .invalidArgs)
        }
    }

    @Test func saveFromCanvas() async throws {
        try await withDaemon { d, p in
            _ = try await admin(d, p, "admin.spawn", ["name": .string("feat-api"), "preset": .string("shell"), "cwd": .string("/tmp")])
            _ = try await admin(d, p, "admin.spawn", ["name": .string("feat-ui"), "preset": .string("shell"), "cwd": .string("/tmp")])
            #expect(try await admin(d, p, "admin.leash", ["a": .string("feat-api"), "b": .string("feat-ui")]).ok)
            #expect(try await admin(d, p, "panel.open", ["plugin": .string("browser"), "name": .string("feat-web"), "placement": .string("canvas"),
                                                         "url": .string("https://x.dev")]).ok)
            #expect(try await admin(d, p, "admin.leash", ["a": .string("feat-ui"), "b": .string("feat-web")]).ok)
            let frames: JSONValue = .object([
                "feat-api": .object(["x": 100, "y": 50, "w": 640, "h": 400]), "feat-ui": .object(["x": 800, "y": 50, "w": 640, "h": 400]),
                "feat-web": .object(["x": 800, "y": 500, "w": 640, "h": 400])])
            let r = try await admin(d, p, "herd.save", ["name": .string("Minha Feature"), "terminals": .string("feat-api, feat-ui"),
                                                            "panels": .array([.string("feat-web")]), "frames": frames,
                                                            "roles": .object(["feat-api": .string("faça a API")])])
            #expect(r.ok, "\(r)")
            #expect(obj(r)["id"] == .string("minha-feature") && obj(r)["warnings"] == .array([]))
            let pt = try #require(await d.router.herds.get("minha-feature"))
            #expect(pt.terminals.map(\.key) == ["api", "ui"] && pt.panels.map(\.key) == ["web"])
            #expect(pt.terminals[0].role == "faça a API" && pt.terminals[1].role == nil)
            #expect(Set(pt.leashes.map { Set($0) }) == [["api", "ui"], ["ui", "web"]])
            #expect(pt.panels[0].state == ["url": .string("https://x.dev"), "storage": .string("isolated")])
            #expect(pt.terminals[0].frame == HerdFrame(x: 0, y: 0, w: 640, h: 400))
            #expect(pt.panels[0].frame == HerdFrame(x: 700, y: 450, w: 640, h: 400))
            // again: refused without replace, accepted with it
            let again: [String: JSONValue] = ["name": .string("Minha Feature"), "terminals": .string("feat-api")]
            #expect(try await admin(d, p, "herd.save", again).error?.code == .invalidArgs)
            #expect(try await admin(d, p, "herd.save", again.merging(["replace": .bool(true)]) { $1 }).ok)
            #expect(try await admin(d, p, "herd.save", ["name": .string("X"), "terminals": .string("nope")]).error?.code == .notFound)
        }
    }

    /// A terminal's initial context travels with it, like its rules.
    @Test func saveKeepsContext() async throws {
        try await withDaemon { d, p in
            _ = try await admin(d, p, "admin.spawn", ["name": .string("api"), "preset": .string("shell"), "cwd": .string("/tmp")])
            let snap = try await admin(d, p, "ui.snapshot")
            let ws = try JSONDecoder().decode(WorkspaceSnapshot.self, from: JSONEncoder().encode(snap.result))
            let store = RulesStore(collieRoot: p.root)
            try store.write("O QUE FAZEMOS\n", to: store.contextFile(try #require(ws.terminals.first).id))
            #expect(try await admin(d, p, "herd.save", ["name": .string("Com contexto"), "terminals": .string("api")]).ok)
            let pt = try #require(await d.router.herds.get("com-contexto"))
            #expect(pt.terminals.map(\.context) == ["O QUE FAZEMOS"])
        }
    }

    @Test func saveKeepsOnlyAllowedState() async throws {
        let fid = "file-id-123", link = "https://www.figma.com/design/SECRETLINK"
        try await withDaemon(configure: { c in
            let dir = c.paths.root.appendingPathComponent("design")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? Data(#"[{"id":"\#(fid)","name":"Feature","editLink":"\#(link)","createdAt":"2026-10-24T00:00:00Z"},{"id":"f2","name":".oculto","editLink":"\#(link)","createdAt":"2026-10-24T00:00:00Z"}]"#.utf8)
                .write(to: dir.appendingPathComponent("files.json"))
        }) { d, p in
            let t = try await term(d, p, "W")
            let tid = UUID(uuidString: t.id)!
            await d.router.testAdd(Panel(id: UUID(), name: "des", pluginId: "design", placement: .canvas,
                                         state: ["file": .string(fid), "storage": .string("workspace"), "token": .string("secret")]), leashes: [tid])
            await d.router.testAdd(Panel(id: UUID(), name: "gone", pluginId: "design", placement: .canvas, state: ["file": .string("missing")]), leashes: [tid])
            await d.router.testAdd(Panel(id: UUID(), name: "phone", pluginId: "device", placement: .canvas,
                                         state: ["serial": .string("ABC123")]), leashes: [tid])
            await d.router.testAdd(Panel(id: UUID(), name: "web", pluginId: "browser", placement: .canvas,
                                         state: ["url": .string("https://x.dev"), "extra": .string("x"), "cwd": .string("/Users/me")]), leashes: [tid])
            await d.router.testAdd(Panel(id: UUID(), name: "local", pluginId: "browser", placement: .canvas,
                                         state: ["url": .string("file:///etc/passwd")]), leashes: [tid])
            await d.router.testAdd(Panel(id: UUID(), name: "dot", pluginId: "design", placement: .canvas, state: ["file": .string("f2")]), leashes: [tid])
            await d.router.testAdd(Panel(id: UUID(), name: "auth", pluginId: "browser", placement: .canvas,
                                         state: ["url": .string("https://user:pass@x.dev/a?q=1")]), leashes: [tid])
            let r = try await admin(d, p, "herd.save", ["name": .string("Estado"), "terminals": .string("W"),
                                                            "panels": .string("des,gone,phone,web,local,dot,auth")])
            #expect(r.ok, "\(r)")
            guard case .array(let w)? = obj(r)["warnings"] else { Issue.record("\(r)"); return }
            let warnings = w.compactMap { if case .string(let s) = $0 { s } else { nil } }
            #expect(warnings.contains("painel phone (device) não entra em rebanhos") && warnings.count == 6, "\(warnings)")
            #expect(warnings.contains { $0.hasPrefix("painel dot: o nome do arquivo de design não cabe") }, "\(warnings)")
            #expect(warnings.contains("painel auth: usuário e senha tirados do endereço"), "\(warnings)")
            #expect(warnings.contains { $0.hasPrefix("painel auth: o endereço tem parâmetros") }, "\(warnings)")
            let pt = try #require(await d.router.herds.get("estado"))
            func state(_ k: String) -> [String: JSONValue]? { pt.panels.first { $0.key == k }?.state }
            #expect(state("des") == ["file": .string("Feature"), "storage": .string("workspace")])
            #expect(state("gone") == [:] && state("web") == ["url": .string("https://x.dev")] && state("local") == [:])
            #expect(state("dot") == [:] && state("auth") == ["url": .string("https://x.dev/a?q=1")])
            #expect(pt.panels.map(\.key).contains("phone") == false)
            let raw = try String(decoding: HerdFormat.encode(pt), as: UTF8.self)
            for leak in [fid, link, "ABC123", "secret", "/Users/me", "passwd", "user:pass"] { #expect(!raw.contains(leak), "\(leak)") }
            _ = try HerdFormat.decode(Data(raw.utf8))
        }
    }

    @Test func shepherdSavesOnlyReach() async throws {
        try await withDaemon { d, p in
            let m = try await term(d, p, "M", shepherd: true)
            _ = try await term(d, p, "in")
            _ = try await term(d, p, "out")
            #expect(try await admin(d, p, "admin.leash", ["a": .string("M"), "b": .string("in")]).ok)
            let bad = try await asTerm(p, m, "herd.save", ["name": .string("X"), "terminals": .string("M,out")])
            #expect(bad.error?.code == .notConnected, "\(bad)")
            let ok = try await asTerm(p, m, "herd.save", ["name": .string("Equipe"), "terminals": .string("M,in"),
                                                             "frames": .object(["M": .object(["x": 0, "y": 0, "w": 10, "h": 10])])])
            #expect(ok.ok, "\(ok)")
            let pt = try #require(await d.router.herds.get("equipe"))
            #expect(pt.terminals.map(\.isShepherd) == [true, false] && pt.terminals.allSatisfy { $0.frame == nil } && pt.leashes == [["m", "in"]])
            #expect(ids(try await asTerm(p, m, "herd.list")).contains("equipe"))
            #expect(try await asTerm(p, m, "herd.get", ["id": .string("equipe")]).ok)
        }
    }

    @Test func terminalsCannotImportOrRemove() async throws {
        try await withDaemon { d, p in
            let m = try await term(d, p, "M", shepherd: true), s = try await term(d, p, "S")
            try await d.router.herds.put(sample())
            for cmd in ["herd.import", "herd.remove", "herd.export"] {
                let args: [String: JSONValue] = ["id": .string("mine"), "text": .string("{}")]
                #expect(try await asTerm(p, m, cmd, args).error?.code == .unauthorized, Comment(rawValue: cmd))
            }
            #expect(try await asTerm(p, s, "herd.list").error?.code == .notShepherd)
            #expect(await d.router.herds.get("mine") != nil)
        }
    }

    @Test func importRejectsAndKeepsLibrary() async throws {
        try await withDaemon { d, p in
            try await d.router.herds.put(sample())
            let before = await d.router.herds.list()
            func doc(_ edit: (inout [String: Any]) -> Void) throws -> String {
                var o = try #require(try JSONSerialization.jsonObject(with: HerdFormat.encode(sample("novo", name: "Novo"))) as? [String: Any])
                edit(&o)
                return String(decoding: try JSONSerialization.data(withJSONObject: o), as: UTF8.self)
            }
            let big = try doc { $0["summary"] = String(repeating: "x", count: 300 * 1024) }
            let docs = [big, try doc { $0["format"] = 2 }, try doc { $0["leashes"] = [["a", "zz"]] },
                        try doc { $0["terminals"] = [["key": "a", "preset": "custom", "command": "x\u{1b}[2Jy"]] }, "not json"]
            for j in docs {
                let r = try await admin(d, p, "herd.import", ["text": .string(j)])
                #expect(!r.ok && r.error?.code == .invalidArgs, "\(r.error?.message ?? "ok")")
            }
            #expect(await d.router.herds.list() == before)
            #expect(await d.router.herds.get("novo") == nil)
            // an id already saved is not replaced unless asked
            let dup = try doc { $0["id"] = "mine" }
            #expect(try await admin(d, p, "herd.import", ["text": .string(dup)]).error?.code == .conflict)
            #expect(await d.router.herds.list() == before)
        }
    }

    private let authored = """
        # comentário do time
        name: Feature checkout
        summary: Pastor e backend
        terminals:
          pastor: {agent: shell, shepherd: true}
          backend:
            agent: shell
            context: |
              Só services/payments.
        leashes: [[pastor, backend]]

        """

    private func yamlFiles(_ p: Paths) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: p.root.appendingPathComponent("herds").path)) ?? []).sorted()
    }

    @Test func getReturnsDocAndWarnings() async throws {
        try await withDaemon { d, p in
            func doc(_ r: Response) throws -> HerdDoc {
                try JSONDecoder().decode(HerdDoc.self, from: JSONEncoder().encode(try #require(obj(r)["doc"], "\(r)")))
            }
            let m = try await term(d, p, "M", shepherd: true)
            let text = "# nota\nname: Time\ncontext: \"chave \(m.token)\"\nterminals:\n  a: {agent: shell}\n"
            #expect(try await admin(d, p, "herd.import", ["text": .string(text)]).ok)
            let r = try await admin(d, p, "herd.get", ["id": .string("time")])
            #expect(try doc(r).name == "Time" && obj(r)["name"] == .string("Time"))
            let warnings = "\(obj(r)["warnings"] ?? .null)"
            #expect(warnings.contains("não recebe") && warnings.contains("comentários"), "\(r)")
            // a Shepherd gets neither the herd's nor the document's secrets
            let seen = try await asTerm(p, m, "herd.get", ["id": .string("time")])
            #expect(seen.ok && !"\(seen)".contains(m.token), "\(seen)")
            let factory = try await admin(d, p, "herd.get", ["id": .string("investigar-bug")])
            #expect(try doc(factory).name == obj(factory)["name"].flatMap { if case .string(let s) = $0 { s } else { nil } })
            #expect(obj(factory)["warnings"] != nil)
        }
    }

    @Test func replaceKeepsTheOld() async throws {
        try await withDaemon { d, p in
            let old = "# mine\nname: Time\nterminals:\n  a: {agent: shell}\n"
            #expect(try await admin(d, p, "herd.import", ["text": .string(old)]).ok)
            _ = try await admin(d, p, "admin.spawn", ["name": .string("api"), "preset": .string("shell"), "cwd": .string("/tmp")])
            #expect(try await admin(d, p, "herd.save", ["name": .string("Time"), "terminals": .string("api"), "replace": .bool(true)]).ok)
            let removed = p.root.appendingPathComponent("herds/.removed")
            let kept = try FileManager.default.contentsOfDirectory(atPath: removed.path)
            #expect(kept.count == 1 && kept.first?.hasSuffix(".yaml") == true, "\(kept)")
            #expect(try String(contentsOf: removed.appendingPathComponent(kept.first ?? ""), encoding: .utf8) == old)
            #expect(yamlFiles(p) == [".removed", "time.yaml"])
        }
    }

    /// The authored text is what is kept, byte for byte, and the herd is listed and read.
    @Test func importKeepsTheSource() async throws {
        try await withDaemon { d, p in
            let r = try await admin(d, p, "herd.import", ["text": .string(authored)])
            #expect(r.ok && obj(r)["id"] == .string("feature-checkout"), "\(r)")
            #expect(try Data(contentsOf: p.root.appendingPathComponent("herds/feature-checkout.yaml")) == Data(authored.utf8))
            #expect(ids(try await admin(d, p, "herd.list")).contains("feature-checkout"))
            let got = obj(try await admin(d, p, "herd.get", ["id": .string("feature-checkout")]))
            #expect(got["name"] == .string("Feature checkout"), "\(got)")
            // the same id again: told apart from any other refusal, so the app can offer to replace
            #expect(try await admin(d, p, "herd.import", ["text": .string(authored)]).error?.code == .conflict)
            #expect(try await admin(d, p, "herd.import", ["text": .string("name: Investigar bug\n")]).error?.code == .invalidArgs)
            #expect(try await admin(d, p, "herd.import", ["text": .string(authored), "replace": .bool(true)]).ok)
            #expect(try await admin(d, p, "herd.remove", ["id": .string("feature-checkout")]).ok)
            #expect(yamlFiles(p) == [".removed"])
        }
    }

    @Test func checkWritesNothing() async throws {
        try await withDaemon { d, p in
            let r = try await admin(d, p, "herd.check", ["text": .string(authored), "cwd": .string("/tmp")])
            let o = obj(r)
            let herd = try JSONDecoder().decode(Herd.self, from: JSONEncoder().encode(try #require(o["herd"], "\(r)")))
            let doc = try JSONDecoder().decode(HerdDoc.self, from: JSONEncoder().encode(try #require(o["doc"])))
            #expect(herd.id == "feature-checkout" && herd.terminals[1].context == "Só services/payments.\n")
            #expect(doc.name == "Feature checkout" && o["digest"] == .string(HerdFormat.digest(herd)))
            guard case .array(let w)? = o["warnings"] else { Issue.record("\(o)"); return }
            #expect(w.contains { if case .string(let s) = $0 { s.contains("backend") && s.contains("não recebe") } else { false } }, "\(w)")
            #expect(w.contains { if case .string(let s) = $0 { s.contains("comentários") } else { false } }, "\(w)")
            #expect(yamlFiles(p).isEmpty)
            let m = try await term(d, p, "M", shepherd: true)
            #expect(try await asTerm(p, m, "herd.check", ["text": .string(authored), "cwd": .string("/tmp")]).error?.code == .unauthorized)
        }
    }

    /// What the preview shows is what is delivered: a known secret written inline is gone from both.
    @Test func checkShowsSecretsScrubbed() async throws {
        try await withDaemon { d, p in
            let m = try await term(d, p, "M", shepherd: true)
            let text = "name: S\nterminals:\n  a: {agent: claude, context: \"token \(m.token)\"}\n"
            let r = try await admin(d, p, "herd.check", ["text": .string(text), "cwd": .string("/tmp")])
            let herd = try JSONDecoder().decode(Herd.self, from: JSONEncoder().encode(try #require(obj(r)["herd"], "\(r)")))
            #expect(herd.terminals[0].context?.contains(m.token) == false)
        }
    }

    @Test(arguments: ["yaml", "json"]) func exportRoundTrip(format: String) async throws {
        try await withDaemon { d, p in
            try await d.router.herds.put(sample(name: "Mine"))
            func digest() async throws -> String {
                let got = try await admin(d, p, "herd.get", ["id": .string("mine")])
                return HerdFormat.digest(try JSONDecoder().decode(Herd.self, from: JSONEncoder().encode(try #require(got.result, "\(got)"))))
            }
            let before = try await digest()
            let ex = try await admin(d, p, "herd.export", ["id": .string("mine"), "format": .string(format)])
            guard case .string(let text)? = obj(ex)["text"] else { Issue.record("\(ex)"); return }
            #expect(text.hasPrefix(format == "json" ? "{" : "name:"), "\(text)")
            #expect(try await admin(d, p, "herd.import", ["text": .string(text), "replace": .bool(true)]).ok)
            #expect(try await digest() == before)
            #expect(yamlFiles(p).filter { $0.hasPrefix("mine.") } == ["mine.yaml"])
        }
    }

    @Test func saveDraftWritesNothing() async throws {
        try await withDaemon { d, p in
            _ = try await admin(d, p, "admin.spawn", ["name": .string("api"), "preset": .string("shell"), "cwd": .string("/tmp")])
            let r = try await admin(d, p, "herd.save", ["name": .string("Rascunho"), "terminals": .string("api"), "draft": .bool(true)])
            let doc = try JSONDecoder().decode(HerdDoc.self, from: JSONEncoder().encode(try #require(obj(r)["doc"], "\(r)")))
            #expect(doc.name == "Rascunho" && doc.terminals.map(\.key) == ["api"] && obj(r)["warnings"] == .array([]))
            #expect(yamlFiles(p).isEmpty)
            #expect(try await admin(d, p, "herd.save", ["name": .string("Rascunho"), "terminals": .string("api")]).ok)
            #expect(yamlFiles(p) == ["rascunho.yaml"])
        }
    }

    @Test func exportImportRoundTrip() async throws {
        try await withDaemon { d, p in
            let pt = sample(name: "Mine")   // the authored format takes the id from the name
            try await d.router.herds.put(pt)
            let ex = try await admin(d, p, "herd.export", ["id": .string("mine")])
            guard case .string(let json)? = obj(ex)["text"] else { Issue.record("\(ex)"); return }
            #expect(try await admin(d, p, "herd.remove", ["id": .string("mine")]).ok)
            let im = try await admin(d, p, "herd.import", ["text": .string(json)])
            #expect(im.ok && obj(im)["id"] == .string("mine"), "\(im)")
            #expect(await d.router.herds.get("mine") == pt)
            guard case .object(let prev)? = obj(im)["preview"], case .array(let ts)? = prev["terminals"] else { Issue.record("no preview"); return }
            #expect(ts.count == 2 && prev["wantsPaddock"] == .bool(false))
            // a factory one exports and re-imports as "factory cannot be replaced"
            guard case .string(let f)? = obj(try await admin(d, p, "herd.export", ["id": .string("investigar-bug")]))["text"] else { return }
            #expect(try await admin(d, p, "herd.import", ["text": .string(f), "replace": .bool(true)]).error?.code == .invalidArgs)
        }
    }
}

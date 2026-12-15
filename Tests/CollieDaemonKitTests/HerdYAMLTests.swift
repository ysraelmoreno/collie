import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private let example = """
name: Feature checkout
summary: Pastor e backend
paddock: true
context: { file: docs/Context.md }        # todos os terminais
terminals:
  pastor: { agent: claude, shepherd: true }
  backend:
    agent: claude
    context: |                            # só este
      Mexa apenas em services/payments.
    rules:
      - { file: .collie/rules/backend.md }
      - Responda ao Pastor com os arquivos alterados.
    prompt: Leia o contrato da API e proponha o plano.
leashes: [[pastor, backend]]
"""

/// A project folder `p` with a neighbour it must never read.
private struct Project {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("herdyaml-\(UUID().uuidString)")
    var root: URL { base.appendingPathComponent("p") }
    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true) }
    func write(_ path: String, _ data: Data) throws {
        let u = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: u)
    }
    func write(_ path: String, _ text: String) throws { try write(path, Data(text.utf8)) }
    func link(_ path: String, to target: String) throws {
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent(path).path, withDestinationPath: target)
    }
    func resolve(_ doc: HerdDoc) throws(ProtocolError) -> Herd {
        try HerdResolver.resolve(doc, id: "x", root: root, scrub: { $0.replacingOccurrences(of: "s3gredo", with: "[hidden]") })
    }
    func remove() { try? FileManager.default.removeItem(at: base) }
}

private func error(_ text: String) -> String? {
    do { _ = try HerdYAML.parse(text); return nil } catch { return error.message }
}

@Suite struct HerdYAMLTests {
    @Test func specExample() throws {
        let doc = try HerdYAML.parse(example)
        #expect(doc.terminals.map(\.key) == ["pastor", "backend"])
        #expect(doc.terminals[1].rules.count == 2)
        #expect(doc.usesFiles && doc.wantsPaddock && doc.leashes == [["pastor", "backend"]])

        let p = try Project(); defer { p.remove() }
        try p.write("docs/Context.md", "GERAL s3gredo")
        try p.write(".collie/rules/backend.md", "\u{FEFF}Regra A\r\nRegra B")
        let h = try p.resolve(doc)
        #expect(h.context == "GERAL [hidden]" && h.id == "x")
        #expect(h.terminals[1].rules == "Regra A\nRegra B\n\nResponda ao Pastor com os arquivos alterados.")
        #expect(h.terminals[1].context == "Mexa apenas em services/payments.\n")
        #expect(h.terminals[1].role == "Leia o contrato da API e proponha o plano.")
        #expect(h.terminals[0].isShepherd && h.terminals[0].rules == nil && h.terminals[0].context == nil)
    }

    @Test func roundTrip() throws {
        let doc = HerdDoc(
            name: "Ação \"nova\" 🐑", summary: "s: # não é comentário", wantsPaddock: true, folder: "",
            context: [.file("docs/c.md"), .inline("l1\n\nl2 \"aspas\"\n  indentada")],
            terminals: [
                HerdDocTerminal(key: "no", preset: .custom, command: "make -j 8", prompt: "ends\n",
                                frame: HerdFrame(x: 0, y: -1.5, w: 640, h: 400)),
                HerdDocTerminal(key: "a", preset: .claude, isShepherd: true, rules: [.inline(" \u{301}x\ny"), .inline("")],
                                context: [.inline("\u{2028}a\tb\u{7F}")]),
            ],
            panels: [HerdPanel(key: "web", pluginId: "browser", placement: .dockRight,
                               state: ["url": .string("https://example.com"), "n": .array([.number(1), .null, .bool(true), .string("true")])])],
            leashes: [["no", "a"]])
        #expect(try HerdYAML.parse(doc.yaml()) == doc)
        #expect(try HerdYAML.parse(doc.json()) == doc)
    }

    @Test func roleIsPrompt() throws {
        let doc = try HerdYAML.parse("name: x\nterminals:\n  a: { agent: shell, role: faça }\n")
        #expect(doc.terminals[0].prompt == "faça")
    }

    @Test(arguments: [
        "name: x\ncontxt: y\n",
        "name: x\nname: y\n",
        "name: x\nterminals:\n  a: {agent: shell}\n  \"a\": {agent: shell}\n",
        "name: x\nterminals:\n  1: {agent: shell}\n  \"1\": {agent: shell}\n",
        "name: &a x\n",
        "name: x\nsummary: *a\n",
        "name: x\nterminals:\n  a: {agent: shell, shepherd: yes}\n",
        "name: x\nterminals:\n  a: {agent: shell, shepherd: \"true\"}\n",
        "name: x\nterminals:\n\ta: {agent: shell}\n",
        "name: x\nterminals:\n  a: {agent: gpt}\n",
        "name: x\nterminals:\n  a: {command: ls}\n",
        "name: x\nterminals:\n  a: {agent: shell, prompt: p, role: r}\n",
        "name: x\ncontext: {path: a.md}\n",
        "name: x\ncontext: [[a]]\n",
        "name: x\npanels:\n  w: {plugin: browser, placement: float}\n",
        "name: x\npanels:\n  w: {plugin: browser, frame: {x: 0, y: 0, w: .inf, h: 1}}\n",
        "name: x\n---\nname: y\n",
        "summary: sem nome\n",
        "- a\n- b\n",
        "name: [\n",
        "name: !!str x\n",
        "name: x\nsummary: !evil y\n",
        "name: x\nterminals: !!map\n  a: {agent: shell}\n",
        "name: x\ncontext: ! [a]\n",
    ])
    func rejectsWithLine(_ text: String) {
        let m = error(text)
        #expect(m?.contains(tr("linha ", "line ")) == true, "\(text) → \(m ?? "accepted")")
    }

    /// Aliases expand exponentially and nesting recurses: both are refused before Yams composes anything.
    @Test func bombsAreRefused() {
        var bomb = "name: x\na0: &a0 [x, x, x, x, x, x, x, x, x]\n"
        for i in 1...12 { bomb += "a\(i): &a\(i) [" + Array(repeating: "*a\(i - 1)", count: 9).joined(separator: ", ") + "]\n" }
        bomb += "? *a12\n: 1\n"
        #expect(error(bomb) != nil)
        #expect(error(String(repeating: "[", count: 200_000)) != nil)
        #expect(error("name: x\nsummary: " + String(repeating: "{a: ", count: 20_000) + "1" + String(repeating: "}", count: 20_000)) != nil)
        #expect(error(String(repeating: "- ", count: 100_000) + "x") != nil)
    }

    @Test func scalarsStayText() throws {
        let text = "name: 123\nsummary: null\nterminals:\n  no:\n    agent: shell\n    prompt: true\n"
        let doc = try HerdYAML.parse(text)
        #expect(doc.name == "123" && doc.summary == "null" && doc.terminals[0].key == "no" && doc.terminals[0].prompt == "true")
        #expect(try HerdYAML.parse("\u{FEFF}" + text.replacingOccurrences(of: "\n", with: "\r\n")) == doc)
    }

    /// A path is shown in the preview and in messages: none hides what it names, even before a folder is chosen.
    @Test(arguments: ["\\u202E", "\\u200B", "\\u001B", "\\n"])
    func filePathWithHiddenCharactersIsRefused(_ hidden: String) {
        #expect(error("name: x\ncontext: {file: \"a\(hidden)b.md\"}\n")?.contains("caminho") == true)
        #expect(error("name: x\nterminals:\n  a: {agent: shell, rules: {file: \"a\(hidden)b.md\"}}\n")?.contains("caminho") == true)
    }

    @Test func tooBig() {
        let m = error("name: x\nsummary: \"" + String(repeating: "a", count: 300 * 1024))   // unterminated: never read
        #expect(m?.contains("256 KiB") == true)
    }

    @Test func filesAreBounded() throws {
        let p = try Project(); defer { p.remove() }
        try p.write(".env", "K=1")
        try Data("fora".utf8).write(to: p.base.appendingPathComponent("fora.md"))
        try p.link("atalho.md", to: "../fora.md")
        try p.link("env.md", to: ".env")
        try FileManager.default.createDirectory(at: p.base.appendingPathComponent("out"), withIntermediateDirectories: true)
        try Data("fora".utf8).write(to: p.base.appendingPathComponent("out/a.md"))
        try p.link("dir", to: "../out")
        try FileManager.default.createDirectory(at: p.root.appendingPathComponent("pasta.md"), withIntermediateDirectories: true)
        try #require(mkfifo(p.root.appendingPathComponent("fifo.md").path, 0o600) == 0)
        try p.write("grande.md", String(repeating: "a", count: 17 * 1024))
        try p.write("bin.md", Data([0xFF, 0xFE, 0x00, 0x41]))
        try p.write("nul.md", Data([0x41, 0x00]))
        try p.write("docs/c.md", "válido")
        try FileManager.default.linkItem(at: p.base.appendingPathComponent("fora.md"), to: p.root.appendingPathComponent("duro.md"))

        for path in [".env", "../fora.md", p.base.appendingPathComponent("fora.md").path, "atalho.md", "env.md", "dir/a.md",
                     "pasta.md", "fifo.md", "grande.md", "bin.md", "nul.md", "nao-existe.md", "", "duro.md"] {
            for doc in [HerdDoc(name: "x", context: [.file(path)]),
                        HerdDoc(name: "x", terminals: [HerdDocTerminal(key: "a", preset: .claude, rules: [.file(path)])])] {
                do { _ = try p.resolve(doc); Issue.record("accepted '\(path)'") }
                catch { #expect(error.code == .invalidArgs && (path.isEmpty || error.message.contains(path)), "\(path) → \(error.message)") }
            }
        }
        #expect(try p.resolve(HerdDoc(name: "x", context: [.file("docs/c.md")])).context == "válido")
    }

    /// The parts of one field count together, and the resolved herd goes through `HerdFormat.validate`.
    @Test func resolvedLimitsApply() throws {
        let p = try Project(); defer { p.remove() }
        try p.write("a.md", String(repeating: "a", count: 9 * 1024))
        #expect(throws: ProtocolError.self) { try p.resolve(HerdDoc(name: "x", context: [.file("a.md"), .file("a.md")])) }
        #expect(throws: ProtocolError.self) {
            try p.resolve(HerdDoc(name: "x", terminals: (0...HerdFormat.maxTerminals).map { HerdDocTerminal(key: "t\($0)", preset: .shell) }))
        }
        #expect(throws: ProtocolError.self) { try p.resolve(HerdDoc(name: "x", leashes: [["a", "b"]])) }
    }

    /// Hidden text reaches no terminal, written inline or in a `{file}`.
    @Test(arguments: ["a\u{202E}b", "a\u{1B}[8mb", "a\u{200B}b", "a\u{E0041}b"])
    func invisibleContextIsRefused(_ hidden: String) throws {
        let p = try Project(); defer { p.remove() }
        try p.write("c.md", hidden)
        for text in [HerdText.inline(hidden), .file("c.md")] {
            #expect(throws: ProtocolError.self) { try p.resolve(HerdDoc(name: "x", context: [text])) }
            #expect(throws: ProtocolError.self) {
                try p.resolve(HerdDoc(name: "x", terminals: [HerdDocTerminal(key: "a", preset: .claude, context: [text])]))
            }
        }
    }

    @Test func errorsEchoNoInvisibleText() throws {
        let p = try Project(); defer { p.remove() }
        let bad = "k\u{202E}\u{1B}\n"
        func safe(_ m: String?) {
            let hidden: [Unicode.Scalar] = ["\u{202E}", "\u{1B}", "\n"]
            #expect(m != nil && m?.unicodeScalars.contains { hidden.contains($0) } == false, "\(String(reflecting: m))")
        }
        let key = "\"k\\u202E\\u001B\\n\""   // the same key, escaped in the YAML
        safe(error("name: x\n\(key): 1\n"))
        safe(error("name: x\n\(key): 1\n\(key): 2\n"))
        safe(error("name: x\nterminals:\n  \(key): {}\n"))
        safe(error("name: x\npanels:\n  \(key): {}\n"))
        for doc in [HerdDoc(name: "x", context: [.file(bad + ".md")]),
                    HerdDoc(name: "x", terminals: [HerdDocTerminal(key: bad, preset: .shell)]),
                    HerdDoc(name: "x", panels: [HerdPanel(key: "w", pluginId: bad)]),
                    HerdDoc(name: "x", panels: [HerdPanel(key: "w", pluginId: "browser", state: [bad: .null])]),
                    HerdDoc(name: "x", terminals: [HerdDocTerminal(key: "a", preset: .shell)], leashes: [["a", bad]])] {
            do { _ = try p.resolve(doc); Issue.record("accepted") } catch { safe(error.message) }
        }
    }

    /// With `{file}`, a project that is the home folder (or holds it) would open every `.md`/`.txt` of the user.
    @Test func filesNeedARootBelowHome() throws {
        let p = try Project(); defer { p.remove() }
        try p.write("a.md", "a")
        try p.write("eu/b.md", "b")
        let withFile = HerdDoc(name: "x", context: [.file("a.md")])
        for home in [p.root, p.root.appendingPathComponent("eu"), p.root.appendingPathComponent("eu/fundo")] {
            #expect(throws: ProtocolError.self) { try HerdResolver.resolve(withFile, id: "x", root: p.root, home: home, scrub: { $0 }) }
            _ = try HerdResolver.resolve(HerdDoc(name: "x", context: [.inline("a")]), id: "x", root: p.root, home: home, scrub: { $0 })
        }
        _ = try HerdResolver.resolve(withFile, id: "x", root: p.root, home: p.base, scrub: { $0 })
    }

    @Test func inlineAndFileJoin() throws {
        let p = try Project(); defer { p.remove() }
        try p.write("r.md", "do arquivo")
        let h = try p.resolve(HerdDoc(name: "x", terminals: [
            HerdDocTerminal(key: "a", preset: .claude, rules: [.inline("um"), .file("r.md"), .inline("três")]),
        ]))
        #expect(h.terminals[0].rules == "um\n\ndo arquivo\n\ntrês")
    }
}

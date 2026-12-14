import Foundation
import Testing
import CollieCore
import CollieProtocol
@testable import ColliePlugins

private func json(_ v: some Encodable) -> JSONValue { try! JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(v)) }

private actor Fake {
    var calls: [(String, [String: JSONValue])] = []
    private var docs: [String: HerdDoc] = [:]
    private var failures: [String: ProtocolError] = [:]
    private var holding = false
    private var held: CheckedContinuation<Void, Never>?
    private var arrived: CheckedContinuation<Void, Never>?

    func check(_ text: String, gives doc: HerdDoc) { docs[text] = doc }
    func fail(_ command: String, _ message: String) { failures[command] = ProtocolError(code: .invalidArgs, message: message) }
    /// The next call waits for `release`.
    func holdNext() { holding = true }
    /// Returns once a call is waiting.
    func waiting() async { if held == nil { await withCheckedContinuation { arrived = $0 } } }
    func release() { held?.resume(); held = nil }

    func handle(_ command: String, _ args: [String: JSONValue]) async throws(ProtocolError) -> JSONValue {
        calls.append((command, args))
        if holding {
            holding = false
            await withCheckedContinuation { held = $0; arrived?.resume(); arrived = nil }
        }
        if let e = failures[command] { throw e }
        guard command == "herd.check", case .string(let text)? = args["text"] else { return .object(["id": .string("x")]) }
        return .object(["doc": json(docs[text] ?? HerdDoc(name: text)), "warnings": .array([.string("aviso")])])
    }
    func names() -> [String] { calls.map(\.0) }
    func texts() -> [JSONValue?] { calls.map { $0.1["text"] } }
}

@MainActor private func make(_ doc: HerdDoc? = nil) -> (HerdEditorModel, Fake) {
    let f = Fake()
    return (HerdEditorModel(doc: doc, cwd: "/tmp/p", call: { c, a throws(ProtocolError) in try await f.handle(c, a) }), f)
}

private func terminals(_ keys: String..., shepherds: Set<String> = []) -> [HerdDocTerminal] {
    keys.map { HerdDocTerminal(key: $0, preset: .claude, isShepherd: shepherds.contains($0)) }
}

@MainActor @Suite(.pt) struct HerdEditorModelTests {
    @Test func startsWithOneOrdinaryTerminal() {
        let (m, _) = make()
        #expect(m.doc.terminals.map(\.key) == ["terminal-1"] && m.doc.terminals[0].isShepherd == false)
        #expect(m.selected == "terminal-1" && m.text == m.doc.yaml() && m.error == nil)
    }

    @Test func newTerminalLinksToSelectedOrOnlyShepherd() {
        func added(_ doc: HerdDoc, selecting: String?) -> [[String]] {
            let (m, _) = make(doc)
            m.selected = selecting
            m.addTerminal()
            #expect(m.selected == "terminal-1" && m.text == m.doc.yaml())
            return m.doc.leashes
        }
        let two = HerdDoc(name: "x", terminals: terminals("a", "b", "c", shepherds: ["a", "b"]))
        #expect(added(two, selecting: "b") == [["b", "terminal-1"]])
        #expect(added(two, selecting: "c") == [])
        #expect(added(HerdDoc(name: "x", terminals: terminals("a", "b", shepherds: ["a"])), selecting: "b") == [["a", "terminal-1"]])
        #expect(added(HerdDoc(name: "x", terminals: terminals("a")), selecting: "a") == [])
    }

    @Test func severalShepherds() {
        let (m, _) = make(HerdDoc(name: "x", terminals: terminals("a", "b")))
        m.setShepherd("a", true)
        m.setShepherd("b", true)
        #expect(m.doc.terminals.map(\.isShepherd) == [true, true])
        m.setShepherd("a", false)
        #expect(m.doc.terminals.map(\.isShepherd) == [false, true])
    }

    @Test func renameMovesLeashes() {
        let (m, _) = make(HerdDoc(name: "x", terminals: terminals("a", "b"), panels: [HerdPanel(key: "w", pluginId: "browser")],
                                  leashes: [["a", "b"], ["b", "w"]]))
        m.selected = "b"
        m.rename("b", to: "api")
        #expect(m.doc.terminals.map(\.key) == ["a", "api"] && m.doc.leashes == [["a", "api"], ["api", "w"]] && m.selected == "api")
        m.rename("w", to: "site")
        #expect(m.doc.panels.map(\.key) == ["site"] && m.doc.leashes == [["a", "api"], ["api", "site"]] && m.error == nil)
    }

    /// The document never holds two of a name (a rename through one would drag the other's leashes), and "Salvar" waits.
    @Test func duplicateNameBlocksSave() async {
        let (m, f) = make(HerdDoc(name: "x", terminals: terminals("a", "b"), leashes: [["a", "b"]]))
        for taken in ["a", ""] {
            m.rename("b", to: taken)
            #expect(m.error != nil && m.doc.terminals.map(\.key) == ["a", "b"] && m.doc.leashes == [["a", "b"]])
            #expect(await m.save(replace: false) == false)
        }
        #expect(await f.names().isEmpty)
        m.rename("b", to: "b")   // typing back the name it has
        #expect(m.error == nil)
        #expect(await m.save(replace: false))
        #expect(await f.names() == ["herd.import"])
    }

    @Test func removeTakesItsLeashes() {
        let (m, _) = make(HerdDoc(name: "x", terminals: terminals("a", "b"), panels: [HerdPanel(key: "w", pluginId: "browser")],
                                  leashes: [["a", "b"], ["b", "w"]]))
        m.selected = "b"
        m.remove("b")
        #expect(m.doc.terminals.map(\.key) == ["a"] && m.doc.leashes.isEmpty && m.selected == "a")
        m.remove("w")
        #expect(m.doc.panels.isEmpty)
    }

    @Test func noLeashBetweenPanels() {
        let (m, _) = make(HerdDoc(name: "x", terminals: terminals("a")))
        m.addPanel("browser")
        m.addPanel("browser")
        #expect(m.doc.panels.map(\.key) == ["browser", "browser-2"])
        m.toggleLeash("browser", "browser-2")
        m.toggleLeash("a", "a")
        m.toggleLeash("a", "nada")
        #expect(m.doc.leashes.isEmpty)
        m.toggleLeash("a", "browser")
        #expect(m.doc.leashes == [["a", "browser"]])
        m.toggleLeash("browser", "a")   // a pair has no direction
        #expect(m.doc.leashes.isEmpty)
    }

    @Test func otherFieldsGoThroughEdit() {
        let (m, _) = make()
        m.edit { $0.terminals[0].prompt = "faça" }
        #expect(m.doc.terminals[0].prompt == "faça" && m.text == m.doc.yaml())
    }

    @Test func invalidTextKeepsLastDoc() async {
        let (m, f) = make()
        let before = m.doc
        await f.fail("herd.check", "rebanho: linha 1: x")
        await m.textChanged("name: [")
        #expect(m.doc == before && m.error == "rebanho: linha 1: x" && m.text == "name: [")
        // the form would rewrite what was typed: it waits for a file that reads
        m.addTerminal()
        #expect(m.doc == before && m.text == "name: [" && m.formLocked)
        #expect(await m.save(replace: false) == false)
        #expect(await f.names() == ["herd.check"])
    }

    @Test func validTextUpdatesTheDoc() async {
        let (m, f) = make()
        let read = HerdDoc(name: "lido", terminals: terminals("a"))
        await f.check("T # c", gives: read)
        await m.textChanged("T # c")
        #expect(m.doc == read && m.text == "T # c" && m.selected == "a" && m.warnings == ["aviso"] && !m.formLocked)
        #expect(await f.texts() == [.string("T # c")])
    }

    @Test func oneCheckInFlight() async {
        let (m, f) = make()
        await f.holdNext()
        let first = Task { await m.textChanged("um") }
        await f.waiting()
        #expect(m.formLocked)
        await m.textChanged("dois")
        await m.textChanged("três")
        await f.release()
        await first.value
        #expect(await f.texts() == [.string("um"), .string("três")])
        #expect(m.doc.name == "três" && !m.formLocked)
    }

    /// A refused save (an id already saved) leaves "Substituir" available.
    @Test func saveSendsTheText() async {
        let (m, f) = make()
        await f.fail("herd.import", "já existe")
        #expect(await m.save(replace: false) == false)
        #expect(m.error == "já existe")
        #expect(await m.save(replace: true) == false)
        #expect(await f.names() == ["herd.import", "herd.import"])
        #expect(await f.calls.last?.1 == ["text": .string(m.text), "replace": .bool(true)])
    }
}

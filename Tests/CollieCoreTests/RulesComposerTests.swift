import Testing
import Foundation
@testable import CollieCore

@Suite struct RulesComposerTests {
    func setup() throws -> (RulesStore, URL, TerminalRecord, UUID) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("repo/.collie"), withIntermediateDirectories: true)
        let pad = UUID()
        let t = TerminalRecord(id: UUID(), name: "a", preset: .claude, command: nil, cwd: "/tmp", isShepherd: false, paddockId: pad)
        return (RulesStore(collieRoot: root), root, t, pad)
    }
    @Test func orderIsProjectThenRepoThenTerminal() throws {
        let (s, root, t, pad) = try setup(); defer { try? FileManager.default.removeItem(at: root) }
        try s.write("PADDOCK", to: s.paddockFile(pad))
        try s.write("REPO", to: s.repoFile(projectRoot: root.appendingPathComponent("repo").path))
        try s.write("TERM", to: s.terminalFile(t.id))
        let out = try #require(RulesComposer(store: s).compose(terminal: t, paddock: pad, projectRoot: root.appendingPathComponent("repo").path))
        #expect(out == "# Collie rules: project\nPADDOCK\n\nREPO\n\n# Collie rules: this terminal\nTERM\n")
    }
    @Test func inheritOffDropsTheProjectLayers() throws {
        let (s, root, t0, pad) = try setup(); var t = t0; defer { try? FileManager.default.removeItem(at: root) }
        try s.write("PADDOCK", to: s.paddockFile(pad)); try s.write("TERM", to: s.terminalFile(t.id))
        t.rulesInheritProject = false
        let out = try #require(RulesComposer(store: s).compose(terminal: t, paddock: pad, projectRoot: nil))
        #expect(out == "# Collie rules: this terminal\nTERM\n")
    }
    @Test func emptyIsNil() throws {
        let (s, root, t, pad) = try setup(); defer { try? FileManager.default.removeItem(at: root) }
        #expect(RulesComposer(store: s).compose(terminal: t, paddock: pad, projectRoot: root.path) == nil)
        try s.write("  \n", to: s.terminalFile(t.id))
        #expect(RulesComposer(store: s).compose(terminal: t, paddock: pad, projectRoot: nil) == nil)
    }
    @Test func truncatesTheProjectLayerFirstAtTheLimit() throws {
        let (s, root, t, pad) = try setup(); defer { try? FileManager.default.removeItem(at: root) }
        try s.write((0..<2000).map { "project line \($0)" }.joined(separator: "\n"), to: s.paddockFile(pad))
        try s.write("TERM", to: s.terminalFile(t.id))
        let r = RulesComposer(store: s).detailed(terminal: t, paddock: pad, projectRoot: nil)
        let text = try #require(r.text)
        #expect(r.truncated && text.utf8.count <= RulesComposer.limit)
        #expect(text.hasSuffix("# Collie rules: this terminal\nTERM\n") && text.contains("project line 0\n"))
        #expect(!text.contains("project line 1999"))
    }
    @Test func contextComesLastAndIsCutLast() throws {
        let (s, root, t, pad) = try setup(); defer { try? FileManager.default.removeItem(at: root) }
        try s.write("P", to: s.paddockFile(pad)); try s.write("T", to: s.terminalFile(t.id)); try s.write("C", to: s.contextFile(t.id))
        #expect(RulesComposer(store: s).compose(terminal: t, paddock: pad, projectRoot: nil)
            == "# Collie rules: project\nP\n\n# Collie rules: this terminal\nT\n\n# Collie context\nC\n")
        try s.write(String(repeating: "x\n", count: 9000), to: s.paddockFile(pad))
        let r = RulesComposer(store: s).detailed(terminal: t, paddock: pad, projectRoot: nil)
        #expect(r.truncated && r.text!.hasSuffix("# Collie context\nC\n"))
        // given texts stand in for the files (a preflight, before anything is written), scrubbed alike
        let given = RulesComposer(store: s).compose(terminal: t, paddock: nil, projectRoot: nil, own: "OWN", context: "K SECRET") {
            $0.replacingOccurrences(of: "SECRET", with: "[x]")
        }
        #expect(given == "# Collie rules: this terminal\nOWN\n\n# Collie context\nK [x]\n")
        s.removeTerminal(t.id)
        #expect(s.read(s.terminalFile(t.id)).isEmpty && s.read(s.contextFile(t.id)).isEmpty)
    }
    @Test func scrubsEachLayer() throws {
        let (s, root, t, pad) = try setup(); defer { try? FileManager.default.removeItem(at: root) }
        try s.write("token SECRET1", to: s.paddockFile(pad)); try s.write("again SECRET1", to: s.terminalFile(t.id))
        let out = try #require(RulesComposer(store: s).compose(terminal: t, paddock: pad, projectRoot: nil) { $0.replacingOccurrences(of: "SECRET1", with: "[x]") })
        #expect(!out.contains("SECRET1") && out.contains("token [x]") && out.contains("again [x]"))
    }
}

import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@Suite struct FolderSourceTests {
    private struct Rig {
        let root: URL
        var tasks: URL { root.appendingPathComponent("tasks") }
        func put(_ name: String, _ text: String, in dir: URL? = nil) throws {
            let d = dir ?? tasks
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: d.appendingPathComponent(name))
        }
        func exists(_ rel: String) -> Bool { FileManager.default.fileExists(atPath: tasks.appendingPathComponent(rel).path) }
    }

    private func rig() throws -> Rig {
        let root = URL(fileURLWithPath: "/tmp/collie-folder-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return Rig(root: root)
    }

    @Test func fileBecomesItem() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.root) }
        try r.put("b-fix.md", "# Fix the login\n\nsteps here")
        try r.put("a-plain.md", "no heading")
        try r.put("c.json", #"{"title": "From json", "body": "do it", "labels": ["x", 1], "fields": {"k": "v"}, "id": "../../evil"}"#)
        try r.put("notes.txt", "ignored")
        try r.put(".hidden.md", "ignored")
        let items = try await FolderSource(folder: "tasks", root: r.root).list(query: "")
        #expect(items.map(\.id) == ["a-plain.md", "b-fix.md", "c.json"])
        #expect(items[0].title == "a-plain" && items[0].body == "no heading" && items[0].author == nil)
        #expect(items[1].title == "Fix the login" && items[1].body.hasSuffix("steps here"))
        #expect(items[2].title == "From json" && items[2].body == "do it" && items[2].labels == ["x"] && items[2].fields == ["k": "v"])
        #expect(Set(items.compactMap(\.version)).count == 3 && items.allSatisfy { $0.version?.count == 16 })
    }

    @Test func shortcutOutsideIsIgnored() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.root) }
        let outside = URL(fileURLWithPath: "/tmp/collie-outside-\(UUID().uuidString.prefix(8)).md")
        defer { try? FileManager.default.removeItem(at: outside) }
        try Data("secret".utf8).write(to: outside)
        try r.put("real.md", "ok")
        try FileManager.default.createSymbolicLink(at: r.tasks.appendingPathComponent("link.md"), withDestinationURL: outside)
        let items = try await FolderSource(folder: "tasks", root: r.root).list(query: "")
        #expect(items.map(\.id) == ["real.md"])
    }

    @Test func bigFileIsIgnored() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.root) }
        try r.put("big.md", String(repeating: "x", count: 2_000))
        try r.put("small.md", "ok")
        let items = try await FolderSource(folder: "tasks", root: r.root, maxBytes: 1_000).list(query: "")
        #expect(items.map(\.id) == ["small.md"])
    }

    @Test func movesByStatus() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.root) }
        for n in ["a.md", "b.md", "c.md", "d.md"] { try r.put(n, "# \(n)") }
        let src = try FolderSource(folder: "tasks", root: r.root)
        let items = try await src.list(query: "")
        try await src.claim(items[0])
        #expect(r.exists("doing/a.md") && !r.exists("a.md"))
        try await src.claim(items[0])
        try await src.report(items[0], .inProgress)
        #expect(r.exists("doing/a.md"))
        try await src.report(items[0], .done)
        #expect(r.exists("done/a.md") && !r.exists("doing/a.md"))
        try await src.report(items[1], .failed)
        #expect(r.exists("failed/b.md"))
        try await src.close(items[2], .done)
        #expect(r.exists("done/c.md"))
        try await src.close(items[3], .deferred)
        #expect(r.exists("doing/d.md"))
        #expect(try await src.list(query: "").isEmpty)
    }

    @Test func notaVaiParaOArquivoDeNotasSemMoverOItem() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.root) }
        try r.put("a.md", "# A")
        let src = try FolderSource(folder: "tasks", root: r.root)
        try await src.report(FabItem(id: "a.md"), .done, word: nil, note: "PR aberta\n\u{1b}[31m " + String(repeating: "x", count: 900))
        let text = (try? String(contentsOf: r.tasks.appendingPathComponent("notes/a.md.txt"), encoding: .utf8)) ?? ""
        let line = text.split(separator: "\n").first.map(String.init) ?? ""
        #expect(text.hasSuffix("\n") && line.hasPrefix("PR aberta") && line.count <= 300, "\(text)")
        #expect(!line.unicodeScalars.contains { $0.value < 0x20 }, "\(line)")
        #expect(r.exists("a.md") && !r.exists("done/a.md"), "\(text)")
        let ids = try await src.list(query: "").map { $0.id }
        #expect(ids == ["a.md"], "\(ids)")
    }

    @Test func changedContentComesBackWithANewVersion() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.root) }
        try r.put("a.md", "# first")
        let src = try FolderSource(folder: "tasks", root: r.root)
        let intake = try FabIntake(accept: FabAccept(unverified: true))
        let first = await intake.admit(try await src.list(query: ""))
        #expect(first.count == 1)
        #expect(await intake.admit(try await src.list(query: "")).isEmpty)
        try r.put("a.md", "# second")
        let again = await intake.admit(try await src.list(query: ""))
        #expect(again.count == 1 && again[0].version != first[0].version && again[0].id == "a.md")
    }

    @Test func folderOutsideTheProjectIsRefused() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.root) }
        let outside = URL(fileURLWithPath: "/tmp/collie-outside-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: r.root.appendingPathComponent("via-link"), withDestinationURL: outside)
        for folder in ["../escape", "tasks/../../escape", outside.path, "via-link", "", ".", "/"] {
            #expect(throws: ProtocolError.self) { _ = try FolderSource(folder: folder, root: r.root) }
        }
        _ = try FolderSource(folder: "tasks/inner", root: r.root)
        _ = try FolderSource(folder: r.root.appendingPathComponent("tasks").path, root: r.root)
    }

    @Test func missingFolderIsAVisibleError() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.root) }
        let src = try FolderSource(folder: "tasks", root: r.root)
        do { _ = try await src.list(query: ""); Issue.record("expected an error") }
        catch let e as ProtocolError { #expect(e.code == .notFound) }
    }

    @Test func badNamesAreRefused() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.root) }
        try r.put("a.md", "x")
        let outside = URL(fileURLWithPath: "/tmp/collie-outside-\(UUID().uuidString.prefix(8)).md")
        defer { try? FileManager.default.removeItem(at: outside) }
        try Data("x".utf8).write(to: outside)
        let src = try FolderSource(folder: "tasks", root: r.root)
        for id in ["", ".", "..", "../x.md", "sub/a.md", outside.path] {
            await #expect(throws: ProtocolError.self) { try await src.claim(FabItem(id: id)) }
        }
        await #expect(throws: ProtocolError.self) { try await src.claim(FabItem(id: "ghost.md")) }
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    @Test func subfolderThatIsAShortcutIsNotFollowed() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.root) }
        let outside = URL(fileURLWithPath: "/tmp/collie-outside-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try Data("keep".utf8).write(to: outside.appendingPathComponent("victim.md"))
        try r.put("a.md", "x")
        try FileManager.default.createSymbolicLink(at: r.tasks.appendingPathComponent("doing"), withDestinationURL: outside)
        let src = try FolderSource(folder: "tasks", root: r.root)
        await #expect(throws: ProtocolError.self) { try await src.claim(FabItem(id: "victim.md")) }
        await #expect(throws: ProtocolError.self) { try await src.claim(FabItem(id: "a.md")) }
        #expect(FileManager.default.fileExists(atPath: outside.appendingPathComponent("victim.md").path))
        #expect(r.exists("a.md"))
    }
}

import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private let home = URL(fileURLWithPath: NSHomeDirectory())

private func project(_ files: [String: String] = [:]) throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-fab-\(UUID().uuidString)")
    let folder = dir.appendingPathComponent(".collie/factories")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
    for (name, text) in files { try Data(text.utf8).write(to: folder.appendingPathComponent(name)) }
    return dir
}
private func flow(_ name: String) -> String { "name: \(name)\nsteps:\n  a:\n    agent: x\n    spec: faca\n" }
private let broken = "name: B\nsteps:\n  a:\n    needs: [zz]\n    agent: x\n    spec: faca\n"

@Suite struct FabFilesTests {
    @Test func listaOsTresFormatos() async throws {
        let dir = try project(["a.yaml": flow("A"), "b.yml": flow("B"), "c.json": "{\"name\": \"C\", \"steps\": {\"a\": {\"agent\": \"x\", \"spec\": \"faca\"}}}", "leia.md": flow("N")])
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = await FabFiles.list(root: dir, home: home)
        #expect(found.flows.map(\.id) == ["a", "b", "c"] && found.warnings.isEmpty, "\(found.warnings)")
        #expect(found.flows.map(\.doc.name) == ["A", "B", "C"])
    }

    @Test func idRepetidoGanhaSufixo() async throws {
        let dir = try project(["time.yaml": flow("Yaml"), "time.yml": flow("Yml"), "time.json": "{\"name\": \"Json\", \"steps\": {\"a\": {\"agent\": \"x\", \"spec\": \"f\"}}}"])
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = await FabFiles.list(root: dir, home: home)
        let byId = Dictionary(found.flows.map { ($0.id, $0.doc.name) }) { a, _ in a }
        #expect(byId == ["time": "Yaml", "time-2": "Yml", "time-3": "Json"], "\(byId)")
    }

    @Test func invalidoViraAvisoEFicaFora() async throws {
        let dir = try project(["ok.yaml": flow("Ok"), "quebrado.yml": "name: [", "que\u{202E}brado2.yaml": "name: ["])
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = await FabFiles.list(root: dir, home: home)
        #expect(found.flows.map(\.id) == ["ok"])
        #expect(found.warnings.count == 2 && found.warnings.contains { $0.hasPrefix("quebrado.yml:") }, "\(found.warnings)")
        #expect(found.warnings.allSatisfy { !$0.unicodeScalars.contains("\u{202E}") })
    }

    @Test func comErroDeValidacaoFicaNaLista() async throws {
        let dir = try project(["ruim.yaml": broken])
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = await FabFiles.list(root: dir, home: home)
        #expect(found.flows.map(\.id) == ["ruim"] && found.warnings.isEmpty)
        #expect(found.flows.first?.issues.contains { $0.level == .error } == true)
    }

    @Test func atalhoParaForaEIgnorado() async throws {
        let dir = try project(), out = try project(["fora.yaml": flow("Fora")])
        defer { try? FileManager.default.removeItem(at: dir); try? FileManager.default.removeItem(at: out) }
        let fm = FileManager.default, folder = dir.appendingPathComponent(".collie/factories")
        let target = out.appendingPathComponent(".collie/factories/fora.yaml")
        try fm.createSymbolicLink(at: folder.appendingPathComponent("atalho.yaml"), withDestinationURL: target)
        try fm.linkItem(at: target, to: folder.appendingPathComponent("duro.yaml"))
        #expect(await FabFiles.list(root: dir, home: home).flows.isEmpty)
        try fm.removeItem(at: folder)
        try fm.createSymbolicLink(at: folder, withDestinationURL: out.appendingPathComponent(".collie/factories"))
        #expect(await FabFiles.list(root: dir, home: home).flows.isEmpty)
    }

    @Test func arquivoGrandeEIgnorado() async throws {
        let big = flow("G") + String(repeating: "#", count: FabFormat.maxBytes)
        let dir = try project(["grande.yaml": big, "ok.yaml": flow("Ok")])
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = await FabFiles.list(root: dir, home: home)
        #expect(found.flows.map(\.id) == ["ok"] && found.warnings.count == 1 && found.warnings[0].hasPrefix("grande.yaml:"), "\(found.warnings)")
    }

    @Test func maisDeSessentaEQuatroAvisa() async throws {
        var files: [String: String] = [:]
        for i in 0..<(FabFormat.maxFiles + 3) { files[String(format: "f%03d.yaml", i)] = flow("F\(i)") }
        let dir = try project(files)
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = await FabFiles.list(root: dir, home: home)
        #expect(found.flows.count == FabFormat.maxFiles && found.warnings.count == 1, "\(found.warnings)")
    }

    @Test func raizSemPastaVazio() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("collie-fab-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let found = await FabFiles.list(root: dir, home: home)
        #expect(found.flows.isEmpty && found.warnings.isEmpty)
    }

    @Test func pastaDoHomeNaoEProjeto() async throws {
        let dir = try project(["a.yaml": flow("A")])
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(await FabFiles.list(root: dir, home: dir).flows.isEmpty)
    }

    @Test func writeGravaELeDeVolta() async throws {
        let dir = try project()
        defer { try? FileManager.default.removeItem(at: dir) }
        try await FabFiles.write(id: "novo", text: flow("Novo"), root: dir, replace: false)
        let found = await FabFiles.list(root: dir, home: home)
        #expect(found.flows.map(\.id) == ["novo"] && found.flows.first?.text == flow("Novo"))
        let mode = try FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent(".collie/factories/novo.yaml").path)[.posixPermissions] as? Int
        #expect(mode == 0o644)
    }

    @Test func writeRecusaDocComErro() async throws {
        let dir = try project()
        defer { try? FileManager.default.removeItem(at: dir) }
        await #expect(throws: ProtocolError.self) { try await FabFiles.write(id: "ruim", text: broken, root: dir, replace: false) }
        await #expect(throws: ProtocolError.self) { try await FabFiles.write(id: "ruim", text: "name: [", root: dir, replace: false) }
        #expect(await FabFiles.list(root: dir, home: home).flows.isEmpty)
    }

    @Test func writeRecusaSobrescreverSemReplace() async throws {
        let dir = try project(["a.yaml": flow("Velho")])
        defer { try? FileManager.default.removeItem(at: dir) }
        do { try await FabFiles.write(id: "a", text: flow("Novo"), root: dir, replace: false); Issue.record("sobrescreveu") }
        catch { #expect(error.code == .conflict) }
        #expect(await FabFiles.list(root: dir, home: home).flows.first?.doc.name == "Velho")
        try await FabFiles.write(id: "a", text: flow("Novo"), root: dir, replace: true)
        #expect(await FabFiles.list(root: dir, home: home).flows.map(\.doc.name) == ["Novo"])
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent(".collie/factories/.removed").path)
        #expect(kept.count == 1)
    }

    @Test func writeNaoSaiDoProjeto() async throws {
        let dir = try project()
        defer { try? FileManager.default.removeItem(at: dir) }
        for id in ["../x", "a/b", "..", "", "/etc/x", "A b"] {
            await #expect(throws: ProtocolError.self) { try await FabFiles.write(id: id, text: flow("X"), root: dir, replace: true) }
            await #expect(throws: ProtocolError.self) { try await FabFiles.remove(id: id, root: dir) }
        }
        #expect(!FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("x.yaml").path))
    }

    @Test func removeMoveENaoApaga() async throws {
        let dir = try project(["a.yaml": flow("A")])
        defer { try? FileManager.default.removeItem(at: dir) }
        try await FabFiles.remove(id: "a", root: dir)
        #expect(await FabFiles.list(root: dir, home: home).flows.isEmpty)
        let kept = try FileManager.default.contentsOfDirectory(atPath: dir.appendingPathComponent(".collie/factories/.removed").path)
        #expect(kept.count == 1 && kept[0].hasPrefix("a-") && kept[0].hasSuffix(".yaml"))
        do { try await FabFiles.remove(id: "a", root: dir); Issue.record("removeu duas vezes") }
        catch { #expect(error.code == .notFound) }
    }
}

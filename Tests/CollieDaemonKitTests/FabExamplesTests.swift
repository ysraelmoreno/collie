import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private let examples = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Examples/factories")

private func exampleFiles() throws -> [URL] {
    try FileManager.default.contentsOfDirectory(at: examples, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "yaml" }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
}

@Suite struct FabExamplesTests {
    @Test func todoExemploLeESemErros() throws {
        let files = try exampleFiles()
        #expect(files.count >= 5, "\(files.count) exemplos")
        for file in files {
            let name = file.lastPathComponent
            let text = try String(contentsOf: file, encoding: .utf8)
            do {
                let doc = try FabYAML.parse(text)
                let errors = FabValidator.validate(doc).filter { $0.level == .error }
                #expect(errors.isEmpty, "\(name): \(errors.map(\.message))")
            } catch {
                Issue.record("\(name): \(error.message)")
            }
        }
    }

    @Test func existeUmExemploPorFonte() throws {
        var providers = Set<String>()
        for file in try exampleFiles() {
            let doc = try FabYAML.parse(try String(contentsOf: file, encoding: .utf8))
            for step in doc.steps {
                if case .source(let src) = step.kind { providers.insert(src.provider) }
            }
        }
        #expect(providers == ["github", "command", "mcp", "folder"], "\(providers.sorted())")
    }

    @Test func specDeTarefaEArquivoQueOExemploTraz() throws {
        let prompts = examples.appendingPathComponent("prompts")
        for file in try exampleFiles() {
            let doc = try FabYAML.parse(try String(contentsOf: file, encoding: .utf8))
            for step in doc.steps {
                guard case .task(_, let spec, _, _, _, _) = step.kind else { continue }
                let name = file.lastPathComponent + "/" + step.id
                #expect(spec.hasPrefix("docs/factory/") && spec.hasSuffix(".md") && !spec.contains(" "), "\(name): \(spec)")
                let shipped = prompts.appendingPathComponent(URL(fileURLWithPath: spec).lastPathComponent)
                #expect(FileManager.default.fileExists(atPath: shipped.path), "\(name): \(shipped.path)")
            }
        }
    }

    @Test func fonteDeCadaExemploMontaFeed() throws {
        for file in try exampleFiles() {
            let doc = try FabYAML.parse(try String(contentsOf: file, encoding: .utf8))
            guard let spec = FabFeedBuilder.spec(doc), spec.provider == "command" || spec.provider == "github" else { continue }
            let built = try FabFeedBuilder.build(doc, cwd: examples, runDir: examples, env: [:])
            #expect(built != nil, "\(file.lastPathComponent)")
        }
    }
}

import Testing
import Foundation
@testable import CollieDaemonKit

/// f6-4: the owner's `admin.bay.pr` push never runs a repository hook (spec bays-6/f6-4). The push integration sits in
/// BayPRCommandsTests.swift (an extension of this suite, next to its private repository rig).
@Suite(.serialized, .timeLimit(.minutes(5))) struct BayPRNoHooksTests {
    static func source(_ file: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/CollieDaemonKit/\(file)").standardizedFileURL, encoding: .utf8)
    }

    @Test func hooksIgnoredTextInBothLanguages() throws {
        let src = try Self.source("BayPRCommands.swift")
        #expect(src.contains("os hooks do repositório não foram executados no push do Collie (eles rodam código do projeto fora do sandbox); rode-os você no terminal antes de publicar"))
        #expect(src.contains("the repository's hooks were not run by Collie's push (they run the project's code outside the sandbox); run them yourself in the terminal before publishing"))
    }

    @Test func gitRunnerHasNoRepoHooksSwitch() throws {
        #expect(!(try Self.source("GitRunner.swift")).contains("repoHooks"))
        #expect(!FileManager.default.fileExists(atPath: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/CollieDaemonKit/BayPRHooks.swift").standardizedFileURL.path))
    }
}

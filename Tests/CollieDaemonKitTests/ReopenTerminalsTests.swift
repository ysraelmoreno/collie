import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

private extension CommandRouter {
    func reopenInsert(_ t: TerminalRecord) { ws.terminals.append(t) }
    func reopenPersist() async throws { try await persist() }
    func reopenRecord(_ id: UUID) -> TerminalRecord? { ws.terminals.first { $0.id == id } }
    func reopenRunning(_ id: UUID) async -> Bool { await registry.process(id)?.isRunning == true }
}

private let conversation = "0b8f6c2e-1111-4222-8333-944455556666"

private func terminal(_ preset: Preset, _ command: String? = nil, cwd: String = "/tmp") -> TerminalRecord {
    TerminalRecord(id: UUID(), name: "t-\(UUID().uuidString.prefix(6))", preset: preset, command: command, cwd: cwd, isShepherd: false)
}

/// After an update the daemon brings the running terminals back, each in its own agent and conversation.
@Suite(.serialized) struct ReopenTerminalsTests {
    @Test func eachAgentResumesWithItsOwnFlag() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reopen-\(UUID().uuidString.prefix(8))")
        defer { try? FileManager.default.removeItem(at: dir) }
        func line(_ r: TerminalRecord, session: String?) throws -> String {
            try AgentLaunch.launchSpec(for: r, env: [:], hooksDir: dir, collie: URL(fileURLWithPath: "/opt/collie"), shell: "/bin/zsh",
                                       session: session).arguments.joined(separator: " ")
        }
        #expect(try line(terminal(.claude), session: conversation).hasSuffix(" --resume '\(conversation)'"))
        #expect(try line(terminal(.codex), session: conversation).contains("codex resume '\(conversation)' -c "))
        #expect(try line(terminal(.custom, "cursor-agent"), session: conversation).contains(" --resume '\(conversation)'"))
        let search = try line(terminal(.custom, "codex --search"), session: conversation)
        #expect(search.contains("codex resume '\(conversation)' ") && search.hasSuffix(" --search"))
        for r in [terminal(.claude), terminal(.codex), terminal(.custom, "cursor-agent")] {
            #expect(!(try line(r, session: nil)).contains("resume"))
        }
    }

    @Test func codexNotifyNamesItsThread() {
        #expect(HookPayload.codexThreadId(argJSON: #"{"type":"agent-turn-complete","thread-id":"\#(conversation)"}"#) == conversation)
        #expect(HookPayload.codexThreadId(argJSON: #"{"thread-id":"x; rm -rf /"}"#) == nil)
    }

    @Test func manualRestartKeepsTheConversation() async throws {
        let f = try FakeHome(git: true, socket: false)
        let d = try Daemon(config: testConfig(Paths(root: f.collie), UUID()))
        try await d.start()
        // stands in for the CLI: takes `resume <id>` and stays up
        let fake = URL(fileURLWithPath: SignedAppCheck.realPath(f.repo)).appendingPathComponent("codex")   // no space in the path
        try "#!/bin/sh\nexec /bin/cat\n".write(to: fake, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake.path)
        var t = terminal(.custom, fake.path, cwd: SignedAppCheck.realPath(f.repo))
        t.session = AgentSession(agent: "codex", id: conversation)
        await d.router.reopenInsert(t)
        let out = await d.router.handle(Request(id: "r", token: d.adminToken, command: "admin.restart", args: ["name": .string(t.name)]), peer: getpid())
        #expect(out.ok, "\(out)")
        let rec = await d.router.reopenRecord(t.id), running = await d.router.reopenRunning(t.id)
        #expect(rec?.session?.id == conversation, "running=\(running) rec=\(String(describing: rec))")
        await d.stop()
    }

    @Test func onlyWhatWasRunningComesBack() async throws {
        let f = try FakeHome(git: true, socket: false)
        var config = testConfig(Paths(root: f.collie), UUID())
        config.reopenTerminals = true
        let first = try Daemon(config: config)
        try await first.start()
        let cwd = SignedAppCheck.realPath(f.repo)
        var live = terminal(.custom, "/bin/cat", cwd: cwd), quit = terminal(.custom, "/bin/cat", cwd: cwd)
        live.running = true; quit.running = false
        await first.router.reopenInsert(live)
        await first.router.reopenInsert(quit)
        try await first.router.reopenPersist()
        await first.stop()

        let second = try Daemon(config: config)
        try await second.start()
        #expect(await second.router.reopenRunning(live.id))
        #expect(!(await second.router.reopenRunning(quit.id)))
        #expect(await second.router.reopenRecord(live.id)?.running == true)
        await second.stop()
    }
}

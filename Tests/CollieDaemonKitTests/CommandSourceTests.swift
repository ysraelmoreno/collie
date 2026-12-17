import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@Suite struct CommandSourceTests {
    private func dir() throws -> URL {
        let d = URL(fileURLWithPath: "/tmp/collie-cmd-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func script(_ d: URL, _ name: String, _ body: String) throws -> [String] {
        let url = d.appendingPathComponent(name)
        try Data("#!/bin/sh\n\(body)\n".utf8).write(to: url)
        _ = chmod(url.path, 0o755)
        return [url.path]
    }

    private func source(_ d: URL, _ commands: CommandSource.Commands, timeout: Duration = .seconds(30),
                        env: [String: String] = ["PATH": "/usr/bin:/bin"]) -> CommandSource {
        CommandSource(commands: commands, cwd: d, timeout: timeout, env: env)
    }

    @Test func listNormalizesItems() async throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let list = try script(d, "list.sh", #"""
        cat > "$0.in"
        cat <<'JSON'
        {"items": [{"id": 7, "title": "T", "body": "B", "labels": ["x"], "url": "https://example.test/7", "author": "maintainer-a", "version": "v1", "fields": {"n": 1}}]}
        JSON
        """#)
        let items = try await source(d, .init(list: list)).list(query: "state:ready")
        #expect(items == [FabItem(id: "7", title: "T", body: "B", labels: ["x"], url: "https://example.test/7",
                                   author: "maintainer-a", version: "v1", fields: ["n": "1"])])
        let sent = try String(contentsOf: d.appendingPathComponent("list.sh.in"), encoding: .utf8)
        #expect(sent.contains(#""query":"state:ready""#) && sent.contains(#""op":"list""#))
    }

    @Test func plainArrayIsAccepted() async throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let list = try script(d, "list.sh", #"echo '[{"id": "a"}, {"title": "no id"}, "junk", {"id": "b"}]'"#)
        let items = try await source(d, .init(list: list)).list(query: "")
        #expect(items.map(\.id) == ["a", "b"])
    }

    @Test func invalidJsonIsAnErrorAndLosesNothing() async throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let list = try script(d, "list.sh", #"""
        if [ -f "$(dirname "$0")/ok" ]; then echo '[{"id": "1", "author": "maintainer-a", "version": "1"}]'; else echo 'oops {'; fi
        """#)
        let src = source(d, .init(list: list))
        let intake = try FabIntake(accept: FabAccept(authors: ["maintainer-a"]))
        await #expect(throws: ProtocolError.self) { _ = try await src.list(query: "") }
        #expect(await intake.seenVersions.isEmpty)
        try Data().write(to: d.appendingPathComponent("ok"))
        let admitted = await intake.admit(try await src.list(query: ""))
        #expect(admitted.map(\.id) == ["1"])
    }

    @Test func failingCommandIsAVisibleError() async throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let list = try script(d, "list.sh", "echo 'not logged in' >&2; exit 3")
        do { _ = try await source(d, .init(list: list)).list(query: ""); Issue.record("expected an error") }
        catch let e as ProtocolError { #expect(e.message.contains("3") && e.message.contains("not logged in")) }
    }

    @Test func hungCommandTimesOut() async throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let list = try script(d, "list.sh", "exec tail -f /dev/null")
        do { _ = try await source(d, .init(list: list), timeout: .zero).list(query: ""); Issue.record("expected a timeout") }
        catch let e as ProtocolError { #expect(e.code == .timeout) }
    }

    @Test func discoverReturnsFieldsAndSuggestions() async throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let discover = try script(d, "discover.sh", #"""
        echo '{"statuses": ["todo", "doing\u001b[31m"], "labels": ["bug"], "fields": ["priority"], "capabilities": ["claim", "report"]}'
        """#)
        let list = try script(d, "list.sh", "echo '[]'")
        let found = try await source(d, .init(list: list, discover: discover)).discover()
        #expect(found.statuses == ["todo", "doing [31m"] && found.labels == ["bug"])
        #expect(found.fields == ["priority"] && found.capabilities == ["claim", "report"])
        #expect(try await source(d, .init(list: list)).discover() == FabDiscovery())
    }

    @Test func discoverWithInvalidJsonIsAnError() async throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let discover = try script(d, "discover.sh", "echo nope")
        let list = try script(d, "list.sh", "echo '[]'")
        await #expect(throws: ProtocolError.self) { _ = try await source(d, .init(list: list, discover: discover)).discover() }
    }

    @Test func cleanEnvironment() async throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let list = try script(d, "list.sh", #"""
        printf '[{"id": "e", "body": "gh=%s ssh=%s ai=%s collie=%s home=%s"}]' "${GH_TOKEN-}" "${SSH_AUTH_SOCK-}" "${ANTHROPIC_API_KEY-}" "${COLLIE_TOKEN-}" "${HOME-}"
        """#)
        let env = ["PATH": "/usr/bin:/bin", "HOME": "/home/x", "GH_TOKEN": "tok", "SSH_AUTH_SOCK": "/s", "ANTHROPIC_API_KEY": "k", "COLLIE_TOKEN": "c"]
        let items = try await source(d, .init(list: list), env: env).list(query: "")
        #expect(items.first?.body == "gh= ssh= ai= collie= home=/home/x")
    }

    @Test func claimReportCloseReachTheCommandsAsJsonOnStdin() async throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let list = try script(d, "list.sh", "echo '[]'")
        let claim = try script(d, "claim.sh", #"cat > "$(dirname "$0")/claim.in""#)
        let report = try script(d, "report.sh", #"cat > "$(dirname "$0")/report.in""#)
        let close = try script(d, "close.sh", #"cat > "$(dirname "$0")/close.in""#)
        let src = source(d, .init(list: list, claim: claim, report: report, close: close))
        let it = FabItem(id: "9", title: "$(touch pwned)", body: "`touch pwned`; touch pwned", author: "maintainer-a", version: "1")
        try await src.claim(it)
        try await src.report(it, .needsHuman)
        try await src.close(it, .failed)
        func read(_ n: String) throws -> String { try String(contentsOf: d.appendingPathComponent(n), encoding: .utf8) }
        #expect(try read("claim.in").contains(#""op":"claim""#) && read("claim.in").contains(#""id":"9""#))
        #expect(try read("report.in").contains(#""event":"needsHuman""#))
        #expect(try read("close.in").contains(#""result":"failed""#))
        #expect(!FileManager.default.fileExists(atPath: d.appendingPathComponent("pwned").path))
        #expect(!FileManager.default.fileExists(atPath: "pwned"))
    }

    @Test func notaVaiNoJsonDoReportSemFechar() async throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let list = try script(d, "list.sh", "echo '[]'")
        let report = try script(d, "report.sh", #"cat > "$(dirname "$0")/report.in""#)
        let close = try script(d, "close.sh", #"cat > "$(dirname "$0")/close.in""#)
        let src = source(d, .init(list: list, report: report, close: close))
        try await src.report(FabItem(id: "9"), .done, word: nil, note: "PR aberta\n\u{1b}[31m " + String(repeating: "x", count: 900))
        let sent = try String(contentsOf: d.appendingPathComponent("report.in"), encoding: .utf8)
        let obj = try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: Any]
        let note = obj?["note"] as? String ?? ""
        #expect(obj?["op"] as? String == "report" && obj?["event"] as? String == "done", "\(sent)")
        #expect(note.hasPrefix("PR aberta") && note.count <= 300 && !note.unicodeScalars.contains { $0.value < 0x20 }, "\(sent)")
        #expect(!FileManager.default.fileExists(atPath: d.appendingPathComponent("close.in").path), "\(sent)")
        let plain = String(decoding: FabProcess.payload("report", item: FabItem(id: "9"), event: "done"), as: UTF8.self)
        #expect(!plain.contains("note"), "\(plain)")
    }

    @Test func readOnlyProviderSkipsWrites() async throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        let list = try script(d, "list.sh", "echo '[]'")
        let src = source(d, .init(list: list))
        try await src.claim(FabItem(id: "1"))
        try await src.report(FabItem(id: "1"), .done)
        try await src.close(FabItem(id: "1"), .done)
    }

    @Test func commandsThatLookLikeOptionsOrAssignmentsAreRefused() async throws {
        let d = try dir(); defer { try? FileManager.default.removeItem(at: d) }
        for argv in [[], [""], ["-i"], ["FOO=bar", "ls"], ["ls\u{0}x"]] {
            await #expect(throws: ProtocolError.self) { _ = try await source(d, .init(list: argv)).list(query: "") }
        }
    }
}

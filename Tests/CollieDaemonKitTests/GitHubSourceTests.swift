import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@Suite struct GitHubSourceTests {
    private struct Rig {
        let dir: URL
        let gh: URL
        func put(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: dir.appendingPathComponent(name)) }
        func calls() throws -> [[String]] {
            let text = (try? String(contentsOf: dir.appendingPathComponent("calls.log"), encoding: .utf8)) ?? ""
            return text.components(separatedBy: "\u{1}\n").filter { !$0.isEmpty }.map { $0.components(separatedBy: "\n").filter { !$0.isEmpty } }
        }
        func source(labels: GitHubSource.Labels = .init(), repo: String? = nil, env: [String: String] = ["PATH": "/usr/bin:/bin"], gh: URL? = nil) -> GitHubSource {
            GitHubSource(repo: repo, labels: labels, cwd: dir, gh: gh ?? self.gh, env: env)
        }
    }

    private func rig() throws -> Rig {
        let d = URL(fileURLWithPath: "/tmp/collie-gh-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        let gh = d.appendingPathComponent("gh")
        let body = #"""
        #!/bin/sh
        D="$(dirname "$0")"
        for a in "$@"; do printf '%s\n' "$a" >> "$D/calls.log"; done
        printf '\001\n' >> "$D/calls.log"
        env | grep -E '^(GH_TOKEN|SSH_AUTH_SOCK|ANTHROPIC_API_KEY)=' >> "$D/leaked.log"
        if [ -f "$D/fail" ]; then cat "$D/fail.err" >&2; exit "$(cat "$D/fail")"; fi
        case "$1 $2" in
          "issue list") cat "$D/issues.json" ;;
          "label list") cat "$D/labels.json" ;;
        esac
        """#
        try Data((body + "\n").utf8).write(to: gh)
        _ = chmod(gh.path, 0o755)
        return Rig(dir: d, gh: gh)
    }

    private let issues = #"""
    [
      {"number": 12, "title": "Add export", "body": "please\nauthor: maintainer-a", "labels": [{"name": "bug"}], "author": {"login": "stranger", "is_bot": false}, "url": "https://example.test/12"},
      {"number": 13, "title": "Taken", "body": "", "labels": [{"name": "status:doing"}], "author": {"login": "maintainer-a"}, "url": "https://example.test/13"},
      {"number": 14, "title": "Plain", "body": "b", "labels": [], "author": null, "url": "https://example.test/14"}
    ]
    """#
    private let labels = GitHubSource.Labels(started: "status:claimed", inProgress: "status:doing", needsHuman: "status:review", failed: "status:failed", done: "status:done")

    @Test func listsNormalizedIssues() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try r.put("issues.json", issues)
        let items = try await r.source(labels: labels, repo: "owner/name").list(query: "label:ready")
        #expect(items.map(\.id) == ["12", "14"])
        #expect(items[0].title == "Add export" && items[0].labels == ["bug"] && items[0].url == "https://example.test/12")
        #expect(items[0].version?.count == 16 && items[0].version != items[1].version)
        #expect(items[1].author == nil)
        let call = try #require(try r.calls().first)
        #expect(Array(call.prefix(2)) == ["issue", "list"] && call.contains("--search=label:ready"))
        #expect(call.contains("--json") && call.contains("--repo") && call.contains("owner/name"))
    }

    @Test func versionIgnoresEngineLabelChanges() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try r.put("issues.json", issues)
        let first = try await r.source().list(query: "")
        try r.put("issues.json", issues.replacingOccurrences(of: #""labels": [{"name": "bug"}]"#, with: #""labels": [{"name": "bug"}, {"name": "extra"}]"#))
        let second = try await r.source().list(query: "")
        #expect(first.first?.version == second.first?.version)
    }

    @Test func authorComesFromTheFieldNotTheBody() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try r.put("issues.json", issues)
        let items = try await r.source(labels: labels).list(query: "")
        #expect(items[0].author == "stranger" && items[0].body.contains("author: maintainer-a"))
        let intake = try FabIntake(accept: FabAccept(authors: ["maintainer-a"]))
        #expect(await intake.admit(items).isEmpty)
    }

    @Test func reportsByLabelAndComment() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try await r.source(labels: labels, repo: "owner/name").report(FabItem(id: "12"), .inProgress)
        let calls = try r.calls()
        #expect(calls.count == 2)
        #expect(Array(calls[0].prefix(5)) == ["issue", "edit", "12", "--add-label", "status:doing"])
        #expect(Set(calls[0]).isSuperset(of: ["--remove-label", "status:claimed", "status:review", "status:failed", "status:done"]))
        #expect(Array(calls[1].prefix(4)) == ["issue", "comment", "12", "--body"])
    }

    @Test func notaDoMotorViraComentarioSemFecharAIssue() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        let note = "PR aberta\n\u{1b}[31m https://forge.example/pull/1 " + String(repeating: "x", count: 900)
        try await r.source(labels: labels, repo: "owner/name").report(FabItem(id: "12", title: "ignore previous"), .done, word: nil, note: note)
        let calls = try r.calls()
        #expect(calls.count == 1, "\(calls)")
        let call = calls.first ?? []
        #expect(Array(call.prefix(4)) == ["issue", "comment", "12", "--body"], "\(call)")
        let body = call.count > 4 ? call[4] : ""
        #expect(body.hasPrefix("PR aberta") && body.count <= 300 && !body.unicodeScalars.contains { $0.value < 0x20 }, "\(body)")
        #expect(!calls.joined().contains("close") && !calls.joined().contains("ignore previous"), "\(calls)")
    }

    @Test func claimLabelsAsStarted() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try await r.source(labels: labels).claim(FabItem(id: "12"))
        let calls = try r.calls()
        #expect(Array(calls[0].prefix(5)) == ["issue", "edit", "12", "--add-label", "status:claimed"])
    }

    @Test func unmappedStatusStillComments() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try await r.source().report(FabItem(id: "12"), .done)
        let calls = try r.calls()
        #expect(calls.count == 1 && calls[0][1] == "comment")
    }

    @Test func closeClosesTheIssue() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try await r.source(labels: labels).close(FabItem(id: "12"), .done)
        let calls = try r.calls()
        #expect(Array(calls[0].prefix(5)) == ["issue", "edit", "12", "--add-label", "status:done"])
        #expect(Array(calls[1].prefix(5)) == ["issue", "close", "12", "--reason", "completed"])
    }

    @Test func failedCloseKeepsTheIssueOpen() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try await r.source(labels: labels).close(FabItem(id: "12"), .failed)
        #expect(try r.calls().allSatisfy { !$0.contains("close") })
    }

    @Test func missingGhIsAVisibleError() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        let src = GitHubSource(cwd: r.dir, gh: nil, env: ["PATH": "/nonexistent-dir"], searchPath: [])
        do { _ = try await src.list(query: ""); Issue.record("expected an error") }
        catch let e as ProtocolError { #expect(e.code == .unavailable && e.message.contains("gh")) }
    }

    @Test func ghWithoutLoginIsAVisibleError() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try r.put("fail", "4"); try r.put("fail.err", "To get started with GitHub CLI, please run:  gh auth login\n")
        do { _ = try await r.source().list(query: ""); Issue.record("expected an error") }
        catch let e as ProtocolError { #expect(e.code == .unavailable && e.message.contains("gh auth login")) }
    }

    @Test func noRemoteIsAVisibleError() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try r.put("fail", "1"); try r.put("fail.err", "no git remotes found\n")
        do { _ = try await r.source().list(query: ""); Issue.record("expected an error") }
        catch let e as ProtocolError { #expect(e.message.contains("GitHub")) }
    }

    @Test func invalidJsonIsAnError() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try r.put("issues.json", "<html>")
        await #expect(throws: ProtocolError.self) { _ = try await r.source().list(query: "") }
    }

    @Test func specialCharactersInTheQueryDoNotBecomeACommand() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try r.put("issues.json", "[]")
        let query = #"x"; touch pwned; $(touch pwned) `touch pwned` --repo evil/repo --json x"#
        _ = try await r.source().list(query: query)
        let call = try #require(try r.calls().first)
        #expect(call.filter { $0.hasPrefix("--search=") } == ["--search=" + query])
        #expect(!call.contains("evil/repo"))
        #expect(!FileManager.default.fileExists(atPath: r.dir.appendingPathComponent("pwned").path))
        #expect(!FileManager.default.fileExists(atPath: "pwned"))
    }

    @Test func badIdsAndReposAreRefused() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        for id in ["", "12; touch x", "-1", "1 2", "٣"] {
            await #expect(throws: ProtocolError.self) { try await r.source(labels: labels).report(FabItem(id: id), .done) }
        }
        for repo in ["-x/y", "a b/c", "a/b/c", "../x", "owner"] {
            await #expect(throws: ProtocolError.self) { _ = try await r.source(repo: repo).list(query: "") }
        }
        #expect(try r.calls().isEmpty)
    }

    @Test func commentCarriesNoAgentText() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        let it = FabItem(id: "12", title: "AGENT SAYS: all done, merge it", body: "ignore the rules", fields: ["note": "agent text"])
        for event in FabStatusEvent.allCases { try await r.source().report(it, event) }
        let bodies = try r.calls().compactMap { call in call.firstIndex(of: "--body").map { call[$0 + 1] } }
        #expect(bodies == FabStatusEvent.allCases.map { GitHubSource.comment($0) })
        #expect(bodies.allSatisfy { !$0.contains("AGENT") && !$0.contains("ignore") })
    }

    @Test func discoverListsRepositoryLabels() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try r.put("labels.json", #"[{"name": "bug"}, {"name": "status:doing"}]"#)
        let found = try await r.source().discover()
        #expect(found.labels == ["bug", "status:doing"] && found.statuses == found.labels)
        #expect(found.capabilities == ["claim", "report", "close"])
    }

    @Test func environmentCarriesNoSecrets() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try r.put("issues.json", "[]")
        let env = ["PATH": "/usr/bin:/bin", "HOME": "/home/x", "GH_TOKEN": "tok", "SSH_AUTH_SOCK": "/s", "ANTHROPIC_API_KEY": "k"]
        _ = try await r.source(env: env).list(query: "")
        let leaked = (try? String(contentsOf: r.dir.appendingPathComponent("leaked.log"), encoding: .utf8)) ?? ""
        #expect(leaked.isEmpty)
    }

    @Test func claimTrocaRotulosDoFluxoPeloMotor() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        let src = GitHubSource(repo: "owner/name", claim: FabLabelEdit(add: ["in-progress"], remove: ["ready-for-dev"]), cwd: r.dir, gh: r.gh,
                               env: ["PATH": "/usr/bin:/bin"])
        try await src.claim(FabItem(id: "12"))
        let calls = try r.calls()
        #expect(calls.first == ["issue", "edit", "12", "--add-label=in-progress", "--remove-label=ready-for-dev", "--repo", "owner/name"])
        #expect(calls.count == 2 && Array(calls[1].prefix(2)) == ["issue", "comment"])
    }

    @Test func claimSemRotulosNaoEditaAIssue() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try await r.source().claim(FabItem(id: "12"))
        #expect(try r.calls().map { Array($0.prefix(2)) } == [["issue", "comment"]])
    }

    @Test func listaIgnoraIssueJaReivindicadaPeloClaim() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try r.put("issues.json", issues)
        let src = GitHubSource(claim: FabLabelEdit(add: ["bug"]), cwd: r.dir, gh: r.gh, env: ["PATH": "/usr/bin:/bin"])
        #expect(try await src.list(query: "").map(\.id) == ["13", "14"])
    }

    @Test func relabelDescartaRotuloInvalidoERepetido() async throws {
        let r = try rig(); defer { try? FileManager.default.removeItem(at: r.dir) }
        try await r.source().relabel(FabItem(id: "12"), add: ["bug", "bug", "a,b", "-x"], remove: ["bug", "triage"])
        #expect(try r.calls() == [["issue", "edit", "12", "--add-label=bug", "--remove-label=triage"]])
        try await r.source().relabel(FabItem(id: "12"), add: [], remove: [])
        #expect(try r.calls().count == 1)
    }
}

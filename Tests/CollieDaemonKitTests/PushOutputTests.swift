import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// Bays p6-2: the PR URL and the refusal in the output of `git push` (pure).
@Suite struct PushOutputTests {
    private func remote(_ s: String) throws -> GitRemote { try #require(GitRemote.parse(s)) }
    private func url(_ out: String, _ r: String = "git@github.com:acme/app.git") throws -> String? {
        PushOutput.pullRequestURL(in: out, remote: try remote(r))?.absoluteString
    }
    private func line(_ link: String) -> String { "remote: Create a pull request:\nremote:      \(link)\nremote:\n" }

    // MARK: pullRequestURL

    @Test func githubNewBranch() throws {
        let out = "remote: \nremote: Create a pull request for 'collie/bay/login' on GitHub by visiting:\n"
            + "remote:      https://github.com/acme/app/pull/new/collie/bay/login\nremote:\n"
            + "To github.com:acme/app.git\n * [new branch]      collie/bay/login -> collie/bay/login\n"
        #expect(try url(out) == "https://github.com/acme/app/pull/new/collie/bay/login")
    }

    @Test func gitlabKeepsPercentEncoding() throws {
        let link = "https://gitlab.com/g/p/-/merge_requests/new?merge_request%5Bsource_branch%5D=collie%2Fbay%2Flogin"
        let out = "remote:\nremote: To create a merge request for collie/bay/login, visit:\nremote:   \(link)\nremote:\n"
        #expect(try url(out, "git@gitlab.com:g/p.git") == link)
    }

    @Test func azureSshRemoteAcceptsDevAzureHost() throws {
        let link = "https://dev.azure.com/org/proj/_git/repo/pullrequestcreate?sourceRef=collie/bay/login&targetRef=main"
        #expect(try url(line(link), "git@ssh.dev.azure.com:v3/org/proj/repo") == link)
    }

    @Test func trailingPunctuationIsStripped() throws {
        #expect(try url("remote: see https://github.com/acme/app/pull/new/x>),.\n")
            == "https://github.com/acme/app/pull/new/x")
    }

    @Test(arguments: [
        "https://evil.example/acme/app/pull/new/x",
        "http://github.com/acme/app/pull/new/x",
        "javascript:alert(1)",
        "https://user:tok@github.com/acme/app/pull/new/x",
        "https://github.com@evil.example/acme/app/pull/new/x",
        "https://github.com:8443/acme/app/pull/new/x",
        "https://github.com/acme/app/../../x/pull/new/y",
        "https://github.com/acme/app/pull/new/x\u{7}y",
        "https://github.com/acme/app/pull/new/\u{202E}x",
        "https://github.com/acme/app/settings",
        "data:text/html,https://github.com/acme/app/pull/new/x",
    ])
    func refusedLinks(_ link: String) throws {
        #expect(try url(line(link)) == nil)
    }

    @Test func hugeLinkRefused() throws {
        let link = "https://github.com/acme/app/pull/new/" + String(repeating: "a", count: 3000)
        #expect(try url(line(link)) == nil)
    }

    @Test func port443Accepted() throws {
        #expect(try url(line("https://github.com:443/acme/app/pull/new/x")) == "https://github.com:443/acme/app/pull/new/x")
    }

    @Test func linkOutsideRemoteLineIgnored() throws {
        let out = "pre-push: open https://github.com/acme/app/pull/new/x\n"
            + "    fix: see https://github.com/acme/app/pull/new/y (commit message)\n"
            + "To github.com:acme/app.git\n"
        #expect(try url(out) == nil)
    }

    @Test func firstValidWins() throws {
        let out = "remote: https://github.com/acme/app/pull/new/a\nremote: https://github.com/acme/app/pull/new/b\n"
        #expect(try url(out) == "https://github.com/acme/app/pull/new/a")
    }

    @Test func invalidBeforeValidSkipped() throws {
        let out = "remote: https://evil.example/acme/app/pull/new/a\nremote: https://github.com/acme/app/pull/new/b\n"
        #expect(try url(out) == "https://github.com/acme/app/pull/new/b")
    }

    @Test func noLinkIsNil() throws {
        #expect(try url("To github.com:acme/app.git\n * [new branch]      x -> x\n") == nil)
    }

    // MARK: rejection

    static let protectedCatalog = [
        "remote: error: GH006: Protected branch update failed for refs/heads/main.\nTo github.com:acme/app.git\n ! [remote rejected] main -> main (protected branch hook declined)\nerror: failed to push some refs to 'github.com:acme/app.git'",
        "remote: GitLab: You are not allowed to push code to protected branches on this project.\nTo gitlab.com:g/p.git\n ! [remote rejected] main -> main (pre-receive hook declined)\nerror: failed to push some refs to 'gitlab.com:g/p.git'",
        "remote: error: TF402455: Pushes to this branch are not permitted; you must use a pull request to update this branch.\nTo ssh.dev.azure.com:v3/o/p/r\n ! [remote rejected] main -> main (TF402455: Pushes to this branch are not permitted; you must use a pull request to update this branch.)\nerror: failed to push some refs",
        " ! [remote rejected] main -> main (protected branch hook declined)",
    ]

    @Test(arguments: protectedCatalog)
    func protectedCatalogInAnyCase(_ out: String) {
        for text in [out, out.lowercased(), out.uppercased()] {
            guard case .protected(let l) = PushOutput.rejection(in: text) else {
                Issue.record("not protected: \(text)"); continue
            }
            #expect(!l.isEmpty && !l.contains("\n"))
        }
    }

    @Test func protectedReturnsServerLine() {
        let out = Self.protectedCatalog[0]
        #expect(PushOutput.rejection(in: out)
            == .protected("remote: error: GH006: Protected branch update failed for refs/heads/main."))
    }

    @Test(arguments: [
        "remote: Invalid username or token.\nfatal: Authentication failed for 'https://github.com/acme/app.git/'",
        "git@github.com: Permission denied (publickey).\nfatal: Could not read from remote repository.",
        "fatal: unable to access 'https://github.com/acme/app.git/': Could not resolve host: github.com",
        "ssh: connect to host github.com port 22: Connection timed out\nfatal: Could not read from remote repository.",
        "To github.com:acme/app.git\n ! [rejected]        x -> x (non-fast-forward)\nerror: failed to push some refs to 'github.com:acme/app.git'",
        "pre-push hook declined\nerror: failed to push some refs to 'github.com:acme/app.git'",
        " ! [remote rejected] x -> x (pre-receive hook declined)\nerror: failed to push some refs",
    ])
    func otherRefusals(_ out: String) {
        guard case .other(let l) = PushOutput.rejection(in: out) else {
            Issue.record("expected .other: \(out)"); return
        }
        #expect(!l.isEmpty)
    }

    @Test func otherIsFirstErrorLine() {
        let out = "To github.com:acme/app.git\n ! [rejected]        x -> x (non-fast-forward)\nerror: failed to push some refs"
        #expect(PushOutput.rejection(in: out) == .other(" ! [rejected]        x -> x (non-fast-forward)".trimmingCharacters(in: .whitespaces)))
    }

    @Test func successIsNil() {
        #expect(PushOutput.rejection(in: "To github.com:acme/app.git\n * [new branch]      x -> x\n") == nil)
    }

    @Test func protectedInEchoedCommitIsNil() {
        let out = "    feat: protected branch update failed handling (GH006)\nTo github.com:acme/app.git\n * [new branch]      x -> x\n"
        #expect(PushOutput.rejection(in: out) == nil)
    }

    // MARK: shown

    @Test func credentialRedacted() {
        let s = PushOutput.shown("fatal: unable to access 'https://u:ghp_abc@github.com/x': denied")
        #expect(s.contains("https://***@github.com/x"))
        #expect(!s.contains("ghp_abc") && !s.contains("u:"))
    }

    @Test func credentialHiddenBehindBidiOrControlStillRedacted() {
        for out in ["https://u:ghp_\u{202E}abc@github.com/x", "https://u:ghp_\u{7}abc@github.com/x"] {
            let s = PushOutput.shown(out)
            #expect(!s.contains("ghp_") && !s.contains("abc@"))
        }
    }

    @Test func controlAndBidiRemoved() {
        let s = PushOutput.shown("remote: a\u{1B}[31mb\u{202E}c\u{200B}d\nremote: ok")
        #expect(!s.unicodeScalars.contains { $0.value == 0x1B || $0.properties.generalCategory == .format })
        #expect(s.contains("remote: ok"))
    }

    @Test func blankLinesCollapsed() {
        #expect(PushOutput.shown("a\n\n\n\nb\n\n") == "a\n\nb")
    }

    @Test func longOutputTruncated() {
        L10n.$override.withValue(.pt) {
            let s = PushOutput.shown(String(repeating: "x", count: 10000))
            #expect(s.hasSuffix("…\n(truncado)"))
            #expect(s.count < 2100)
        }
    }

    @Test func truncatedPhraseInEnglish() {
        L10n.$override.withValue(.en) {
            #expect(PushOutput.shown(String(repeating: "x", count: 50), limit: 10).hasSuffix("…\n(truncated)"))
        }
    }

    @Test func shownNeverLeaksToken() {
        let token = "ghp_SECRET123"
        let out = String(repeating: "remote: line\n", count: 300) + "https://bot:\(token)@github.com/a/b\n"
        for limit in [50, 2000, 100_000] {
            #expect(!PushOutput.shown(out, limit: limit).contains(token))
        }
    }

    /// f6-4: the mask runs before the cut at 500. The token starts at character 490 and ends past 500, so a cut first
    /// would keep `https://u:` and 10 characters of it with no `@` left for the redaction to find.
    @Test(arguments: ["remote: error: GH006: Protected branch update failed ", "remote: error: disk quota "])
    func rejectionMasksBeforeTheCut(_ head: String) throws {
        let token = "Qz7VkSECRETt9xLmWq"
        let pad = String(repeating: "a", count: 490 - head.count - " https://u:".count)
        let text = head + pad + " https://u:" + token + "@host.example/acme/app.git"
        let at = try #require(text.range(of: token))
        #expect(text.distance(from: text.startIndex, to: at.lowerBound) == 490)
        let line: String
        switch PushOutput.rejection(in: text) {
        case .protected(let l)?, .other(let l)?: line = l
        case nil: Issue.record("no rejection"); return
        }
        #expect(line.contains("GH006") || line.contains("disk quota"))
        let chars = Array(token)
        for k in 0...(chars.count - 4) { #expect(!line.contains(String(chars[k..<(k + 4)])), "\(line)") }
    }
}

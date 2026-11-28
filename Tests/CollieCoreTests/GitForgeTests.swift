import Testing
import Foundation
@testable import CollieCore

/// Bays p6-1: the provider and the PR-creation URL from a git remote (pure).
@Suite struct GitForgeTests {
    private func remote(_ s: String) throws -> GitRemote { try #require(GitRemote.parse(s)) }
    private func pr(_ s: String, branch: String = "collie/bay/login", target: String = "main") throws -> GitForge.Page {
        GitForge.newPullRequestURL(remote: try remote(s), branch: branch, target: target)
    }
    private let azureURL = "https://dev.azure.com/acme/Meu%20Projeto/_git/app/pullrequestcreate?sourceRef=collie/bay/login&targetRef=main"

    // MARK: parse

    @Test func parsesHTTPSWithGit() throws {
        #expect(try remote("https://github.com/acme/app.git") == GitRemote(host: "github.com", path: ["acme", "app"], scheme: .https, port: nil))
    }

    @Test func parsesHTTPSWithoutGit() throws {
        #expect(try remote("https://github.com/acme/app") == GitRemote(host: "github.com", path: ["acme", "app"], scheme: .https, port: nil))
    }

    @Test func parsesScpLike() throws {
        #expect(try remote("git@github.com:acme/app.git") == GitRemote(host: "github.com", path: ["acme", "app"], scheme: .scp, port: nil))
    }

    @Test func parsesSSH() throws {
        #expect(try remote("ssh://git@github.com/acme/app.git") == GitRemote(host: "github.com", path: ["acme", "app"], scheme: .ssh, port: nil))
    }

    @Test func parsesSSHWithPort() throws {
        #expect(try remote("ssh://git@host:2222/a/b.git") == GitRemote(host: "host", path: ["a", "b"], scheme: .ssh, port: 2222))
    }

    @Test func dropsCredential() throws {
        let r = try remote("https://user:s3cr3t@github.com/acme/app.git")
        #expect(r == GitRemote(host: "github.com", path: ["acme", "app"], scheme: .https, port: nil))
        let all = [r.host, r.scheme.rawValue, String(describing: r), String(reflecting: r)] + r.path
        #expect(!all.contains { $0.contains("s3cr3t") || $0.contains("user") })
    }

    @Test func lowercasesHostAndScheme() throws {
        let r = try remote("HTTPS://GitHub.COM/acme/app")
        #expect(r.host == "github.com")
        #expect(r.scheme == .https)
    }

    @Test func parsesGitScheme() throws {
        #expect(try remote("git://example.org/a/b.git").scheme == .git)
    }

    @Test func refusesLocalAndBlank() {
        for s in ["/tmp/x", "file:///tmp/x", "./x", "../x", "", "   "] { #expect(GitRemote.parse(s) == nil, "\(s)") }
    }

    @Test func refusesControlEmptyHostDotDotAndLong() {
        let long = "https://github.com/" + String(repeating: "a", count: 3000)
        for s in ["https://github.com/acme/app\n", "https://github.com/a\tb", "https:///a", "https://h/../x",
                  "https://h/%2e%2e/x", "git@:a/b", long] {
            #expect(GitRemote.parse(s) == nil, "\(s.prefix(40))")
        }
    }

    @Test func refusesBadPortAndUnknownScheme() {
        for s in ["https://h:abc/a/b", "https://h:0/a/b", "ftp://h/a/b", "scp://h/a/b"] { #expect(GitRemote.parse(s) == nil, "\(s)") }
    }

    // MARK: detect

    @Test func detectsGitHubForms() throws {
        for s in ["https://github.com/acme/app.git", "git@github.com:acme/app.git", "ssh://git@github.com/acme/app.git"] {
            #expect(GitForge.detect(try remote(s)) == .github)
        }
    }

    @Test func detectsGitLab() throws {
        #expect(GitForge.detect(try remote("git@gitlab.com:g/sub/p.git")) == .gitlab)
    }

    @Test func detectsAzureHosts() throws {
        for s in ["https://dev.azure.com/acme/p/_git/app", "git@ssh.dev.azure.com:v3/acme/p/app",
                  "https://acme.visualstudio.com/p/_git/app"] {
            #expect(GitForge.detect(try remote(s)) == .azure, "\(s)")
        }
    }

    @Test func unknownHostsAreNotGuessed() throws {
        for h in ["github.example.com", "gitlab.mycorp.com", "bitbucket.org", "notgithub.com", "github.com.evil.io",
                  "evilgithub.com", "a.b.visualstudio.com", "visualstudio.com"] {
            #expect(GitForge.detect(try remote("https://\(h)/a/b")) == .unknown, "\(h)")
        }
    }

    // MARK: URLs

    @Test func gitHubURL() throws {
        #expect(try pr("git@github.com:acme/app.git") == .url("https://github.com/acme/app/pull/new/collie/bay/login"))
    }

    @Test func gitHubURLDropsPortAndCredential() throws {
        #expect(try pr("https://u:tok@github.com:443/acme/app.git") == .url("https://github.com/acme/app/pull/new/collie/bay/login"))
    }

    @Test func gitLabSubgroupURL() throws {
        #expect(try pr("https://gitlab.com/g/sub/p.git")
            == .url("https://gitlab.com/g/sub/p/-/merge_requests/new?merge_request[source_branch]=collie/bay/login"))
    }

    @Test func azureFormsGiveTheSameURL() throws {
        for s in ["https://dev.azure.com/acme/Meu%20Projeto/_git/app",
                  "https://acme@dev.azure.com/acme/Meu%20Projeto/_git/app",
                  "git@ssh.dev.azure.com:v3/acme/Meu%20Projeto/app",
                  "ssh://git@ssh.dev.azure.com/v3/acme/Meu%20Projeto/app",
                  "https://acme.visualstudio.com/Meu%20Projeto/_git/app",
                  "https://acme.visualstudio.com/DefaultCollection/Meu%20Projeto/_git/app"] {
            #expect(try pr(s) == .url(azureURL), "\(s)")
        }
    }

    @Test func azureEncodesTarget() throws {
        let s = "https://dev.azure.com/acme/p/_git/app"
        #expect(try pr(s, target: "release/1.0")
            == .url("https://dev.azure.com/acme/p/_git/app/pullrequestcreate?sourceRef=collie/bay/login&targetRef=release/1.0"))
        #expect(try pr(s, target: "feat x")
            == .url("https://dev.azure.com/acme/p/_git/app/pullrequestcreate?sourceRef=collie/bay/login&targetRef=feat%20x"))
    }

    @Test func azureEncodesAccents() throws {
        #expect(try pr("https://dev.azure.com/acme/Projeção/_git/app")
            == .url("https://dev.azure.com/acme/Proje%C3%A7%C3%A3o/_git/app/pullrequestcreate?sourceRef=collie/bay/login&targetRef=main"))
    }

    @Test func nonBayBranchIsNone() throws {
        for b in ["main", "collie/lane/x", "collie/bay/../x", "collie/bay/Login", "collie/bay/" + String(repeating: "a", count: 41),
                  "collie/bay/", "collie/bay/-x"] {
            #expect(try pr("https://github.com/acme/app", branch: b) == .none(remotePage: nil), "\(b)")
        }
        #expect(try pr("https://github.com/acme/app", branch: "collie/bay/" + String(repeating: "a", count: 40)) != .none(remotePage: nil))
    }

    @Test func azureWithoutTargetIsNone() throws {
        #expect(try pr("https://dev.azure.com/acme/p/_git/app", target: "") == .none(remotePage: nil))
        #expect(try pr("https://dev.azure.com/acme/p/_git/app", target: "a/../b") == .none(remotePage: nil))
    }

    @Test func gitHubWithThreeSegmentsIsNone() throws {
        #expect(try pr("https://github.com/acme/app/extra") == .none(remotePage: nil))
        #expect(try pr("https://github.com/acme") == .none(remotePage: nil))
    }

    @Test func malformedAzurePathIsNone() throws {
        #expect(try pr("https://dev.azure.com/acme/p/app") == .none(remotePage: nil))
    }

    @Test func unknownHTTPSGivesRemotePage() throws {
        #expect(try pr("https://bob:tok@git.mycorp.com/team/app.git") == .none(remotePage: "https://git.mycorp.com/team/app"))
    }

    @Test func unknownSSHGivesNoPage() throws {
        #expect(try pr("git@git.mycorp.com:team/app.git") == .none(remotePage: nil))
        #expect(try pr("ssh://git@git.mycorp.com/team/app.git") == .none(remotePage: nil))
    }

    @Test func noResultLeaksCredentialOrDotDot() throws {
        let remotes = ["https://user:s3cr3t@github.com/acme/app.git", "git@github.com:acme/app.git",
                       "https://user:s3cr3t@gitlab.com/g/sub/p.git", "https://acme@dev.azure.com/acme/Meu%20Projeto/_git/app",
                       "git@ssh.dev.azure.com:v3/acme/Meu%20Projeto/app", "https://user:s3cr3t@acme.visualstudio.com/p/_git/app",
                       "https://user:s3cr3t@git.mycorp.com:8443/team/app.git", "git@git.mycorp.com:team/app.git"]
        let branches = ["collie/bay/login", "main", "collie/bay/../x", "collie/bay/a@b"]
        let targets = ["main", "release/1.0", "feat x", "", "a@b", "x\ny"]
        for s in remotes {
            for b in branches {
                for t in targets {
                    let out: String?
                    switch try pr(s, branch: b, target: t) {
                    case .url(let u): out = u
                    case .none(let page): out = page
                    }
                    guard let o = out else { continue }
                    #expect(!o.contains("@") && !o.contains("s3cr3t") && !o.contains("..")
                        && !o.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }, "\(o)")
                }
            }
        }
    }
}

import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hb4: the `deny` is not got around with wrappers, options before the subcommand or a dynamic word, and a payload too
/// big for the harness is refused (docs/superpowers/specs/harness2/hb4.md).
private let pushRule = HarnessConfig.Deny(match: "git push*", mode: .block, message: "push só pelo laço")
private let publishRule = HarnessConfig.Deny(match: "npm publish*", mode: .block, message: "publish é do dono")
private func verdict(_ command: String, _ deny: [HarnessConfig.Deny] = [pushRule]) -> HarnessVerdict {
    var h = HarnessConfig()
    h.deny = deny
    return HarnessMatcher.evaluate(command: command, config: h, checkPassed: { _ in false })
}

private let root = "/repo"
private let file = """
{ "version": 1, "smoke": "echo smoke",
  "harness": { "edit": [ { "paths": ["Sources/*"], "run": "scripts/ci/lint.sh" } ],
    "guardrails": { "deny": [ { "match": "git push*", "mode": "block", "message": "push é do dono" } ],
                    "protect": ["scripts/ci/**"] } } }
"""
private func loaded() throws -> HarnessHook.Loaded {
    switch ProjectWorkConfig.parse(Data(file.utf8)) {
    case .success(let ok): return .file(ok.config)
    case .failure(let e): throw ProtocolError(code: .invalidArgs, message: "bad fixture: \(e.message)")
    }
}
/// In the agents' order (the tool and its path before the content).
private func payload(_ tool: String, _ input: KeyValuePairs<String, String>) -> Data {
    func j(_ s: String) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self) }
    let fields = input.map { "\(j($0.key)):\(j($0.value))" }.joined(separator: ",")
    return Data("{\"session_id\":\"s1\",\"cwd\":\(j(root)),\"tool_name\":\(j(tool)),\"tool_input\":{\(fields)}}".utf8)
}
private func pretool(_ p: Data, cursor: Bool = false) async throws -> HarnessHook.Reply {
    var s = HarnessHook.Session()
    if cursor { return await HarnessHook.cursorPretool(payload: p, loaded: try loaded(), loopRunning: false, root: root, session: &s, ask: { _ in nil }) }
    return await HarnessHook.pretool(payload: p, loaded: try loaded(), loopRunning: false, root: root, session: &s, ask: { _ in nil })
}
/// What `claude-pretool` sends: the payload itself up to 1 MiB, else its cut head.
private func sent(_ p: Data) -> Data { p.count <= HarnessHook.maxPayload ? p : HarnessHook.oversized(head: p.prefix(HarnessHook.maxPayload)) }
private func isDeny(_ r: HarnessHook.Reply, _ text: String) -> Bool { if case .deny(let s) = r { s.contains(text) } else { false } }

struct HarnessWrapperTests {
    // MARK: wrappers

    @Test func appleAndProcessWrappersAreSeenThrough() {
        for c in ["arch -arm64 git push", "arch -arch x86_64 -e A=1 git push", "xcrun git push", "xcrun --sdk macosx git push",
                  "caffeinate git push", "caffeinate -i -w 42 git push", "script -q /dev/null git push", "setsid -w git push",
                  "ionice -c 2 -n 7 git push", "chroot --userspec=me / git push", "sandbox-exec -p '(version 1)' git push",
                  "nice -n 5 git push", "stdbuf -o L git push", "exec -a x git push", "builtin git push", "timeout -s KILL 5 git push"] {
            #expect(verdict(c).rule == .deny(pushRule), "\(c)")
        }
    }

    @Test func scriptDashCIsACommand() {
        #expect(verdict("script -q -c 'git push' /dev/null").rule == .deny(pushRule))
        #expect(verdict("script --command='git push' log").rule == .deny(pushRule))
    }

    @Test func envSplitStringIsACommand() {
        for c in ["env -S'git push'", "env -S 'git push'", "env --split-string='git push'", "env --split-string 'git push'"] {
            #expect(verdict(c).rule == .deny(pushRule), "\(c)")
        }
    }

    @Test func trapAndCoprocRunTheirCommand() {
        #expect(verdict("trap 'git push' EXIT").rule == .deny(pushRule))
        #expect(verdict("trap -- \"ls; git push\" INT TERM").rule == .deny(pushRule))
        #expect(verdict("coproc git push").rule == .deny(pushRule))
        #expect(verdict("coproc P { git push; }").rule == .deny(pushRule))
        #expect(verdict("trap - EXIT") == .allow)
        #expect(verdict("coproc ls") == .allow)
    }

    // MARK: scripts from stdin and process substitution

    @Test func shellFromProcessSubstitutionFailsClosed() {
        #expect(verdict("bash <(echo git push)").rule == .deny(pushRule))
        #expect(verdict("source <(echo git push)").rule == .deny(pushRule))
        #expect(verdict("diff <(ls) >(git push)").rule == .deny(pushRule))
    }

    @Test func shellAndSourceFromStdinRunTheText() {
        for c in ["bash /dev/stdin <<< 'git push'", "sh <<< 'git push'", "zsh -s <<< \"git push\"", "source /dev/stdin <<< 'git push'",
                  ". /dev/stdin <<< 'git push'", "bash <<'EOF'\nls\ngit push\nEOF", "source /dev/stdin <<EOF\ngit push\nEOF"] {
            #expect(verdict(c).rule == .deny(pushRule), "\(c)")
        }
        #expect(verdict("bash <<'EOF'\nls\ngit status\nEOF") == .allow)
        #expect(verdict("bash /dev/stdin <<< 'echo hi'") == .allow)
    }

    @Test func ordinaryScriptsAndSourcesStayAllowed() {
        // the review of attempt 1: a dynamic or globbed script path is not opaque
        for c in ["bash $f", "bash \"$SCRIPT\"", "bash ./*.sh", "source \"$NVM_DIR/nvm.sh\"", ". $f", "bash scripts/x.sh", "source ~/.zshrc"] {
            #expect(verdict(c) == .allow, "\(c)")
        }
    }

    // MARK: options before the subcommand, dynamic words

    @Test func toolOptionsBeforeTheSubcommandAreSkipped() {
        #expect(verdict("npm --loglevel warn publish", [publishRule]).rule == .deny(publishRule))
        #expect(verdict("npm -w pkg --tag=beta publish --access public", [publishRule]).rule == .deny(publishRule))
        // an unknown option is tried as a flag and with a value, never reordered
        #expect(verdict("npm --weird publish", [publishRule]).rule == .deny(publishRule))
        #expect(verdict("npm --weird v publish", [publishRule]).rule == .deny(publishRule))
        #expect(verdict("npm --loglevel publish install", [publishRule]) == .allow)
        let d = HarnessConfig.Deny(match: "kubectl delete*", mode: .block, message: nil)
        #expect(verdict("kubectl -n prod --context x delete pod a", [d]).rule == .deny(d))
        #expect(verdict("git -c k=v push").rule == .deny(pushRule))
    }

    @Test func aDynamicWordIsAWildcardForABlockRule() {
        #expect(verdict("x=publish; npm $x", [publishRule]).rule == .deny(publishRule))
        #expect(verdict("npm \"$(echo publish)\" --dry-run", [publishRule]).rule == .deny(publishRule))
        #expect(verdict("$cmd push").rule == .deny(pushRule))
        #expect(verdict("echo $x", [publishRule]) == .allow)
        let soft = HarnessConfig.Deny(match: "npm publish*", mode: .advisory, message: nil)
        #expect(verdict("npm $x", [soft]) == .allow)
    }

    @Test func benignCommandsStayAllowed() {
        #expect(verdict("echo 'git push'") == .allow)
        #expect(verdict("git status") == .allow)
        #expect(verdict("npm install", [publishRule]) == .allow)
    }

    @Test func tooDeepFailsClosed() {
        func nested(_ n: Int) -> String { (0..<n).reduce("git status") { c, k in "bash <<'E\(k)'\n\(c)\nE\(k)" } }
        #expect(verdict(nested(3)) == .allow)
        #expect(verdict(nested(HarnessMatcher.maxDepth + 2)).rule == .deny(pushRule))
    }

    // MARK: payload too big

    @Test func bigBashPayloadIsDenied() async throws {
        let body = String(repeating: "x", count: 70_000)
        let r = try await pretool(sent(payload("Bash", ["command": "cat <<'EOF' > out.txt\n\(body)\nEOF"])))
        #expect(isDeny(r, "push é do dono"), "\(r)")
        let huge = try await pretool(sent(payload("Bash", ["command": "echo " + String(repeating: "y", count: HarnessHook.maxPayload)])))
        #expect(isDeny(huge, HarnessHook.tooLarge), "\(huge)")
        let cursor = try await pretool(sent(payload("Shell", ["command": "echo " + String(repeating: "y", count: HarnessHook.maxPayload)])), cursor: true)
        #expect(isDeny(cursor, HarnessHook.tooLarge), "\(cursor)")
    }

    @Test func bigWriteIsDecidedByItsPath() async throws {
        let big = String(repeating: "z", count: 70_000), huge = String(repeating: "z", count: HarnessHook.maxPayload + 10)
        #expect(isDeny(try await pretool(sent(payload("Write", ["file_path": "scripts/ci/x.sh", "content": big]))), "scripts/ci/**"))
        #expect(isDeny(try await pretool(sent(payload("Write", ["file_path": "scripts/ci/x.sh", "content": huge]))), "scripts/ci/**"))
        let benign = try await pretool(sent(payload("Write", ["file_path": "Sources/A/x.swift", "content": huge])))
        #expect(!isDeny(benign, ""), "\(benign)")
        #expect(benign.text?.contains("scripts/ci/lint.sh") == true, "\(benign)")
        #expect(isDeny(try await pretool(sent(payload("Write", ["path": "scripts/ci/x.sh", "content": huge])), cursor: true), "scripts/ci/**"))
    }

    @Test func bigWriteWithoutAPathInItsHeadIsDenied() async throws {
        // the path after more than 1 MiB of content: the head cannot tell
        let head = "{\"tool_name\":\"Write\",\"tool_input\":{\"content\":\"" + String(repeating: "z", count: HarnessHook.maxPayload) + "\",\"file_path\":\"Sources/x.swift\"}}"
        let r = try await pretool(sent(Data(head.utf8)))
        #expect(isDeny(r, HarnessHook.tooLarge), "\(r)")
        // nor the tool
        let blind = "{\"tool_input\":{\"content\":\"" + String(repeating: "z", count: HarnessHook.maxPayload) + "\"},\"tool_name\":\"Write\"}"
        #expect(isDeny(try await pretool(sent(Data(blind.utf8))), HarnessHook.tooLarge))
        #expect(isDeny(try await pretool(sent(Data(blind.utf8)), cursor: true), HarnessHook.tooLarge))
    }

    @Test func oversizedKeepsToolPathCwdAndSession() throws {
        let p = payload("Write", ["file_path": "a \"b\".swift", "content": String(repeating: "q", count: 2000)])
        let o = try #require(try JSONSerialization.jsonObject(with: HarnessHook.oversized(head: p.prefix(1500))) as? [String: Any])
        #expect(o["tool_name"] as? String == "Write" && o["cwd"] as? String == root && o["session_id"] as? String == "s1")
        #expect((o["tool_input"] as? [String: String])?["file_path"] == "a \"b\".swift")
    }
}


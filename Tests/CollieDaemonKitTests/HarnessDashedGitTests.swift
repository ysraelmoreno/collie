import Testing
import Foundation
import CollieCore

/// hc3: the `git-<subcommand>` binary in `libexec/git-core` counts as `git <subcommand>`
/// (docs/superpowers/specs/harness3/hc3.md).
private let push = HarnessConfig.Deny(match: "git push*", mode: .block, message: "push só pelo laço")
private let reset = HarnessConfig.Deny(match: "git reset --hard*", mode: .block)
private func verdict(_ command: String, _ deny: [HarnessConfig.Deny] = []) -> HarnessVerdict {
    var h = HarnessConfig()
    h.deny = deny
    return HarnessMatcher.evaluate(command: command, config: h, checkPassed: { _ in false })
}
private func blocked(_ command: String, by deny: HarnessConfig.Deny) -> Bool {
    let v = verdict(command, [deny])
    return v.severity == 3 && v.rule == .deny(deny)
}
private func blockedBy(_ command: String, _ b: HarnessMatcher.BuiltIn) -> Bool {
    let v = verdict(command)
    return v.severity == 3 && v.rule == .builtIn(b)
}
private let cltCore = "/Library/Developer/CommandLineTools/usr/libexec/git-core"
private let xcodeCore = "/Applications/Xcode.app/Contents/Developer/usr/libexec/git-core"
private let brewCore = "/opt/homebrew/opt/git/libexec/git-core"

struct HarnessDashedGitTests {
    @Test func dashedPushHitsTheDenyRuleFromEveryGitCore() {
        for core in [cltCore, xcodeCore, brewCore] {
            #expect(blocked("\(core)/git-push origin main", by: push), "\(core)")
        }
    }

    @Test func dashedCommitNoVerifyHitsTheBuiltIn() {
        #expect(blockedBy("\(cltCore)/git-commit --no-verify -m x", .noVerify))
        #expect(blockedBy("\(cltCore)/git-commit -n -m x", .noVerify))
    }

    @Test func dashedConfigAliasHitsTheBuiltIn() {
        #expect(blockedBy("\(cltCore)/git-config alias.c 'commit --no-verify'", .gitAlias))
    }

    @Test func dashedResetHardHitsTheDenyRule() {
        #expect(blocked("\(brewCore)/git-reset --hard HEAD~1", by: reset))
    }

    @Test func relativePathBlocks() {
        #expect(blocked("./git-push origin main", by: push))
        #expect(blocked("cd \(cltCore) && ./git-push origin main", by: push))
    }

    @Test func throughWrappersBlocks() {
        for c in ["env \(cltCore)/git-push origin main", "env FOO=1 ./git-push", "command \(cltCore)/git-push",
                  "exec \(cltCore)/git-push", "nohup git-push origin main"] {
            #expect(blocked(c, by: push), "\(c)")
        }
    }

    @Test func insideShDashCAndAfterAndBlocks() {
        #expect(blocked("sh -c '\(cltCore)/git-push origin main'", by: push))
        #expect(blocked("ls && \(cltCore)/git-push origin main", by: push))
        #expect(blockedBy("bash -c '\(cltCore)/git-commit --no-verify -m x'", .noVerify))
        #expect(blockedBy("ls && ./git-commit --no-verify", .noVerify))
    }

    @Test func toolsThatAreNotGitSubcommandsAreLeftAlone() {
        for c in ["git-lfs push origin main", "\(brewCore)/git-crypt unlock", "./git-foo push", "git-lfs --no-verify"] {
            #expect(verdict(c, [push]) == .allow, "\(c)")
        }
    }

    @Test func plainGitStillMatches() {
        #expect(blocked("git push origin main", by: push))
        #expect(verdict("\(cltCore)/git-status") == .allow)
    }
}

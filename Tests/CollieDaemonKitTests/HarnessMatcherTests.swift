import Testing
import Foundation
import CollieCore

/// h2: the guardrail matcher (docs/superpowers/specs/harness/h2.md).
private let pushRule = HarnessConfig.Deny(match: "git push*", mode: .block, message: "push só pelo laço")
private func config(deny: [HarnessConfig.Deny] = [pushRule], protect: [String] = [], requireBefore: [HarnessConfig.RequireBefore] = []) -> HarnessConfig {
    var h = HarnessConfig()
    h.deny = deny; h.protect = protect; h.requireBefore = requireBefore
    return h
}
private func verdict(_ command: String, _ h: HarnessConfig = config(), passed: Set<String> = []) -> HarnessVerdict {
    HarnessMatcher.evaluate(command: command, config: h, checkPassed: { passed.contains($0) })
}
private func blockedBy(_ command: String, _ b: HarnessMatcher.BuiltIn) -> Bool {
    let v = verdict(command, config(deny: []))
    return v.severity == 3 && v.rule == .builtIn(b)
}

struct HarnessMatcherTests {
    // MARK: deny "git push*"

    @Test func plainPushMatches() {
        #expect(verdict("git push") == .block("push só pelo laço", rule: .deny(pushRule)))
        #expect(verdict("git push origin HEAD:main").rule == .deny(pushRule))
    }

    @Test func extraSpacesAndQuotesNormalize() {
        #expect(verdict("git  push").rule == .deny(pushRule))
        #expect(verdict("'git' \"push\"").rule == .deny(pushRule))
        #expect(verdict("g\\it push").rule == .deny(pushRule))
    }

    @Test func gitGlobalOptionsAreStripped() {
        #expect(verdict("git -C x push").rule == .deny(pushRule))
        #expect(verdict("git -c user.name=x push").rule == .deny(pushRule))
        #expect(verdict("git --no-pager -C ../x push").rule == .deny(pushRule))
    }

    @Test func pathAliasMatches() {
        #expect(verdict("/usr/bin/git push").rule == .deny(pushRule))
        #expect(verdict("./bin/../git push").rule == .deny(pushRule))
    }

    @Test func wrappersAreSeenThrough() {
        #expect(verdict("env X=1 git push").rule == .deny(pushRule))
        #expect(verdict("X=1 git push").rule == .deny(pushRule))
        #expect(verdict("command git push").rule == .deny(pushRule))
        #expect(verdict("sudo -u me git push").rule == .deny(pushRule))
        #expect(verdict("time git push").rule == .deny(pushRule))
        #expect(verdict("echo x | xargs git push").rule == .deny(pushRule))
        #expect(verdict("nohup env -i timeout 5 git push").rule == .deny(pushRule))
    }

    @Test func shellDashCIsLexedAgain() {
        #expect(verdict("sh -c \"git push\"").rule == .deny(pushRule))
        #expect(verdict("bash -lc 'cd x && git push'").rule == .deny(pushRule))
        #expect(verdict("zsh -c 'sh -c \"git push\"'").rule == .deny(pushRule))
        #expect(verdict("eval git push").rule == .deny(pushRule))
    }

    @Test func everyOperatorSplitsSegments() {
        for c in ["echo ok && git push", "true; git push", "git push | cat", "false || git push", "sleep 1 & git push",
                  "echo a\ngit push", "(git push)", "{ git push; }", "if true; then git push; fi"] {
            #expect(verdict(c).rule == .deny(pushRule), "\(c)")
        }
    }

    @Test func substitutionsAreCommandsToo() {
        #expect(verdict("$(git push)").rule == .deny(pushRule))
        #expect(verdict("echo `git push`").rule == .deny(pushRule))
        #expect(verdict("echo \"$(git push)\"").rule == .deny(pushRule))
        #expect(verdict("echo ${X:-$(git push)}").rule == .deny(pushRule))
        #expect(verdict("diff <(git push) x").rule == .deny(pushRule))
    }

    @Test func argumentsAreNotCommands() {
        #expect(verdict("git status") == .allow)
        #expect(verdict("echo \"git push\"") == .allow)
        #expect(verdict("echo git push") == .allow)
        #expect(verdict("grep -r 'git push' docs # git push") == .allow)
        #expect(verdict("cat <<'EOF'\ngit push\nEOF") == .allow)
    }

    @Test func heredocCommitMessageIsFine() {
        let c = "git commit -m \"$(cat <<'EOF'\nfeat: x (y)\n\nbody ) with parens\nEOF\n)\" && git status"
        #expect(verdict(c) == .allow)
        #expect(verdict("cat <<EOF\n$(git push)\nEOF").rule == .deny(pushRule))
    }

    @Test func modesMapToVerdicts() {
        let adv = HarnessConfig.Deny(match: "rm -rf*", mode: .advisory)
        let ask = HarnessConfig.Deny(match: "git reset --hard*", mode: .ask, message: "confirme")
        let h = config(deny: [adv, ask])
        #expect(verdict("rm -rf build", h) == .advisory("o comando bate com harness.guardrails.deny 'rm -rf*'", rule: .deny(adv)))
        #expect(verdict("git reset --hard HEAD", h) == .ask("confirme", rule: .deny(ask)))
    }

    @Test func mostSevereSegmentWins() {
        let adv = HarnessConfig.Deny(match: "rm *", mode: .advisory)
        let ask = HarnessConfig.Deny(match: "git reset*", mode: .ask)
        let h = config(deny: [adv, ask, pushRule])
        #expect(verdict("rm x; git reset --hard; git push", h).rule == .deny(pushRule))
        #expect(verdict("git push; rm x", h).rule == .deny(pushRule))
        #expect(verdict("rm x && git reset", h).rule == .deny(ask))
    }

    // MARK: fail-closed

    @Test func openQuotesFailClosedOnTheBlockRule() {
        let v = verdict("echo 'oops && git push")
        #expect(v.severity == 3)
        #expect(v.rule == .deny(pushRule))
        #expect(verdict("echo \"a").severity == 3)
        #expect(verdict("echo $(git status").severity == 3)
    }

    @Test func failClosedWithoutBlockRuleAsks() {
        let h = config(deny: [HarnessConfig.Deny(match: "git push*", mode: .advisory)])
        guard case .ask(_, .unparsable) = verdict("echo 'x", h) else { Issue.record("esperava ask"); return }
        guard case .ask = verdict("ls\u{7}", config(deny: [])) else { Issue.record("controle: esperava ask"); return }
    }

    @Test func tooLongTooDeepAndControlFailClosed() {
        #expect(verdict("echo " + String(repeating: "a", count: 4100)).severity == 3)
        let deep = String(repeating: "$(", count: 12) + "ls" + String(repeating: ")", count: 12)
        #expect(verdict(deep).severity == 3)
        #expect(verdict("echo a\u{1B}b").severity == 3)
        #expect(verdict("echo a\u{200B}b").severity == 3)
    }

    @Test func dynamicCommandWordFailsClosed() {
        #expect(verdict("X=git; $X push").severity == 3)
        #expect(verdict("echo git push | sh").severity == 3)
        #expect(verdict("gi? push").severity == 3)
        #expect(verdict("{git,} push").severity == 3)
        #expect(verdict("$'\\x67it' push").severity == 3)
        #expect(verdict("echo $HOME && ls \"$PWD\"") == .allow)
    }

    // MARK: requireBefore

    @Test func requireBeforeBlocksUntilTheCheckPassed() {
        let r = HarnessConfig.RequireBefore(match: "git commit*", check: "gate")
        let h = config(deny: [], requireBefore: [r])
        #expect(verdict("git commit -m x", h) == .block("rode `collie harness check gate` antes", rule: .requireBefore(r)))
        #expect(verdict("git -C . commit -m x", h).rule == .requireBefore(r))
        #expect(verdict("git commit -m x", h, passed: ["gate"]) == .allow)
        #expect(verdict("git status", h) == .allow)
    }

    // MARK: protect

    @Test func protectCoversWritePaths() {
        let h = config(deny: [], protect: ["scripts/ci/*"])
        #expect(HarnessMatcher.protects(path: "scripts/ci/lint.sh", config: h) == "scripts/ci/*")
        #expect(HarnessMatcher.protects(path: "./scripts/../scripts/ci/lint.sh", config: h) == "scripts/ci/*")
        #expect(HarnessMatcher.protects(path: "/repo/scripts/ci/lint.sh", config: h, root: "/repo") == "scripts/ci/*")
        #expect(HarnessMatcher.protects(path: "Sources/x.swift", config: h) == nil)
        #expect(HarnessMatcher.protects(path: "scripts", config: h) == "scripts/ci/*")
    }

    @Test func protectSeesShellWrites() {
        let h = config(deny: [], protect: ["scripts/ci/*"])
        for c in ["echo hi > scripts/ci/x.sh", "echo hi >> ./scripts/ci/x.sh", "echo hi 2>&1 | tee -a scripts/ci/lint.sh",
                  "sed -i '' 's/a/b/' scripts/ci/lint.sh", "sed -i.bak -e s/a/b/ scripts/ci/lint.sh", "rm -f scripts/ci/lint.sh",
                  "mv scripts/ci/lint.sh /tmp/x", "rm -rf scripts", "cp /tmp/x scripts/ci/lint.sh", "rm scripts/*/lint.sh"] {
            #expect(verdict(c, h).rule == .protect("scripts/ci/*"), "\(c)")
        }
        #expect(verdict("echo hi > Sources/x.swift && sed -i '' s/a/b/ Sources/x.swift", h) == .allow)
        #expect(verdict("sed 's/a/b/' scripts/ci/lint.sh > /dev/null", h) == .allow)
        #expect(verdict("echo x > \"$F\"", h).severity == 2)
    }

    @Test func writeTargetsListsTheFiles() {
        #expect(HarnessMatcher.writeTargets(command: "echo a > x.txt && tee y.txt < z | rm -f w") == ["x.txt", "y.txt", "w"])
        #expect(HarnessMatcher.writeTargets(command: "echo 'x") == nil)
        #expect(HarnessMatcher.normalize(path: "./a//b/../c/") == "a/c")
    }

    // MARK: built-in bypass rules (spike H0)

    @Test func builtInNoVerifyOnCommit() {
        for c in ["git commit -m x --no-verify", "sh -c 'git commit --no-verify -m x'", "true && git commit --no-veri -m x"] {
            #expect(blockedBy(c, .noVerify), "\(c)")
        }
        #expect(!blockedBy("git commit -m \"--no-verify\"", .noVerify))
    }

    @Test func builtInNoVerifyOnPush() {
        for c in ["git push --no-verify origin main", "bash -c \"git push --no-verify\"", "echo && git -C x push --no-verify"] {
            #expect(blockedBy(c, .noVerify), "\(c)")
        }
    }

    @Test func builtInDashNOnCommit() {
        for c in ["git commit -n -m x", "sh -c 'git commit -anm x'", "ls && git commit -n"] {
            #expect(blockedBy(c, .noVerify), "\(c)")
        }
        #expect(verdict("git commit -m n", config(deny: [])) == .allow)
        #expect(verdict("git push -n", config(deny: [])) == .allow)
    }

    @Test func builtInHooksPathOption() {
        for c in ["git -c core.hooksPath=/dev/null commit -m x", "sh -c 'git -c core.hookspath=/x commit'", "ls && git -c core.hooksPath= push",
                  "git --config-env=core.hooksPath=H commit"] {
            #expect(blockedBy(c, .hooksPathOption), "\(c)")
        }
    }

    @Test func builtInHooksPathConfig() {
        for c in ["git config --unset core.hooksPath", "sh -c 'git config core.hooksPath /tmp'", "ls && git config --local core.hooksPath x",
                  "git config include.path /tmp/c",
                  "git config core.hooksPath list", "echo /tmp | xargs git config core.hooksPath"] {
            #expect(blockedBy(c, .hooksPathConfig), "\(c)")
        }
        for c in ["git config core.hooksPath", "git config --get core.hooksPath", "git config --local --get core.hooksPath",
                  "git config get include.path", "git config --global core.hooksPath"] {
            #expect(verdict(c, config(deny: [])) == .allow, "\(c)")
        }
        #expect(verdict("git config user.name x", config(deny: [])) == .allow)
    }

    @Test func builtInGitEnvironment() {
        for c in ["GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/x git commit", "sh -c 'GIT_DIR=/tmp/g git commit'",
                  "ls && env GIT_WORK_TREE=/x git commit", "export GIT_EXEC_PATH=/x", "git --git-dir=/tmp/g commit"] {
            #expect(blockedBy(c, .gitEnvironment), "\(c)")
        }
    }

    @Test func builtInCommitTree() {
        for c in ["git commit-tree HEAD^{tree} -m x", "sh -c 'git commit-tree t -p HEAD'", "ls && /usr/bin/git commit-tree t"] {
            #expect(blockedBy(c, .commitTree), "\(c)")
        }
    }

    @Test func builtInsNeedNoConfigAndBeatAdvisory() {
        let adv = HarnessConfig.Deny(match: "git commit*", mode: .advisory)
        #expect(verdict("git commit --no-verify", config(deny: [adv])).rule == .builtIn(.noVerify))
        #expect(verdict("git commit -m x", config(deny: [])) == .allow)
    }

    @Test func dynamicGitArgumentFailsClosed() {
        #expect(verdict("git commit \"$F\"", config(deny: [])).severity == 2)
        #expect(verdict("git commit -m \"$(cat msg)\"", config(deny: [])) == .allow)
    }
}

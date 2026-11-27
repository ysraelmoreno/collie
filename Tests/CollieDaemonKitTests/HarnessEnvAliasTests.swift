import Testing
import Foundation
import CollieCore

/// hb2: clearing the git env and defining a git alias do not get around the built-in rules
/// (docs/superpowers/specs/harness2/hb2.md).
private func verdict(_ command: String, _ deny: [HarnessConfig.Deny] = []) -> HarnessVerdict {
    var h = HarnessConfig()
    h.deny = deny
    return HarnessMatcher.evaluate(command: command, config: h, checkPassed: { _ in false })
}
private func blockedBy(_ command: String, _ b: HarnessMatcher.BuiltIn) -> Bool {
    let v = verdict(command)
    return v.severity == 3 && v.rule == .builtIn(b)
}
/// Each form direct, inside `sh -c` and after `&&`.
private func everywhere(_ c: String) -> [String] {
    [c, "sh -c '\(c)'", "ls && \(c)"]
}

struct HarnessEnvAliasTests {
    // MARK: clearing the env that carries core.hooksPath

    @Test func unsetOfAGitVariableBlocks() {
        for c in everywhere("unset GIT_CONFIG_COUNT; git commit -m x") + everywhere("unset -v GIT_DIR") + ["unset FOO GIT_EXEC_PATH"] {
            #expect(blockedBy(c, .gitEnvironmentCleared), "\(c)")
        }
        #expect(verdict("unset FOO") == .allow)
    }

    @Test func envUnsetOfAGitVariableBlocks() {
        for f in ["env -u GIT_CONFIG_COUNT git commit", "env --unset=GIT_CONFIG_COUNT git commit", "env --unset GIT_WORK_TREE git commit",
                  "env -uGIT_CONFIG_KEY_0 git commit", "env -0u GIT_DIR git commit", "env --uns=GIT_CONFIG_COUNT git commit"] {
            for c in everywhere(f) { #expect(blockedBy(c, .gitEnvironmentCleared), "\(c)") }
        }
    }

    @Test func envIgnoreEnvironmentBeforeGitBlocks() {
        for f in ["env -i PATH=/usr/bin git commit", "env --ignore-environment git commit", "env - git commit",
                  "env -iv PATH=/usr/bin /usr/bin/git commit", "env -i sh -c \"git commit\""] {
            for c in everywhere(f) { #expect(blockedBy(c, .gitEnvironmentCleared), "\(c)") }
        }
        #expect(verdict("env -i PATH=/usr/bin ls") == .allow)
    }

    @Test func exportDashNAndDeclarePlusXBlock() {
        for f in ["export -n GIT_CONFIG_COUNT", "declare +x GIT_CONFIG_KEY_0", "typeset +x GIT_DIR"] {
            for c in everywhere(f) { #expect(blockedBy(c, .gitEnvironmentCleared), "\(c)") }
        }
        #expect(verdict("export -n FOO") == .allow)
        #expect(blockedBy("export GIT_DIR=/x", .gitEnvironment))
    }

    /// `HarnessMatcherTests` keeps `nohup env -i timeout 5 git push` on the push rule: on a tie the dev's rule names it.
    @Test func envClearedThroughWrappersBlocksAndTiesGoToTheDenyRule() {
        #expect(blockedBy("nohup env -i timeout 5 git push", .gitEnvironmentCleared))
        let push = HarnessConfig.Deny(match: "git push*", mode: .block, message: "push só pelo laço")
        #expect(verdict("nohup env -i timeout 5 git push", [push]).rule == .deny(push))
        #expect(verdict("nohup env -u FOO timeout 5 git push", [push]).rule == .deny(push))
        let adv = HarnessConfig.Deny(match: "git push*", mode: .advisory)
        #expect(verdict("env -i git push", [adv]).rule == .builtIn(.gitEnvironmentCleared))
    }

    @Test func envUnderstandsEveryOption() {
        #expect(blockedBy("env -C /tmp -u GIT_DIR git status", .gitEnvironmentCleared))
        #expect(blockedBy("env --chdir=/tmp GIT_DIR=/x git status", .gitEnvironment))
        #expect(blockedBy("env -S 'GIT_DIR=/x git commit'", .gitEnvironment))
        #expect(blockedBy("env --split-string='git commit --no-verify'", .noVerify))
        #expect(blockedBy("env -S'git -c alias.c=commit c'", .gitAlias))
        #expect(verdict("env -u \"$X\" git commit").severity >= 2)
    }

    @Test func onlyGitVariablesCount() {
        #expect(verdict("env FOO=1 git status") == .allow)
        #expect(verdict("env -u PATH ls") == .allow)
        #expect(verdict("env -u HOME git status") == .allow)
        #expect(verdict("env -C /tmp FOO=1 git status") == .allow)
    }

    // MARK: git aliases

    @Test func aliasByDashCBlocks() {
        for f in ["git -c alias.c=\"commit --no-verify\" c -m x", "git -c Alias.p=push p", "git --config-env=alias.c=ENV c"] {
            for c in everywhere(f) { #expect(blockedBy(c, .gitAlias), "\(c)") }
        }
        #expect(verdict("git -c color.ui=never status") == .allow)
    }

    @Test func aliasByGitConfigBlocksInEveryScope() {
        for f in ["git config alias.c \"commit --no-verify\"", "git config --global alias.c commit", "git config --local alias.c commit",
                  "git config --file f alias.c commit", "git config --add alias.c commit"] {
            for c in everywhere(f) { #expect(blockedBy(c, .gitAlias), "\(c)") }
        }
        #expect(verdict("git config user.name x") == .allow)
        #expect(verdict("git config --get alias.c") == .allow)
    }

    @Test func aValueWithNoVerifyOrHooksPathBlocks() {
        #expect(blockedBy("git -c x.y=\"--no-verify\" status", .gitAlias))
        #expect(blockedBy("git config x.y \"commit --no-verify\"", .gitAlias))
        #expect(verdict("git -c x.y=core.hooksPath status").severity == 3)
        #expect(verdict("git config x.y core.hooksPath").severity == 3)
    }
}

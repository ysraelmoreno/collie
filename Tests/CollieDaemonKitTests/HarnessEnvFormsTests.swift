import Testing
import Foundation
import CollieCore

/// hc2: every way of writing a protected git variable is refused, not only assignment and `export`
/// (docs/superpowers/specs/harness3/hc2.md).
private func verdict(_ command: String) -> HarnessVerdict {
    HarnessMatcher.evaluate(command: command, config: HarnessConfig(), checkPassed: { _ in false })
}
private func blocksOnGitEnv(_ command: String) -> Bool {
    let v = verdict(command)
    return v.severity == 3 && (v.rule == .builtIn(.gitEnvironment) || v.rule == .builtIn(.gitEnvironmentCleared))
}
/// Each form direct, inside `sh -c` and after `&&`.
private func everywhere(_ c: String) -> [String] {
    [c, "sh -c '\(c)'", "ls && \(c)"]
}

struct HarnessEnvFormsTests {
    @Test func readIntoAGitVariableBlocks() {
        for f in ["read GIT_CONFIG_COUNT <<< 0; git commit -m x", "read -r GIT_CONFIG_COUNT <<< 0", "read GIT_CONFIG_VALUE_0 <<< /tmp/vazio"] {
            for c in everywhere(f) { #expect(blocksOnGitEnv(c), "\(c)") }
        }
    }

    @Test func printfDashVBlocks() {
        for f in ["printf -v GIT_CONFIG_COUNT 0; git commit -m x", "printf -vGIT_DIR /x"] {
            for c in everywhere(f) { #expect(blocksOnGitEnv(c), "\(c)") }
        }
    }

    @Test func letBlocks() {
        for c in everywhere("let GIT_CONFIG_COUNT=0") + everywhere("let \"GIT_CONFIG_COUNT = 0\"") { #expect(blocksOnGitEnv(c), "\(c)") }
    }

    @Test func forAndSelectBlock() {
        for f in ["for GIT_CONFIG_COUNT in 0; do git commit -m x; done", "select GIT_DIR in /x; do git commit; done"] {
            for c in everywhere(f) { #expect(blocksOnGitEnv(c), "\(c)") }
        }
    }

    @Test func execDashCBeforeGitBlocks() {
        for f in ["exec -c git commit -m x", "exec -cl git commit", "exec -c sh -c \"git commit\""] {
            for c in everywhere(f) { #expect(blocksOnGitEnv(c), "\(c)") }
        }
        #expect(verdict("exec -c ls") == .allow)
    }

    @Test func execDashAStillLooksAtTheCommand() {
        #expect(verdict("exec -a nome git commit --no-verify").rule == .builtIn(.noVerify))
        #expect(blocksOnGitEnv("exec -a c git -c x=1 --git-dir=/x status"))
        #expect(verdict("exec -a nome ls") == .allow)
    }

    @Test func mapfileGetoptsAndReadarrayBlock() {
        for f in ["mapfile -t GIT_CONFIG_KEY_0 < f", "readarray GIT_DIR < f", "getopts ab GIT_CONFIG_COUNT"] {
            for c in everywhere(f) { #expect(blocksOnGitEnv(c), "\(c)") }
        }
    }

    @Test func arithmeticBlocks() {
        for f in ["(( GIT_CONFIG_COUNT = 0 ))", "((GIT_CONFIG_COUNT=0))", "(( x = GIT_CONFIG_COUNT = 0 ))", "echo $((GIT_CONFIG_COUNT=0))",
                  "((GIT_CONFIG_COUNT--))"] {
            for c in everywhere(f) { #expect(blocksOnGitEnv(c), "\(c)") }
        }
    }

    @Test func namerefBlocks() {
        for f in ["declare -n r=GIT_CONFIG_COUNT; r=0", "typeset -n r=GIT_DIR", "local -n r=GIT_CONFIG_KEY_0", "nameref r=GIT_DIR"] {
            for c in everywhere(f) { #expect(blocksOnGitEnv(c), "\(c)") }
        }
    }

    @Test func exportDashNAndDeclarePlusXStillBlock() {
        for c in everywhere("export -n GIT_CONFIG_COUNT") + everywhere("declare +x GIT_DIR") { #expect(blocksOnGitEnv(c), "\(c)") }
    }

    @Test func theNewProtectedNamesCount() {
        #expect(blocksOnGitEnv("GIT_INDEX_FILE=/tmp/i git commit"))
        #expect(blocksOnGitEnv("read GIT_OBJECT_DIRECTORY <<< /tmp/o"))
    }

    @Test func theSameFormsOnAnOrdinaryVariableAllow() {
        for c in ["read LINE", "read -r LINE <<< x", "for f in *; do echo $f; done", "printf -v x 1", "let n=1", "(( n = n + 1 ))",
                  "echo $((n + 1))", "mapfile -t lines < f", "getopts ab opt", "select x in a b; do echo $x; done", "declare -n r=x",
                  "while read -r l; do echo $l; done < f", "env -S 'FOO=1 ls'"] {
            #expect(verdict(c) == .allow, "\(c)")
        }
    }

    @Test func envSplitStringIsEvaluated() {
        #expect(verdict("env -S 'GIT_CONFIG_COUNT=0 git commit'").severity == 3)
        #expect(verdict("env --split-string='git commit -n'").rule == .builtIn(.noVerify))
    }
}

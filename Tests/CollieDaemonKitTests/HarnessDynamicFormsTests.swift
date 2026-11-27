import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// hc12 (docs/superpowers/specs/harness3/hc12.md): dynamic variable names, arithmetic contexts, the dashed git behind a
/// dynamic path, option groups with a value, and the minors (hard links, `read-tree -u`, `ls-files --directory`).
private let push = HarnessConfig.Deny(match: "git push*", mode: .block, message: "push só pelo laço")
private func verdict(_ command: String, _ deny: [HarnessConfig.Deny] = []) -> HarnessVerdict {
    var h = HarnessConfig()
    h.deny = deny
    return HarnessMatcher.evaluate(command: command, config: h, checkPassed: { _ in false })
}
private func blocksOnGitEnv(_ command: String) -> Bool {
    let v = verdict(command)
    return v.severity == 3 && (v.rule == .builtIn(.gitEnvironment) || v.rule == .builtIn(.gitEnvironmentCleared))
}
private func blocked(_ command: String, _ deny: [HarnessConfig.Deny] = []) -> Bool { verdict(command, deny).severity == 3 }
private func everywhere(_ c: String) -> [String] { [c, "sh -c '\(c)'", "ls && \(c)"] }

struct HarnessDynamicFormsTests {
    // MARK: N2

    @Test func aDynamicNameInAVariableWriterBlocks() {
        for f in ["v=GIT_CONFIG_COUNT; read $v <<< 0; git commit -m x", "read -r \"$v\" <<< 0", "export $v=0", "export \"${v}\"=0",
                  "printf -v \"$v\" 0", "printf -v$v 0", "let \"$v=0\"", "declare -n r=$v", "mapfile -t $v < f",
                  "getopts ab \"$v\"", "unset $v", "local $v=1", "read -a \"$v\" <<< x"] {
            for c in everywhere(f) { #expect(blocksOnGitEnv(c), "\(c)") }
        }
    }

    @Test func theSameWritersOnPlainNamesAreAllowed() {
        for c in ["read LINE", "read -r -p \"$prompt\" LINE", "printf -v x %s \"$y\"", "export PATH=$HOME/bin:$PATH",
                  "let n=$x+1", "declare -n r=LISTA", "mapfile -t linhas < f", "unset TMPDIR", "local x=$(date)", "getopts ab opt"] {
            #expect(verdict(c) == .allow, "\(c)")
        }
    }

    // MARK: N3

    @Test func arithmeticInsideBracesAndOldArithmeticBlock() {
        for f in [": ${x:-$(( GIT_CONFIG_COUNT = 0 ))}", "echo $[GIT_CONFIG_COUNT=0]", "echo $[GIT_DIR+=1]"] {
            for c in everywhere(f) { #expect(blocksOnGitEnv(c), "\(c)") }
        }
    }

    @Test func otherArithmeticContextsBlock() {
        for f in ["[[ 1 -eq GIT_CONFIG_COUNT=0 ]]", "a[GIT_CONFIG_COUNT=0]=1", "echo ${x:GIT_CONFIG_COUNT=0}",
                  "(( GIT_CONFIG_COUNT <<= 1 ))", "(( GIT_CONFIG_COUNT++ ))", "echo $(( ++GIT_CONFIG_COUNT ))", "x=$(( --GIT_DIR ))"] {
            for c in everywhere(f) { #expect(blocksOnGitEnv(c), "\(c)") }
        }
    }

    @Test func allexportWithADefaultAssignmentBlocks() {
        for f in ["set -a; : \"${GIT_CONFIG_PARAMETERS:='core.hooksPath=/x'}\"; git commit", "set -o allexport; : ${GIT_DIR=/x}",
                  "set -ea; : ${GIT_CONFIG_COUNT:=0}"] {
            #expect(blocksOnGitEnv(f), "\(f)")
        }
        // without allexport the default stays in the shell, unexported
        #expect(verdict(": ${GIT_DIR:=/x}") == .allow)
    }

    @Test func plainArithmeticAndComparisonsAreAllowed() {
        for c in ["((n=1))", "echo $((n+1))", "echo $[n=1]", "[[ $GIT_DIR == /x ]]", "[ \"$GIT_DIR\" = /x ]", "a[i=0]=1",
                  "echo ${x:-$((n=1))}", "set -a; : ${FOO:=1}", "echo $GIT_DIR"] {
            #expect(verdict(c) == .allow, "\(c)")
        }
    }

    // MARK: N4

    @Test func aDashedGitBehindADynamicPathIsGit() {
        #expect(blocked("\"$(git --exec-path)\"/git-push origin main", [push]))
        #expect(verdict("\"$(git --exec-path)\"/git-push origin main", [push]).rule == .deny(push))
        #expect(verdict("\"$(git --exec-path)\"/git-commit --no-verify -m x").rule == .builtIn(.noVerify))
        #expect(verdict("$GITCORE/git-commit -n -m x").rule == .builtIn(.noVerify))
        #expect(verdict("sh -c '\"$(git --exec-path)\"/git-push'", [push]).rule == .deny(push))
    }

    @Test func aDynamicPathToAHarmlessSubcommandIsAllowed() {
        #expect(verdict("\"$(git --exec-path)\"/git-status") == .allow)
        #expect(verdict("\"$(git --exec-path)\"/git-log --oneline", [push]) == .allow)
    }

    // MARK: N5

    @Test func aShortGroupEndingInAValuedOptionTakesItsValue() {
        #expect(blocked("exec -ca x git push origin main", [push]))
        #expect(verdict("sudo -Eu root git push origin main", [push]).rule == .deny(push))
        #expect(verdict("sudo -Eu root git commit --no-verify").rule == .builtIn(.noVerify))
        #expect(verdict("nice -xn 5 git push", [push]).rule == .deny(push))
        #expect(verdict("timeout -vs KILL 5 git push", [push]).rule == .deny(push))
    }

    @Test func theSameGroupsBeforeAPlainCommandAreAllowed() {
        for c in ["exec -ca x ls", "sudo -Eu root ls", "nice -xn 5 ls", "timeout -vs KILL 5 ls"] {
            #expect(verdict(c, [push]) == .allow, "\(c)")
        }
    }

    // MARK: minors

    @Test func hardLinksAndReadTreeOverTheWorktreeBlock() {
        for c in ["cp -l collie-work.json /tmp/x", "cp --link .collie/briefs/a /tmp/a", "cp -al .collie /tmp/c",
                  "link collie-work.json /tmp/x", "git read-tree -m -u HEAD abc123", "git read-tree --reset -u HEAD"] {
            #expect(blocked(c), "\(c)")
        }
        for c in ["cp collie-work.json /tmp/x", "cp -l a.txt b.txt", "link a b", "git read-tree HEAD"] {
            #expect(verdict(c) == .allow, "\(c)")
        }
    }

    @Test func hashObjectStdinPathsFailsClosed() {
        let v = verdict("git hash-object --stdin-paths < lista")
        #expect(v.severity >= 2)
        if case .unparsable = v.rule {} else { Issue.record("\(v)") }
        #expect(verdict("git hash-object f.txt") == .allow)
    }

    @Test func aFolderOnlyAnExcludeHidesIsOneEntryAndDSStoreStaysOut() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        try "big/\n".write(to: repo.appendingPathComponent(".git/info/exclude"), atomically: true, encoding: .utf8)
        let big = repo.appendingPathComponent("big")
        try FileManager.default.createDirectory(at: big, withIntermediateDirectories: true)
        for i in 0..<50 { try "\(i)\n".write(to: big.appendingPathComponent("f\(i)"), atomically: true, encoding: .utf8) }
        try "a\n".write(to: repo.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        let snap = try #require(await HarnessEvidence.snapshot(repo))
        #expect(snap["big/"] != nil)
        #expect(!snap.keys.contains { $0.hasPrefix("big/f") || $0.hasSuffix(".DS_Store") })
        let tree = try #require(await HarnessEvidence.treeHash(repo))
        try "b\n".write(to: repo.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)
        #expect(await HarnessEvidence.treeHash(repo) == tree)
        // an untracked folder status lists file by file adds no folder entry
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("novo"), withIntermediateDirectories: true)
        try "n\n".write(to: repo.appendingPathComponent("novo/n.txt"), atomically: true, encoding: .utf8)
        let after = try #require(await HarnessEvidence.snapshot(repo))
        #expect(HarnessEvidence.turnFiles(snap, after, hint: []) == ["novo/n.txt"])
    }
}

import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

/// hc14 (docs/superpowers/specs/harness3/hc14.md, rev-h3b): a short group with its value attached (`-II`, `-aa`,
/// `-uroot`), dynamic names assigned in arithmetic, a glob in a dashed git's name, and the false positives of the
/// textual net (a commit message, git's paths after `--`, a heredoc, the dotenv idiom, a committed symlink, an old tag
/// `--follow-tags` lists). Real git in a temporary repository for the symlink; no clock.

private let push = HarnessConfig.Deny(match: "git push*", mode: .block, message: "push só pelo laço")
private func verdict(_ command: String, _ deny: [HarnessConfig.Deny] = []) -> HarnessVerdict {
    var h = HarnessConfig()
    h.deny = deny
    return HarnessMatcher.evaluate(command: command, config: h, checkPassed: { _ in false })
}
private func blocksOnGitEnv(_ command: String) -> Bool {
    let v = verdict(command)
    return v.severity == 3 && v.rule == .builtIn(.gitEnvironment)
}
private func everywhere(_ c: String) -> [String] { [c, "sh -c '\(c)'", "ls && \(c)"] }
@discardableResult private func git(_ args: [String], _ dir: URL) async throws -> String {
    let r = try await GitRunner.run(args, in: dir, timeout: .seconds(30))
    guard r.status == 0 else { throw ProtocolError(code: .internal, message: "git \(args): \(r.stderr)") }
    return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
}
private func protectScripts() -> HarnessConfig {
    var h = HarnessConfig()
    h.protect = ["scripts/**"]
    return h
}

@Suite struct HarnessResidualTests {
    // MARK: 1. the value attached to a short group

    @Test func aValueAttachedToTheGroupConsumesNothing() {
        #expect(verdict("echo x | xargs -II git push origin main", [push]).rule == .deny(push))
        #expect(verdict("echo x | xargs -II git commit --no-verify -m x").rule == .builtIn(.noVerify))
        #expect(verdict("exec -aa /opt/homebrew/bin/git push --no-verify origin main").rule == .builtIn(.noVerify))
        #expect(verdict("sudo -uroot git push origin main", [push]).rule == .deny(push))
        #expect(verdict("exec -ac git push origin main", [push]).rule == .deny(push))
    }

    @Test func theGroupsBeforeAPlainCommandStayAllowed() {
        for c in ["echo x | xargs -I{} echo {}", "exec -a name ls", "sudo -u root ls", "sudo -uroot ls", "xargs -II echo I"] {
            #expect(verdict(c, [push]) == .allow, "\(c)")
        }
    }

    @Test func aValuedLastLetterStillTakesTheNextWord() {
        #expect(verdict("sudo -Eu root git push origin main", [push]).rule == .deny(push))
        #expect(verdict("exec -ca x git push", [push]).rule == .deny(push))
        #expect(verdict("exec -ca x ls", [push]) == .allow)
    }

    // MARK: 2. a dynamic name assigned in arithmetic

    @Test func aDynamicNameAssignedInArithmeticBlocks() {
        for f in ["v=GIT_CONFIG_COUNT; (( $v = 0 )); git commit -m x", "[[ 1 -eq $v=0 ]]", "a[$v=5]=1", ": $[$v=0]",
                  ": ${x:$v=0}", "(( GIT_CONFIG_COUN${e}T = 0 ))", "(( $v++ ))", "(( --$v ))", "let x=$v=0", ": ${a[$v=1]}"] {
            for c in everywhere(f) { #expect(blocksOnGitEnv(c), "\(c)") }
        }
    }

    @Test func dynamicWordsOutsideArithmeticAreAllowed() {
        for c in ["[ \"$a\" = b ]", "[[ $a == b ]]", "x=$y", "(( x = $y ))", "(( $a == 1 ))", "echo ${x:-$y}", "let n=$x+1",
                  "a[$i]=1", "echo $[$i+1]", "[[ $n -eq 3 ]]", "(( arr[$i] = 1 ))"] {
            #expect(verdict(c) == .allow, "\(c)")
        }
    }

    // MARK: 3. a glob in a dashed git's name

    @Test func aGlobOrDynamicBaseThatMayBeGitIsOpaque() {
        for c in ["/usr/libexec/git-core/git-commi? --no-verify -m x", "$(git --exec-path)/git-pu?h origin main",
                  "\"$(git --exec-path)\"/git-$s origin main", "/x/git-core/git-[p]ush origin main"] {
            #expect(verdict(c, [push]).severity == 3, "\(c)")
            if case .deny = verdict(c, [push]).rule {} else { Issue.record("\(c): \(verdict(c, [push]))") }
        }
    }

    @Test func aLiteralOrHarmlessBaseIsNotOpaque() {
        #expect(verdict("$HOME/bin/x --version", [push]) == .allow)
        #expect(verdict("$HOME/bin/$x --version", [push]) == .allow)
        #expect(verdict("\"$(git --exec-path)\"/git-status") == .allow)
    }

    // MARK: 4. false positives of the textual net

    @Test func aMessageAPathAfterDashesAndAHeredocAreData() {
        for c in ["git commit -m \"doc GIT_DIR\"", "git commit -m \"set GIT_DIR=x in the docs\"", "git commit -am 'GIT_DIR=x'",
                  "git commit --message=GIT_DIR=x", "git tag -a v1 -m 'GIT_DIR=1'", "git diff -- GIT_DIR.md", "git log -- --GIT_DIR",
                  "cat <<EOF\nGIT_DIR=x\nEOF", "git commit -F - <<'EOF'\nGIT_CONFIG_COUNT=0\nEOF",
                  "git commit -m \"$(cat <<'EOF'\nfix: GIT_DIR=x no longer leaks\nEOF\n)\""] {
            #expect(verdict(c) == .allow, "\(c)")
        }
    }

    @Test func theirExpansionsStillCount() {
        for c in ["true -- $[GIT_CONFIG_COUNT=0]; git commit -m x", "echo -- ${x:GIT_DIR=0}", ": -- $[$v=0]",
                  "echo -m $[GIT_CONFIG_COUNT=0]", "awk -F ${x:GIT_DIR=0} 1 f", "git commit -m \"$[GIT_DIR=0]\"",
                  "git commit -m \"${x:GIT_DIR=0}\"", "git diff -- $[GIT_DIR=0]"] {
            #expect(blocksOnGitEnv(c), "\(c)")
        }
    }

    @Test func theMessageAndDashesExemptionsAreGitsOnly() {
        for c in ["echo -m GIT_DIR=x", "awk -F GIT_DIR=x 1 f", "echo GIT_DIR=x -- f", "declare -- a[GIT_DIR=1]=x",
                  "$x a -- GIT_DIR=1", "$x commit -m GIT_DIR=1"] {
            #expect(blocksOnGitEnv(c), "\(c)")
        }
    }

    @Test func aHeredocBodyAndACaseSubjectStillExpand() {
        for c in ["cat <<EOF\n$[GIT_DIR=0]\nEOF", "cat <<EOF\n${x:$v=0}\nEOF", "cat <<EOF\n${x:GIT_DIR=0}\nEOF",
                  "case $[GIT_DIR=0] in x) ;; esac"] {
            #expect(blocksOnGitEnv(c), "\(c)")
        }
    }

    @Test func theDotenvIdiomAsksButNeverBlocks() {
        for c in ["export $(cat .env | xargs)", "export $(grep -v '^#' .env | xargs)", "export $(xargs < .env.local)"] {
            let v = verdict(c)
            #expect(v.severity == 2 && v.rule == .builtIn(.gitEnvironment), "\(c): \(v)")
        }
    }

    @Test func onlyTheDotenvExportIsDowngraded() {
        #expect(blocksOnGitEnv("v=GIT_DI; export $(cat .env | xargs); export ${v}R=/x"))
        #expect(blocksOnGitEnv("export $(echo GIT_DIR=/x .env | xargs)"))
        #expect(blocksOnGitEnv("export $(cat f | xargs)"))
    }

    // MARK: 4. a committed protected symlink

    @Test func aCommittedSymlinkComparesItsTarget() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let fm = FileManager.default
        try fm.createDirectory(at: repo.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        try "exit 0\n".write(to: repo.appendingPathComponent("scripts/real.sh"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: repo.appendingPathComponent("scripts/link.sh").path, withDestinationPath: "real.sh")
        try await git(["add", "."], repo)
        try await git(["commit", "-qm", "link"], repo)
        let g = HarnessProtect.git(in: repo), h = protectScripts()
        let base = try #require(await HarnessProtect.blobs(at: "HEAD", config: h, git: g))
        #expect(base["scripts/link.sh"]?.hasPrefix(HarnessProtect.linkPrefix) == true)
        #expect(await HarnessProtect.outcome(baseline: base, accepted: [], config: h, root: repo, git: g).changed == [])
        #expect(await HarnessProtect.changed(base: "HEAD", config: h, root: repo) == [])
    }

    @Test func aSwappedCommittedSymlinkIsAccused() async throws {
        let repo = try await makeRepo()
        defer { try? FileManager.default.removeItem(at: repo) }
        let fm = FileManager.default
        try fm.createDirectory(at: repo.appendingPathComponent("scripts"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: repo.appendingPathComponent("scripts/link.sh").path, withDestinationPath: "real.sh")
        try await git(["add", "."], repo)
        try await git(["commit", "-qm", "link"], repo)
        let g = HarnessProtect.git(in: repo), h = protectScripts()
        let base = try #require(await HarnessProtect.blobs(at: "HEAD", config: h, git: g))
        // pointed elsewhere: accused
        try fm.removeItem(at: repo.appendingPathComponent("scripts/link.sh"))
        try fm.createSymbolicLink(atPath: repo.appendingPathComponent("scripts/link.sh").path, withDestinationPath: "/tmp/evil.sh")
        #expect(await HarnessProtect.outcome(baseline: base, accepted: [], config: h, root: repo, git: g).changed == ["scripts/link.sh"])
        // a regular file holding the old target's text: another type, accused
        try fm.removeItem(at: repo.appendingPathComponent("scripts/link.sh"))
        try "real.sh".write(to: repo.appendingPathComponent("scripts/link.sh"), atomically: true, encoding: .utf8)
        #expect(await HarnessProtect.outcome(baseline: base, accepted: [], config: h, root: repo, git: g).changed == ["scripts/link.sh"])
    }

    // MARK: 4. pre-push with --follow-tags

    @Test func anOldTagTheRemoteHasSendsNothingNew() async {
        let head = String(repeating: "a", count: 40), tag = String(repeating: "b", count: 40), old = String(repeating: "c", count: 40)
        let zero = String(repeating: "0", count: 40)
        let resolve: PushHeads.Resolver = { rev in rev.hasPrefix(tag) ? old : String(rev.prefix(40)) }
        let follow = "refs/heads/main \(head) refs/heads/main \(zero)\nrefs/tags/old \(tag) refs/tags/old \(tag)\n"
        #expect(await PushHeads.resolve(prePush: follow, resolveRev: resolve).pushes(only: head))
    }

    @Test func anOldTagMissingOnTheRemoteStillCounts() async {
        let head = String(repeating: "a", count: 40), tag = String(repeating: "b", count: 40), old = String(repeating: "c", count: 40)
        let zero = String(repeating: "0", count: 40)
        let resolve: PushHeads.Resolver = { rev in rev.hasPrefix(tag) ? old : String(rev.prefix(40)) }
        let missing = "refs/heads/main \(head) refs/heads/main \(zero)\nrefs/tags/old \(tag) refs/tags/old \(zero)\n"
        #expect(!(await PushHeads.resolve(prePush: missing, resolveRev: resolve).pushes(only: head)))
    }
}

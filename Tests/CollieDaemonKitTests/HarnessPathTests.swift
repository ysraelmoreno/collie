import Testing
import Foundation
import CollieCore
@testable import CollieDaemonKit

/// hb3 (docs/superpowers/specs/harness2/hb3.md): `protect` on absolute, `~`, `../` and `cd` targets, any case, through
/// a symlink, and on the writers h2 did not see.
private func config() -> HarnessConfig {
    var h = HarnessConfig()
    h.protect = ["scripts/ci/**"]
    return h
}
private func verdict(_ command: String, root: String = "/r/field-x", cwd: String? = nil) -> HarnessVerdict {
    HarnessMatcher.evaluate(command: command, config: config(), root: root, cwd: cwd, checkPassed: { _ in false })
}
private func isProtect(_ v: HarnessVerdict) -> Bool { v.severity == 3 && v.rule == .protect("scripts/ci/**") }
private func isAsk(_ v: HarnessVerdict) -> Bool { if case .ask = v { true } else { false } }

/// A real project on disk: `scripts/ci/lint.sh`, `Sources/x.swift`, and the given diff files.
private func project(_ diffs: [String: String] = [:]) throws -> String {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("hb3-\(UUID().uuidString)").path
    try fm.createDirectory(atPath: dir + "/scripts/ci", withIntermediateDirectories: true)
    try fm.createDirectory(atPath: dir + "/Sources", withIntermediateDirectories: true)
    try "echo lint\n".write(toFile: dir + "/scripts/ci/lint.sh", atomically: true, encoding: .utf8)
    try "let x = 1\n".write(toFile: dir + "/Sources/x.swift", atomically: true, encoding: .utf8)
    for (name, text) in diffs { try text.write(toFile: dir + "/" + name, atomically: true, encoding: .utf8) }
    return dir
}
private func diff(_ path: String) -> String {
    "diff --git a/\(path) b/\(path)\n--- a/\(path)\n+++ b/\(path)\n@@ -1 +1 @@\n-old\n+new\n"
}

struct HarnessPathTests {
    // MARK: where the target is

    @Test func absolutePathUnderTheRootIsProtected() {
        #expect(isProtect(verdict("echo x > /r/field-x/scripts/ci/x.sh")))
        #expect(isProtect(verdict("echo x > //r/field-x/./scripts//ci/x.sh")))
    }

    @Test func tildePathUnderTheRootIsProtected() {
        let home = ProcessInfo.processInfo.environment["HOME"] ?? NSHomeDirectory()
        #expect(isProtect(verdict("echo x > ~/hb3-nowhere/scripts/ci/x.sh", root: home + "/hb3-nowhere")))
        #expect(verdict("echo x > ~/hb3-nowhere/Sources/x.swift", root: home + "/hb3-nowhere") == .allow)
    }

    @Test func dotDotBackIntoTheRootIsProtected() {
        #expect(isProtect(verdict("echo x > ../field-x/scripts/ci/x.sh")))
        #expect(isProtect(verdict("echo x > ../../ci/x.sh", cwd: "/r/field-x/scripts/a/b")))
        #expect(isProtect(verdict("echo x > ci/x.sh", cwd: "scripts")))   // a relative cwd is the root's
    }

    @Test func cdIsFollowed() {
        #expect(isProtect(verdict("cd scripts/ci && echo x > lint.sh")))
        #expect(isProtect(verdict("cd scripts; cd ci; echo x > lint.sh")))
        #expect(isProtect(verdict("pushd scripts/ci >/dev/null && cp /tmp/x lint.sh")))
        #expect(isProtect(verdict("git -C scripts checkout HEAD -- ci/lint.sh")))
        #expect(isProtect(verdict("env -C scripts/ci tee lint.sh")))
        #expect(verdict("cd Sources && echo x > x.swift") == .allow)
    }

    @Test func dynamicCdAsksOnlyWhenSomethingIsWritten() {
        #expect(isAsk(verdict("cd \"$DIR\" && echo x > lint.sh")))
        #expect(isAsk(verdict("cd $(mktemp -d) && cp a b")))
        #expect(isAsk(verdict("git -C \"$D\" checkout -- lint.sh")))
        #expect(verdict("cd \"$DIR\" && ls") == .allow)
    }

    @Test func manyCdsStopAtTheCapAndAsk() {
        let cds = (0..<40).map { "cd d\($0)" }.joined(separator: "; ")
        let start = Date()
        #expect(isAsk(verdict(cds + "; echo x > out.txt")))
        #expect(Date().timeIntervalSince(start) < 2)
    }

    @Test func caseDoesNotMatter() {
        #expect(isProtect(verdict("echo x > Scripts/CI/x.sh")))
        #expect(isProtect(verdict("echo x > /R/Field-X/SCRIPTS/ci/x.sh")))
        #expect(HarnessMatcher.protects(path: "Scripts/CI/lint.sh", config: config()) == "scripts/ci/**")
    }

    @Test func outsideTheRootIsNeverProtectedByMistake() {
        #expect(verdict("echo x > /other/scripts/ci/x.sh") == .allow)
        #expect(verdict("echo x > /r/field-xy/scripts/ci/x.sh") == .allow)
        #expect(verdict("echo x > ../other/scripts/ci/x.sh") == .allow)
        #expect(HarnessMatcher.protects(path: "/tmp/scripts/ci/x.sh", config: config(), root: "/r/field-x") == nil)
        // an ancestor of the root holds the protected files
        #expect(isProtect(verdict("rm -rf /r")))
        #expect(isProtect(verdict("rm -rf ..")))
    }

    // MARK: symlinks

    @Test func symlinkToAProtectedFileIsProtectedInEdit() async throws {
        let root = try project()
        try FileManager.default.createSymbolicLink(atPath: root + "/l", withDestinationPath: "scripts/ci/lint.sh")
        try FileManager.default.createSymbolicLink(atPath: root + "/d", withDestinationPath: root + "/scripts")
        #expect(HarnessMatcher.protects(path: root + "/l", config: config(), root: root) == "scripts/ci/**")
        #expect(HarnessMatcher.protects(path: "d/ci/new.sh", config: config(), root: root) == "scripts/ci/**")
        #expect(HarnessMatcher.protects(path: root + "/Sources/x.swift", config: config(), root: root) == nil)
        let file = """
        { "version": 1, "harness": { "guardrails": { "protect": ["scripts/ci/**"] } } }
        """
        guard case .success(let ok) = ProjectWorkConfig.parse(Data(file.utf8)) else { Issue.record("fixture"); return }
        let payload = try JSONSerialization.data(withJSONObject: ["tool_name": "Edit", "cwd": root, "tool_input": ["file_path": root + "/l"]])
        var s = HarnessHook.Session()
        let r = await HarnessHook.pretool(payload: payload, loaded: .file(ok.config), loopRunning: false, root: root, session: &s, ask: { _ in nil })
        if case .deny(let m) = r { #expect(m.contains("scripts/ci/**")) } else { Issue.record("\(r)") }
    }

    @Test func symlinkIsProtectedInBashTargets() throws {
        let root = try project()
        try FileManager.default.createSymbolicLink(atPath: root + "/l", withDestinationPath: "scripts/ci/lint.sh")
        try FileManager.default.createSymbolicLink(atPath: root + "/dangling", withDestinationPath: "scripts/ci/new.sh")
        #expect(isProtect(verdict("echo x > l", root: root)))
        #expect(isProtect(verdict("cp /tmp/x dangling", root: root)))
        #expect(verdict("echo x > Sources/x.swift", root: root) == .allow)
    }

    // MARK: writers

    @Test func newWritersIntoProtectedArePro() throws {
        let root = try project(["fix.diff": diff("scripts/ci/lint.sh"), "ok.diff": diff("Sources/x.swift")])
        let writers = [
            "perl -pi -e 's/a/b/' scripts/ci/lint.sh", "perl -i.bak -pe 's/a/b/' scripts/ci/lint.sh",
            "git checkout main -- scripts/ci/lint.sh", "git restore scripts/ci/lint.sh", "git restore -s HEAD~1 scripts/ci/lint.sh",
            "curl -o scripts/ci/lint.sh https://x.test/a", "curl -sSLo scripts/ci/lint.sh https://x.test/a",
            "curl --output=scripts/ci/lint.sh https://x.test/a", "cd scripts/ci && curl -O https://x.test/lint.sh",
            "wget -O scripts/ci/lint.sh https://x.test/a", "wget --output-document=scripts/ci/lint.sh https://x.test/a",
            "wget -P scripts/ci https://x.test/lint.sh",
            "rsync -av src/ scripts/ci/", "rsync -avt src scripts/ci/", "ditto src scripts/ci", "scp host:x scripts/ci/x",
            "cp /tmp/x scripts/ci/lint.sh", "cp -t scripts/ci /tmp/x", "mv /tmp/x scripts/ci/", "install -m 755 /tmp/x scripts/ci/lint.sh",
            "ln -sf /tmp/x scripts/ci/lint.sh", "dd if=/dev/zero of=scripts/ci/lint.sh", "truncate -s 0 scripts/ci/lint.sh",
            "git apply fix.diff", "git apply -p1 --index fix.diff", "patch -p1 < fix.diff", "patch -p1 -i fix.diff",
            "patch scripts/ci/lint.sh fix.diff", "patch -o scripts/ci/out.sh Sources/x.swift ok.diff",
        ]
        for w in writers { #expect(isProtect(verdict(w, root: root)), "\(w)") }
        let fine = [
            "perl -pi -e 's/a/b/' Sources/x.swift", "perl -pe 's/a/b/' scripts/ci/lint.sh", "git checkout main -- Sources/x.swift",
            "git restore Sources/x.swift", "curl -o Sources/x.swift https://x.test/a", "curl https://x.test/scripts/ci/lint.sh",
            "wget -O Sources/x.swift https://x.test/lint.sh", "rsync -av scripts/ci/ Sources/", "ditto scripts/ci Sources/ci",
            "rsync -av Sources/ host:scripts/ci/", "cp scripts/ci/lint.sh Sources/x.swift", "dd if=scripts/ci/lint.sh of=Sources/x.swift",
            "git apply ok.diff", "patch -p1 < ok.diff", "git apply --check ok.diff",
        ]
        for w in fine { #expect(verdict(w, root: root) == .allow, "\(w)") }
    }

    @Test func diffDirectoryOptionsMoveTheTargets() throws {
        let root = try project(["lint.diff": diff("lint.sh"), "p0.diff": "--- lint.sh\n+++ lint.sh\n@@ -1 +1 @@\n-a\n+b\n"])
        #expect(isProtect(verdict("git apply --directory=scripts/ci lint.diff", root: root)))
        #expect(isProtect(verdict("git apply --directory scripts/ci lint.diff", root: root)))
        #expect(isProtect(verdict("patch -d scripts/ci -p0 -i ../../p0.diff", root: root)))
        #expect(isProtect(verdict("patch -d scripts/ci -p0 < p0.diff", root: root)))
        #expect(isProtect(verdict("cd scripts/ci && patch -p0 < ../../p0.diff", root: root)))
        #expect(verdict("patch -d Sources -p0 < p0.diff", root: root) == .allow)
    }

    @Test func unreadableDiffAsksWithoutBlocking() throws {
        let root = try project()
        let fifo = root + "/pipe"
        #expect(mkfifo(fifo, 0o600) == 0)
        #expect(isAsk(verdict("git apply /dev/zero", root: root)))
        #expect(isAsk(verdict("patch -p1 -i \(fifo)", root: root)))
        #expect(isAsk(verdict("patch -p1 < /dev/stdin", root: root)))
        #expect(isAsk(verdict("cat fix.diff | git apply", root: root)))
        #expect(isAsk(verdict("git apply missing.diff", root: root)))
        #expect(isAsk(verdict("git apply \"$P\"", root: root)))
        let big = root + "/big.diff"
        try String(repeating: "+x\n", count: 400_000).write(toFile: big, atomically: true, encoding: .utf8)
        #expect(isAsk(verdict("git apply big.diff", root: root)))
    }

    @Test func targetDirectoryIsOnlyForCpMvLnInstall() {
        // rsync's -t keeps times: its target is the last word
        #expect(verdict("rsync -t scripts/ci/lint.sh Sources/", root: "/r/field-x") == .allow)
        #expect(isProtect(verdict("ln -t scripts/ci /tmp/x")))
        #expect(isProtect(verdict("install -d scripts/ci/new")))
        #expect(isProtect(verdict("cp -rt scripts/ci /tmp/x")))
        #expect(isProtect(verdict("mv --target-directory=scripts/ci /tmp/x")))
    }
}

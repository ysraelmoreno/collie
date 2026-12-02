import Testing
import Foundation
import CollieCore
import CollieProtocol
import CollieTerminal
@testable import CollieDaemonKit

/// rv-1 (docs/superpowers/specs/review-submit/rv-1.md): a loop reviewer's prompt must not stay typed without its Enter.
/// The Enter waits for the paste's echo, is sent again up to 3 times, a Claude with no SessionStart is not taken for
/// submitted, a "did not submit" carries a clean diagnosis, and the reviewer it hit is summoned again once.
/// Every wait here ends on an event (the ask's own end, a write the fake PTY sees), never on a sleep or a poll; the
/// limits are injected short (`AskLimits`), the PTYs are `/bin/sh` scripts as in `AskSubmitRetryTests`.
@Suite struct ReviewSubmitHardeningTests {
    private final class Log: @unchecked Sendable {
        struct Write { var at: ContinuousClock.Instant; var data: Data; var screen: String }
        private let lock = NSLock(); private var all: [Write] = []
        func add(_ w: Write) { lock.withLock { all.append(w) } }
        var items: [Write] { lock.withLock { all } }
    }
    private final class Counter: @unchecked Sendable {
        private let lock = NSLock(); private var n = 0
        func next() -> Int { lock.withLock { n += 1; return n } }
        var value: Int { lock.withLock { n } }
    }

    private static let enter = Data("\r".utf8)
    /// A Claude TUI with bracketed paste on that echoes nothing and never submits by itself.
    private static let mute = "printf '\\033[?2004h'; stty -echo; exec cat >/dev/null"

    private static func limits(submitConfirm: Duration = .milliseconds(200), echoMax: Duration = .milliseconds(300),
                               readyMax: Duration = .seconds(10)) -> AskLimits {
        var l = AskLimits.production
        l.idleQuiet = .seconds(1); l.submitConfirm = submitConfirm; l.echoMax = echoMax; l.readyMax = readyMax
        return l
    }

    /// A coordinator with one target running `script`: every write to it (with the screen at that moment) and the ask
    /// events. `onEnter(n)`: called at the n-th Enter written (the fake's "takes the n-th").
    private func start(_ limits: AskLimits, preset: Preset = .claude, script: String = mute, hooked: Bool = true,
                       onEnter: (@Sendable (AskCoordinator, UUID, Int) -> Void)? = nil)
        async throws -> (asks: AskCoordinator, id: UUID, writes: Log, events: Counter) {
        let asks = AskCoordinator(limits: limits)
        let retried = Counter()
        asks.askEvents.set { if $0.type == .submitRetried { _ = retried.next() } }
        let rec = TerminalRecord(id: UUID(), name: "w", preset: preset, command: nil, cwd: "/tmp", isShepherd: false, paddockId: nil, projectRoot: nil)
        let sb = ScrollbackBuffer(spillURL: nil)
        let p = try PTYProcess(spec: LaunchSpec(executable: "/bin/sh", arguments: ["-c", script], environment: [:], cwd: "/tmp"), scrollback: sb)
        await asks.attach(rec, process: p, scrollback: sb)
        let writes = Log(), enters = Counter(), prev = p.onWrite, id = rec.id
        p.onWrite = { o, d in
            writes.add(.init(at: .now, data: d, screen: sb.text(since: 0).text))
            if d == Self.enter, let onEnter { onEnter(asks, id, enters.next()) }
            prev?(o, d)
        }
        if hooked { await asks.sessionHooked(rec.id) }
        return (asks, rec.id, writes, retried)
    }

    private func enters(_ w: Log) -> [Log.Write] { w.items.filter { $0.data == Self.enter } }
    private func retries(_ e: Counter) -> Int { e.value }

    // MARK: - echo before the Enter

    @Test func echoIsThePasteOrClaudesMarker() {
        #expect(PromptInjector.echoed("hello there, reviewer", in: "> hello there, revi"))
        #expect(PromptInjector.echoed("a long prompt\nline two", in: "> [Pasted text #1 +40 lines]"))
        #expect(PromptInjector.echoed("\n  \n", in: ""))   // nothing to wait for
        #expect(!PromptInjector.echoed("hello there", in: "Welcome to Claude Code"))
    }

    /// A terminal that shows the paste only some time after it came: the Enter goes after the echo, not before.
    @Test func enterWaitsForADelayedEcho() async throws {
        let script = "stty raw -echo; printf '\\033[?2004h'; dd bs=1 count=1 >/dev/null 2>&1; sleep 0.4; printf 'hello-there'; exec cat >/dev/null"
        let (asks, id, w, _) = try await start(Self.limits(echoMax: .seconds(3)), preset: .shell, script: script)
        try await asks.inject(to: id, prompt: "hello-there")
        let e = try #require(enters(w).first)
        #expect(e.screen.contains("hello-there"), "Enter before the echo: \(e.screen)")
    }

    /// A terminal that never echoes: the Enter still goes, at the echo limit, and the inject ends.
    @Test func enterGoesAtTheLimitWhenNothingEchoes() async throws {
        let (asks, id, w, _) = try await start(Self.limits(echoMax: .milliseconds(500)), preset: .shell,
                                               script: "stty raw -echo; printf ready; exec cat >/dev/null")
        try await asks.inject(to: id, prompt: "hi")
        let paste = try #require(w.items.first), e = try #require(enters(w).first)
        #expect(e.at - paste.at >= .milliseconds(450), "\(e.at - paste.at)")
        #expect(e.at - paste.at < .seconds(5))
        #expect(enters(w).count == 1)
    }

    @Test func productionEchoLimitIsThreeSeconds() {
        #expect(AskLimits.production.echoMax == .seconds(3))
        #expect(PromptInjector.submitDelay == 0.2)
    }

    // MARK: - more Enters, spaced

    /// The fake ignores the 1st and 2nd Enter and takes the 3rd (its UserPromptSubmit comes): the ask is delivered.
    @Test func theThirdEnterTakenDelivers() async throws {
        let (asks, id, w, ev) = try await start(Self.limits()) { asks, id, n in
            if n == 3 { Task { await asks.promptSubmitted(id) } }
        }
        try await asks.inject(to: id, prompt: "hi")
        #expect(enters(w).count == 3 && retries(ev) == 2)
        #expect(await asks.isBusy(id))
        #expect(await asks.submitRetried(id))
    }

    /// The fake ignores every Enter: "did not submit" after 3 retries, inside the ask's timeout, and the failure says
    /// why, cleanly: load, the terminal's age, its SessionStart, each Enter's offset, the last lines on screen (no ESC,
    /// no bidi, 200 characters a line), never the whole prompt.
    @Test func ignoredEntersFailAfterThreeRetriesWithTheDiagnosis() async throws {
        let script = "printf '\\033[?2004h\\033[31mred\\033[0m \\342\\200\\256bidi\\n'; printf '%0500d\\n' 0; " + Self.mute
        let (asks, id, w, ev) = try await start(Self.limits(), script: script)
        let prompt = "review this " + String(repeating: "p", count: 300) + " TAILMARK"
        let t0 = ContinuousClock.now
        do { _ = try await asks.ask(from: UUID(), to: id, prompt: prompt, raw: false, timeout: .seconds(30)); Issue.record("delivered") }
        catch {
            #expect(error.code == .unavailable && error.message.contains(ErrorTag.didNotSubmit), "\(error)")
            #expect(AskCoordinator.promptNotDelivered(error))
            let m = error.message
            #expect(m.contains("diagnosis: load ") && m.contains("s old;") && m.contains("sessionHooked true") && m.contains("4 Enter at "), "\(m)")
            #expect(m.contains("red") && m.contains("bidi") && !m.contains("\u{1B}") && !m.contains("\u{202E}"), "\(m)")
            #expect(m.contains(String(repeating: "0", count: 200)) && !m.contains(String(repeating: "0", count: 201)))
            #expect(!m.contains("TAILMARK") && !m.contains(prompt))
        }
        #expect(ContinuousClock.now - t0 < .seconds(30))
        #expect(enters(w).count == 4 && retries(ev) == 3)
        #expect(!(await asks.isBusy(id)))
    }

    @Test func screenLineIsCleanAndCut() {
        let line = AskCoordinator.screenLine("\u{1B}[1mbold\u{1B}[0m \u{202E}evil\u{200F} TOKEN=abc " + String(repeating: "x", count: 500))
        #expect(!line.contains("\u{1B}") && !line.contains("\u{202E}") && !line.contains("\u{200F}") && !line.contains("abc"), "\(line)")
        #expect(line.hasPrefix("bold") && line.count == 200)
    }

    /// An approval shown after the prompt was written never gets an Enter: delivered as written, one Enter only.
    @Test func pendingDialogNeverGetsAnEnter() async throws {
        let (asks, id, w, ev) = try await start(Self.limits(), script: "printf '\\033[?2004h'; exec cat") { asks, id, n in
            if n == 1 { Task { await asks.hookPermission(id, message: "Claude needs your permission to use Bash") } }
        }
        try await asks.inject(to: id, prompt: "hi")
        #expect(await asks.hasPendingApproval(id))
        #expect(enters(w).count == 1 && retries(ev) == 0)
    }

    // MARK: - no SessionStart is no proof

    /// No SessionStart past `readyMax`: the prompt is not taken for submitted; it waits `readyMax` more, then decides
    /// as for any quiet Claude (retries, then "did not submit").
    @Test func unhookedPastReadyMaxIsNotTakenForSent() async throws {
        let (asks, id, w, ev) = try await start(Self.limits(readyMax: .milliseconds(600)), hooked: false)
        let t0 = ContinuousClock.now
        do { try await asks.inject(to: id, prompt: "hi"); Issue.record("taken for submitted") }
        catch {
            #expect(error.message.contains(ErrorTag.didNotSubmit) && error.message.contains("sessionHooked false"), "\(error)")
        }
        #expect(ContinuousClock.now - t0 >= .milliseconds(800))   // submitConfirm, then readyMax more
        #expect(enters(w).count == 4 && retries(ev) == 3)
    }

    // MARK: - rv-2: a herd's Claude

    /// The herd tests' fake `claude` (`FakeAgents`, the fake agent behind it) as a Claude TUI target, with its hooks off:
    /// nothing it does reaches the coordinator but its output.
    private func herdClaude(_ fx: FakeAgents) -> String { "PATH=/usr/bin:/bin; export PATH; exec '\(fx.claude.path)'" }

    /// rv-1 still holds for a herd's terminal: a Claude that never sends SessionStart nor UserPromptSubmit does not get
    /// its role taken for delivered, though it reads and answers it; "papel não entregue" comes, after the retries.
    @Test func herdClaudeWithoutHooksStillDoesNotGetItsRole() async throws {
        let fx = try FakeAgents(hooks: false); defer { fx.cleanup() }
        let (asks, id, w, ev) = try await start(Self.limits(readyMax: .milliseconds(600)), script: herdClaude(fx), hooked: false)
        do { try await asks.inject(to: id, prompt: "role"); Issue.record("taken for submitted") }
        catch {
            #expect(error.message.contains(ErrorTag.didNotSubmit) && error.message.contains("sessionHooked false"), "\(error)")
        }
        #expect(enters(w).count == 4 && retries(ev) == 3)
    }

    /// The same herd Claude, once the coordinator has its proof of submit (SessionStart before, UserPromptSubmit at the
    /// first Enter, given here by the test): the role is delivered at that Enter, with no retry, and the fake answers it.
    /// It proves the coordinator's side only; the fake's own hooks (`COLLIE_FAKE_CLAUDE_HOOKS`) run in the herd suites.
    @Test func herdClaudeWithSubmitProofGetsItsRoleAtTheFirstEnter() async throws {
        let fx = try FakeAgents(hooks: false); defer { fx.cleanup() }
        let (asks, id, w, ev) = try await start(Self.limits(readyMax: .milliseconds(600)), script: herdClaude(fx)) { asks, id, n in
            if n == 1 { Task { await asks.promptSubmitted(id) } }
        }
        try await asks.inject(to: id, prompt: "role")
        #expect(enters(w).count == 1 && retries(ev) == 0)
        #expect(!(await asks.submitRetried(id)))
    }

    // MARK: - the reviewer the prompt never reached is redone, once, alone

    private static let undelivered = ProtocolError(code: .unavailable, message:
        "'w-task-a-t1-testes-rev' \(ErrorTag.didNotSubmit); it may still be in its input. Check it with `collie check`. "
        + "diagnosis: load 9.99; terminal 3.0 s old; sessionHooked true; 4 Enter at 0.2, 8.3 s after the paste; screen: > hi")
    private static let reject = ReviewPrompt.endMarker("<NONCE>") + "\n"
        + #"{"persona":"testes","nonce":"<NONCE>","verdict":"reject","findings":[{"severity":"blocker","file":"Tests/a1.swift","line":1,"claim":"falta o caso vazio","fix":"cobrir"}]}"#

    /// WorkLoopReviewTests' rig: personas `correcao` (always) and `testes` (`Tests/**`), the spec, `--review` on.
    private static func rig(tries: Int = 1) async throws -> LoopRig {
        let r = try await LoopRig([WorkTask(id: "a", title: "Task a", check: "true")], tries: tries)
        let p = r.repo.appendingPathComponent(CommandRouter.personasDir)
        try FileManager.default.createDirectory(at: p, withIntermediateDirectories: true)
        for (n, m, paths) in [("correcao", "sonnet", #"["**"]"#), ("testes", "haiku", #"["Tests/**"]"#)] {
            try "---\nname: \(n)\nmodel: \(m)\npaths: \(paths)\n---\nCorpo \(n)\n".write(to: p.appendingPathComponent("\(n).md"), atomically: true, encoding: .utf8)
        }
        try await commit("spec.md", "SPEC\n", in: r.repo)
        let spec = r.repo.appendingPathComponent("spec.md").path
        try await r.store.update(r.work) { $0.tasks[0].spec = spec; $0.loop?.review = true }
        for n in 1...tries {
            await r.host.set("w-task-a-t\(n)", LoopScript(act: { d in
                try FileManager.default.createDirectory(at: d.appendingPathComponent("Tests"), withIntermediateDirectories: true)
                try await commit("Tests/a\(n).swift", "let a = \(n)\n", in: d)
            }))
        }
        return r
    }
    private static func journal(_ w: Work, _ kind: LoopEvent.Kind) -> [String] { (w.loop?.events ?? []).filter { $0.kind == kind }.map { $0.detail ?? "" } }

    /// Undelivered on the first ask only: `testes` is dismissed and summoned again (same name, same folder kind), its
    /// answer counts; `correcao` is not redone; one `reviewRetried` names the persona; no reviewer is left alive.
    @Test func undeliveredReviewerIsRedoneOnceAlone() async throws {
        let r = try await Self.rig(); defer { r.cleanup() }
        let h = r.host, asked = Counter()
        await h.setReviewError("testes", Self.undelivered)
        await h.setReviewerAct("testes") { _ in if asked.next() == 2 { await h.dropReviewError("testes") } }
        #expect(await r.run() == .finished)
        let w = try await r.get()
        let name = "w-task-a-t1-testes-rev"
        let reviewers = await h.reviewers
        #expect(reviewers.filter { $0 == name }.count == 2, "\(reviewers)")
        #expect(await h.reviewers.filter { $0.contains("correcao") }.count == 1)
        #expect(await h.dismissed.filter { $0 == name }.count == 2)   // the discarded one, then the redo at the round's end
        #expect(await h.liveReviewers.isEmpty)
        #expect(await h.reviewerCwds[name] != nil)   // the redo got a reviewer folder too
        let redo = Self.journal(w, .reviewRetried)
        #expect(redo.count == 1 && redo[0].contains("persona testes"), "\(redo)")
        #expect(Self.journal(w, .reviewerMute).isEmpty, "\(w.loop?.events ?? [])")
        #expect(w.tasks[0].state == .done)
    }

    /// The redo fails the same way: the persona stays mute ("prompt não entregue", with the diagnosis), never an
    /// approval by omission; no third reviewer.
    @Test func redoneReviewerThatFailsAgainStaysMute() async throws {
        let r = try await Self.rig(); defer { r.cleanup() }
        await r.host.setReviewError("testes", Self.undelivered)
        #expect(await r.run() == .finished)
        let w = try await r.get()
        #expect(await r.host.reviewers.filter { $0.contains("testes") }.count == 2)
        let mute = Self.journal(w, .reviewerMute)
        #expect(mute.count == 1 && mute[0].contains("prompt não entregue") && mute[0].contains("diagnosis: load"), "\(mute)")
        #expect(Self.journal(w, .reviewRetried).count == 1)
        let note = w.notes.first { $0.text.hasPrefix("[loop] parecer de") }?.text ?? ""
        #expect(note.contains("testes") && note.contains(ReviewVerdict.reviewAdvisoryNone), "\(note)")
        #expect(await r.host.liveReviewers.isEmpty)
    }

    /// The redo's veto is a veto as any other: the attempt fails and the next one runs (aggregation unchanged).
    @Test func redoneReviewersVetoCounts() async throws {
        let r = try await Self.rig(tries: 2); defer { r.cleanup() }
        let h = r.host, asked = Counter()
        await h.setReviewError("w-task-a-t1-testes-rev", Self.undelivered)
        await h.setReviewAnswer("w-task-a-t1-testes-rev", Self.reject)
        await h.setReviewerAct("w-task-a-t1-testes-rev") { _ in if asked.next() == 2 { await h.dropReviewError("w-task-a-t1-testes-rev") } }
        #expect(await r.run() == .finished)
        let w = try await r.get()
        #expect(w.tasks[0].tries == 2, "\(w.notes.map(\.text))")
        let first = w.notes.first { $0.text.hasPrefix("[loop] parecer de \"Task a\", tentativa 1") }?.text ?? ""
        #expect(first.contains("parecer: veto"), "\(first)")
    }
}

extension LoopFakeHost {
    func dropReviewError(_ who: String) { reviewErrors[who] = nil }
}

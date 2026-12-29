import Testing
import Foundation
import CollieCore
import CollieProtocol
import CollieScreen
import CollieTerminal
@testable import CollieDaemonKit

/// A Cursor agent that writes `collie reply "…"` as text (instead of running it) still answers its asker: the idle
/// close takes the quoted text as the reply, not the screen with its tool output.
@Suite struct CursorUnexecutedReplyTests {
    @Test func theQuotedTextOfAWrittenReplyIsTheReply() {
        let a = "Contando linhas.\n\n$ wc -l d1/f*.txt | tail -1 1.9s\n  Σ 4500\n\ncollie reply \"Total: 4500 linhas (30 x 150).\"\n"
        #expect(CursorScreen.unexecutedReply(in: a) == "Total: 4500 linhas (30 x 150).")
    }

    @Test func aReplyTheTerminalWrappedIsJoined() {
        let a = "collie reply \"4500 linhas no total (30 arquivos x 150\nlinhas cada), somente leitura.\"\ncollie report d1-line-count"
        #expect(CursorScreen.unexecutedReply(in: a) == "4500 linhas no total (30 arquivos x 150 linhas cada), somente leitura.")
    }

    @Test func aCommandThatRanIsNotAWrittenReply() {
        #expect(CursorScreen.unexecutedReply(in: "$ collie reply \"done\" 0.3s\nok") == nil)
    }

    @Test func noQuoteClosedOrAnEmptyReplyIsNothing() {
        #expect(CursorScreen.unexecutedReply(in: "collie reply \"never closes") == nil)
        #expect(CursorScreen.unexecutedReply(in: "collie reply \"  \"") == nil)
        #expect(CursorScreen.unexecutedReply(in: "no reply here") == nil)
    }

    @Test func theLastWrittenReplyWinsAndEscapedQuotesStay() {
        let a = "collie reply \"first\"\nmore text\ncollie reply \"say \\\"hi\\\" now\""
        #expect(CursorScreen.unexecutedReply(in: a) == "say \"hi\" now")
    }

    /// Prints its answer with the reply written as text, repaints with the working footer, then idles: the ask closes by
    /// idleness and carries the quoted reply only.
    private static let script = """
    printf "Plan, search, build anything\\n> "; read x
    frame() { printf '\\033[H\\033[J'; printf '   \\n  go\\n   \\n\\n  $ wc -l d1/f1.txt 1.2s\\n  Σ 4500\\n\\n  collie reply "4500 linhas no total"\\n  collie report d1-line-count\\n'; printf '\\n\\n\\n  → Add a follow-up\\n\\n  Composer 2.5\\n  /tmp%s' "$1"; }
    i=0; while [ $i -lt 20 ]; do frame ' ctrl+c to stop'; i=$((i+1)); done
    frame ''
    exec sleep 999
    """

    @Test func anIdleCloseAnswersWithTheWrittenReply() async throws {
        let asks = AskCoordinator(idleQuietSeconds: 1, submitConfirmSeconds: 0.2, screenRenderer: ScreenRenderer.render)
        let rec = TerminalRecord(id: UUID(), name: "c", preset: .cursor, command: nil, cwd: "/tmp", isShepherd: false, paddockId: nil, projectRoot: nil)
        let sb = ScrollbackBuffer(spillURL: nil)
        let p = try PTYProcess(spec: LaunchSpec(executable: "/bin/sh", arguments: ["-c", Self.script], environment: [:], cwd: "/tmp"), scrollback: sb)
        await asks.attach(rec, process: p, scrollback: sb)
        let r = try await asks.ask(from: UUID(), to: rec.id, prompt: "go", raw: false, timeout: .seconds(20))
        #expect(r.source == .idle && r.output == "4500 linhas no total" && !r.truncated, "\(r.output)")
    }
}

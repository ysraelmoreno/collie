import Testing
import Foundation
import CollieTerminal
@testable import CollieDaemonKit

@Suite struct CursorIdleFrameTests {
    private let working = "→ Add a follow-up                                          ctrl+c to stop\nComposer 2.5 · 8.2%   Run Everything\n~/p/probe-neutral · feat/x\n"
    private let idle = "→ Add a follow-up\nComposer 2.5 · 8.2%   Run Everything\n~/p/probe-neutral · feat/x\n"

    private func scrollback(_ frames: [String]) -> ScrollbackBuffer {
        let sb = ScrollbackBuffer(spillURL: nil)
        for f in frames { sb.append(Data(f.utf8)) }
        return sb
    }

    @Test func aShortIdleFrameAfterAWorkingOneIsIdle() {
        #expect(!AskCoordinator.cursorIsWorking(scrollback([working, "⠠⠜ Composing 700 tokens\n", working, idle])))
    }
    @Test func theWorkingFooterOnTheLatestFrameStillHolds() {
        #expect(AskCoordinator.cursorIsWorking(scrollback([idle, working])))
        #expect(AskCoordinator.cursorIsWorking(scrollback(["Editing\n", "ctrl+c to stop\n"])))
    }
    @Test func aRedrawWithoutAPromptBarDoesNotTrustAnOldFooter() {
        #expect(!AskCoordinator.cursorIsWorking(scrollback(["Editing\n", "ctrl+c to stop\n", "tool output line 1\ntool output line 2\n"])))
    }
    @Test func aTypedPromptBarIsStillTheLatestBar() {
        let typing = "→ pong\nComposer 2.5 · 8.2%   Run Everything\n~/p/probe-neutral · feat/x\n"
        #expect(!AskCoordinator.cursorIsWorking(scrollback([working, typing])))
    }
}

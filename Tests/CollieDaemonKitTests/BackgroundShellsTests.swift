import Testing
import Foundation
@testable import CollieDaemonKit

/// Claude Code's footer says how many background shells run (`· 1 shell`); only the latest frame counts.
@Suite struct BackgroundShellsTests {
    @Test func footerOneShell() {
        #expect(AskCoordinator.backgroundShells(["  ⏵⏵ auto mode on · 1 shell · ← 6 agents · ↓ to manage"]) == 1)
    }

    @Test func doneLineStillRunning() {
        #expect(AskCoordinator.backgroundShells(["✻ Churned for 7m 13s · done 3:12 AM · 1 shell still running"]) == 1)
    }

    @Test func twoShells() {
        #expect(AskCoordinator.backgroundShells(["  ⏵⏵ auto mode on · 2 shells"]) == 2)
    }

    @Test func noShell() {
        #expect(AskCoordinator.backgroundShells(["  ⏵⏵ auto mode on · ← 6 agents"]) == 0)
    }

    @Test func oldFrameIgnored() {
        let newer = (1...10).map { "linha nova \($0)" }
        #expect(AskCoordinator.backgroundShells(["  ⏵⏵ auto mode on · 1 shell"] + newer) == 0)
    }
}

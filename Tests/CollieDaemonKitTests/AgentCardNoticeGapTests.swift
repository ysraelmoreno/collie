import Testing
import Foundation
@testable import CollieDaemonKit

/// cd2-4: the gap between two notices to one terminal is each router's own state (no global a test could change under
/// another suite running in parallel).
@Suite struct AgentCardNoticeGapTests {
    @Test func theDefaultGapIsTwentySeconds() async throws {
        #expect(PaddockApps.defaultNoticeGap == .seconds(20))
        try await withDaemon { d, _ in
            #expect(await d.router.noticeGap == .seconds(20))
        }
    }

    @Test func twoDaemonsKeepTheirOwnGaps() async throws {
        try await withDaemon { a, _ in
            try await withDaemon { b, _ in
                await a.router.setNoticeGap(.seconds(3600))
                #expect(await a.router.noticeGap == .seconds(3600))
                #expect(await b.router.noticeGap == .seconds(20))   // the other's change did not reach this one
                await b.router.setNoticeGap(.seconds(2))
                #expect(await b.router.noticeGap == .seconds(2))
                #expect(await a.router.noticeGap == .seconds(3600))
            }
        }
    }

    @Test func aRouterGapChangeLeavesTheDefaultAlone() async throws {
        try await withDaemon { d, _ in
            await d.router.setNoticeGap(.seconds(1))
            #expect(await d.router.noticeGap == .seconds(1))
        }
        #expect(PaddockApps.defaultNoticeGap == .seconds(20))
        try await withDaemon { d, _ in
            #expect(await d.router.noticeGap == .seconds(20))   // a new daemon starts at the default again
        }
    }
}

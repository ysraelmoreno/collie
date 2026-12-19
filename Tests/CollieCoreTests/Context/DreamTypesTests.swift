import Testing
import Foundation
@testable import CollieCore

/// Module 4, task 1: the pure types between the gather and the curator job.
@Suite struct DreamTypesTests {
    @Test func proposalRoundTrips() throws {
        let p = DreamProposal(kind: .pitfall, signature: "check: error # in <path>", attempts: 4, works: 2, agents: ["claude", "cursor"], samples: ["a", "b"])
        let back = try JSONDecoder().decode(DreamProposal.self, from: JSONEncoder().encode(p))
        #expect(back == p)
        #expect(DreamProposal.Kind(rawValue: "procedure") == .procedure)
    }

    @Test func signatureIsCutAtCreation() {
        let p = DreamProposal(kind: .pitfall, signature: String(repeating: "x", count: 400), attempts: 3, works: 2)
        #expect(p.signature.count == DreamLimits.signatureMax && DreamLimits.signatureMax == 160)
    }

    @Test func samplesAreFewAndShortWithoutSplittingACharacter() {
        let long = String(repeating: "é", count: 150)   // 300 B
        let p = DreamProposal(kind: .pitfall, signature: "s", attempts: 3, works: 2, samples: [long, "b", "c", "d"])
        #expect(p.samples.count == 3)
        #expect(p.samples[0].utf8.count == 200 && p.samples[0].allSatisfy { $0 == "é" })
    }

    @Test func limitsMatchThePlan() {
        #expect(DreamLimits.minFailureWorks == 2 && DreamLimits.minFailureAttempts == 3 && DreamLimits.minSuccessWorks == 3)
        #expect(DreamLimits.jobsPerRun == 3 && DreamLimits.jobsPerDay == 3 && DreamLimits.attemptsWindowDays == 30 && DreamLimits.minNewAttempts == 10)
    }

    @Test func readinessIsReadyOnlyWhenEveryDoorIsOpen() {
        let ok = DreamReadiness(days: 14, attempts: 30, works: 8, failed: 10, agents: 2, signatures: 3, sequences: 0)
        #expect(ok.ready && ok.reasons.isEmpty)
        #expect(!DreamReadiness().ready && DreamReadiness().reasons.count == 5)
        var young = ok; young.days = 13
        #expect(!young.ready && young.reasons.count == 1)
        var few = ok; few.attempts = 29; few.works = 7; few.failed = 9
        #expect(few.reasons.count == 3)
    }

    @Test func oneStepSequenceOpensTheLastDoorInsteadOfThreeSignatures() {
        var r = DreamReadiness(days: 20, attempts: 40, works: 9, failed: 12, signatures: 2, sequences: 0)
        #expect(!r.ready)
        r.sequences = 1
        #expect(r.ready)
    }

    @Test func oneAgentIsNotBlocking() {
        #expect(DreamReadiness(days: 14, attempts: 30, works: 8, failed: 10, agents: 1, signatures: 3).ready)
    }
}

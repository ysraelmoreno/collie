import Foundation

/// Module 4 (dreaming), task 1: the limits and the pure types between phase 1 (gather, no model) and phase 2 (the curator's
/// `dream` job). No switch (D9): a phase of consolidation, guarded by the readiness gate and `ContextEngine` only.
public enum DreamLimits {
    public static let minFailureWorks = 2, minFailureAttempts = 3, minSuccessWorks = 3
    public static let jobsPerRun = 3, jobsPerDay = 3, attemptsWindowDays = 30, minNewAttempts = 10
    /// Same cap as `TrapCandidates.signatureMax`.
    public static let signatureMax = 160
    public static let sampleMax = 200, samplesMax = 3
    /// Bytes read from the attempt logs in one pass (a damaged or huge file never stalls the daemon).
    public static let readMaxBytes = 4 * 1024 * 1024
    /// Open (`proposed`, unreviewed) dream proposals one store may hold, queued jobs included: at the cap the pass queues
    /// nothing (D5). Past `MemoryCleanup.proposalAge` an unreviewed one is discarded by the lifecycle pass (restorable).
    public static let openProposalsMax = 10
}

/// What phase 1 hands to phase 2: a repeated failure (`pitfall`) or a repeated sequence of done steps (`procedure`).
public struct DreamProposal: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case pitfall, procedure }
    public var kind: Kind
    /// Stable key (dedupe and "already seen"), at most `DreamLimits.signatureMax` characters.
    public var signature: String
    public var attempts: Int
    public var works: Int
    public var agents: [String]
    /// At most 3, each at most 200 bytes (attempt text is agent output: data).
    public var samples: [String]

    public init(kind: Kind, signature: String, attempts: Int, works: Int, agents: [String] = [], samples: [String] = []) {
        self.kind = kind
        self.signature = String(signature.prefix(DreamLimits.signatureMax))
        self.attempts = attempts; self.works = works; self.agents = agents
        self.samples = samples.prefix(DreamLimits.samplesMax).map(Self.cut)
    }

    /// At most `sampleMax` bytes, never in the middle of a character.
    static func cut(_ s: String) -> String {
        var out = ""
        for ch in s { if out.utf8.count + String(ch).utf8.count > DreamLimits.sampleMax { break }; out.append(ch) }
        return out
    }
}

/// The data-readiness gate (plan, "Porta de prontidão"): `collie memory dream --dry-run` prints it. Not ready = dreaming
/// stays off, a valid result and not a failure.
public struct DreamReadiness: Codable, Equatable, Sendable {
    public static let minDays = 14, minAttempts = 30, minWorks = 8, minFailed = 10, minSignatures = 3, minSequences = 1
    public var days: Int                 // age of the oldest attempt in the log (module 3's data), whole days
    public var attempts: Int             // in the window
    public var works: Int
    public var failed: Int
    public var agents: Int
    public var signatures: Int           // failure signatures with ≥ 3 attempts in ≥ 2 works
    public var sequences: Int            // done-step sequences in ≥ 3 works
    public var proposals: Int            // what phase 1 would send now (after dropping what memory covers)
    public var covered: Int              // dropped: memory already covers it, or it was seen

    public init(days: Int = 0, attempts: Int = 0, works: Int = 0, failed: Int = 0, agents: Int = 0, signatures: Int = 0,
                sequences: Int = 0, proposals: Int = 0, covered: Int = 0) {
        self.days = days; self.attempts = attempts; self.works = works; self.failed = failed; self.agents = agents
        self.signatures = signatures; self.sequences = sequences; self.proposals = proposals; self.covered = covered
    }

    /// Why the gate fails; empty = ready.
    public var reasons: [String] {
        var r: [String] = []
        if days < Self.minDays { r.append(tr("dados do módulo 3 com \(days) dia(s), preciso de \(Self.minDays)", "module 3 data is \(days) day(s) old, need \(Self.minDays)")) }
        if attempts < Self.minAttempts { r.append(tr("\(attempts) tentativa(s) na janela, preciso de \(Self.minAttempts)", "\(attempts) attempt(s) in the window, need \(Self.minAttempts)")) }
        if works < Self.minWorks { r.append(tr("\(works) trabalho(s), preciso de \(Self.minWorks)", "\(works) work(s), need \(Self.minWorks)")) }
        if failed < Self.minFailed { r.append(tr("\(failed) falha(s), preciso de \(Self.minFailed)", "\(failed) failure(s), need \(Self.minFailed)")) }
        if signatures < Self.minSignatures, sequences < Self.minSequences {
            r.append(tr("\(signatures) assinatura(s) de falha repetida (preciso de \(Self.minSignatures)) e \(sequences) sequência(s) de passos (preciso de \(Self.minSequences))",
                        "\(signatures) repeated failure signature(s) (need \(Self.minSignatures)) and \(sequences) step sequence(s) (need \(Self.minSequences))"))
        }
        return r
    }
    public var ready: Bool { reasons.isEmpty }
}

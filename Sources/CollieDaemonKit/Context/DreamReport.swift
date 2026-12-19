import Foundation
import CollieCore
import CollieProtocol

/// `collie memory dream` (module 4, task 8). `--dry-run` is the data-readiness gate: it reads the attempt log of one repo and
/// says plainly whether dreaming has anything to work with; it queues nothing and calls no model. Without it (admin) it runs a
/// pass now through `dreamIfDue`, which still needs the per-user switch.
extension CommandRouter {
    struct DreamReport: Codable, Sendable {
        var dryRun: Bool
        var enabled: Bool
        var ready: Bool
        var readiness: DreamReadiness
        var reasons: [String]
        var proposals: [DreamProposal]
        var queued: Int?
        var text: String
    }

    /// `repo`'s attempts as both the dry run and the schedule read them (one path: the two never drift).
    func dreamAttempts(_ repo: RepoMemory, now: Date) -> [AttemptRecord] {
        DreamGather.readAttempts(dir: config.paths.root.appendingPathComponent("attempts"), store: repo.key, now: now)
    }

    /// Phase 1 over `repo`'s attempts, nothing written. The repo's records and its already-seen signatures count as coverage.
    func dreamGather(_ repo: RepoMemory, now: Date, attempts: [AttemptRecord]? = nil) async -> DreamGather.Gathered {
        let root = config.paths.root
        let mine = attempts ?? dreamAttempts(repo, now: now)
        let records = (try? await repo.run { $0.store.all().records }) ?? []
        let prefix = repo.key + "|"
        let seen = Set(dreamMarks().seen.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) })
        return DreamGather.gather(mine, memories: records, seen: seen, now: now, states: DreamGather.stateLoader(StateStore(root: root)))
    }

    static func dreamText(_ r: DreamReadiness, enabled: Bool, proposals: [DreamProposal], dryRun: Bool, queued: Int?) -> String {
        var l: [String] = []
        l.append(r.ready ? tr("Porta de dados: PASSOU.", "Data gate: PASSED.")
                         : tr("Porta de dados: NÃO passou. O sonho fica desligado (resultado válido, não é falha).", "Data gate: FAILED. Dreaming stays off (a valid result, not an error)."))
        l.append(contentsOf: r.reasons.map { "  - \($0)" })
        l.append(tr("Dados: \(r.days) dia(s) de tentativas, \(r.attempts) na janela de \(DreamLimits.attemptsWindowDays) dias, \(r.works) trabalho(s), \(r.failed) falha(s), \(r.agents) agente(s).",
                    "Data: \(r.days) day(s) of attempts, \(r.attempts) in the \(DreamLimits.attemptsWindowDays)-day window, \(r.works) work(s), \(r.failed) failure(s), \(r.agents) agent(s)."))
        l.append(tr("Padrões: \(r.signatures) assinatura(s) de falha repetida, \(r.sequences) sequência(s) de passos; \(r.proposals) proposta(s) novas, \(r.covered) já coberta(s) pela memória.",
                    "Patterns: \(r.signatures) repeated failure signature(s), \(r.sequences) step sequence(s); \(r.proposals) new proposal(s), \(r.covered) already covered by memory."))
        l.append(enabled ? tr("Chave do sonho: ligada.", "Dream switch: on.") : tr("Chave do sonho: desligada (ligue com `collie memory curator --dream on`).", "Dream switch: off (turn on with `collie memory curator --dream on`)."))
        if dryRun { l.append(tr("Dry-run: nada foi enfileirado nem enviado ao curador.", "Dry run: nothing was queued or sent to the curator.")) }
        if let queued { l.append(tr("Enfileirados: \(queued) job(s).", "Queued: \(queued) job(s).")) }
        for p in proposals {
            l.append("- \(p.kind.rawValue): \(RerailText.clean(p.signature, max: DreamLimits.signatureMax)) (\(p.attempts)/\(p.works))")
        }
        l.append(tr("A linha de base W0.1 também precisa existir antes de ligar (conferência manual).", "The W0.1 baseline must also exist before turning it on (a manual check)."))
        return l.joined(separator: "\n")
    }

    func dreamCommand(_ r: Request, repo: RepoMemory, now: Date) async throws -> JSONValue {
        let dry = flag(r, "dryRun"), enabled = await curator.dreamEnabled
        let g = await dreamGather(repo, now: now)
        var queued: Int?
        if !dry {
            // the switch, the day and the caps are dreamIfDue's; `--now` only skips the "10 new attempts" door
            queued = await dreamIfDue(repo, now: now, ignoreNewAttempts: flag(r, "now"))
        }
        let rep = DreamReport(dryRun: dry, enabled: enabled, ready: g.readiness.ready, readiness: g.readiness, reasons: g.readiness.reasons,
                              proposals: g.proposals, queued: queued,
                              text: Self.dreamText(g.readiness, enabled: enabled, proposals: g.proposals, dryRun: dry, queued: queued))
        return try isoJSON(rep)
    }
}

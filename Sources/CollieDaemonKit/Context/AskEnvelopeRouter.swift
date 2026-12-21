import Foundation
import CollieCore
import CollieProtocol

/// Phase 2, task 4: the router's half of the typed `ask` envelope (`AskEnvelope` is the pure half). No memory ranking,
/// injection or recall path is involved: a memory ref is looked up by id8 for its title, nothing is searched or recorded.
extension CommandRouter {
    /// Whether `r` asks with an envelope flag (`--objective`, `--constraints`, `--ref`).
    nonisolated func hasAskEnvelope(_ r: Request) -> Bool {
        AskEnvelope.flags.contains { k in
            switch r.args[k] { case nil, .null?: false; case .string(let s)?: !s.isEmpty; case .array(let a)?: !a.isEmpty; default: true }
        }
    }

    /// The envelope prompt for `r`, or nil when `r` has no envelope flag (the plain ask: its `prompt`, untouched).
    /// `--objective` is then required; `--raw` takes no envelope. The refs are resolved here, never read: a path is shown as
    /// written, a memory by id8 and title (verified, visible to the asker), a result by id.
    func askEnvelopePrompt(_ r: Request, from asker: UUID) async throws(ProtocolError) -> String? {
        guard hasAskEnvelope(r) else { return nil }
        func bad(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }
        guard let objective = str(r, "objective"), !objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw bad(tr("--constraints e --ref pedem --objective: diga o objetivo do pedido", "--constraints and --ref need --objective: say what the ask is for"))
        }
        if let free = str(r, "prompt"), free.utf8.count > AskEnvelope.detailsMax {
            throw bad(tr("o texto livre passa de \(AskEnvelope.detailsMax) bytes e o envelope o cortaria: ponha o texto longo num arquivo e cite-o com --ref, ou tire o envelope",
                         "the free text is over \(AskEnvelope.detailsMax) bytes and the envelope would cut it: put the long text in a file and name it with --ref, or drop the envelope"))
        }
        guard !flag(r, "raw") else { throw bad(tr("--raw não leva envelope (--objective, --constraints, --ref)", "--raw takes no envelope (--objective, --constraints, --ref)")) }
        var raws: [String] = []
        switch r.args["ref"] {
        case .string(let s)?: raws = [s]
        case .array(let a)?:
            raws = a.compactMap { if case .string(let s) = $0 { s } else { nil } }
            guard raws.count == a.count else { throw bad("--ref must be a string or an array of strings") }
        default: break
        }
        raws = raws.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard raws.count <= AskEnvelope.maxRefs else { throw bad(tr("no máximo \(AskEnvelope.maxRefs) --ref", "at most \(AskEnvelope.maxRefs) --ref")) }
        var refs: [AskEnvelope.Ref] = []
        for raw in raws {
            if AskEnvelope.isResultId(raw) { refs.append(.result(raw)) }
            else if AskEnvelope.isMemoryId8(raw), let title = await memoryTitle(id8: raw, asker: asker) { refs.append(.memory(id8: raw, title: title)) }
            else { refs.append(.path(raw)) }   // 8 hex characters no memory has: a file name, shown as written
        }
        return AskEnvelope.compose(objective: objective, constraints: str(r, "constraints"), refs: refs, details: str(r, "prompt"), clean: Self.askClean)
    }

    /// Agent text in the envelope or its reply: neutralized as a memory title is, then cleaned and capped.
    static let askClean: ContextBudget.Cleaner = { StateStore.clean(MemoryService.neutralize($0), $1) }

    /// The reply of a helper as the asker reads it (`AskEnvelope.frameReply`): named, unverified, neutralized. Only for an ask
    /// that had an envelope; a plain ask's reply is untouched.
    nonisolated func framedAskReply(_ output: String, helper: String) -> String {
        AskEnvelope.frameReply(helper: helper, reply: output, neutralize: MemoryService.neutralize)
    }

    /// The title of the active, verified memory whose id starts with `id8`, when the asker may see it; nil otherwise.
    private func memoryTitle(id8: String, asker: UUID) async -> String? {
        guard let me = ws.terminals.first(where: { $0.id == asker }) else { return nil }
        let prov = memory.provenance, paddock = ws.paddocks.first { $0.id == me.paddockId }?.name, p = id8.lowercased()
        let found = try? await memory.repo(for: me.cwd).run { m in
            m.store.all().records.filter {
                $0.status == .active && MemoryService.shortId($0.id).lowercased() == p && MemoryService.visible($0, paddock: paddock, lot: m.lotId) && prov.isVerified($0)
            }.map(\.title)
        }
        return found?.count == 1 ? found?.first : nil
    }
}

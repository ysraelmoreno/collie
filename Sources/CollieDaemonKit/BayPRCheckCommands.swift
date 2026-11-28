import Foundation
import CollieCore
import CollieProtocol

/// p6-4: the two ways out of `aguardandoPR`, both the owner's (design "Fluxo de landing" 4: no watcher in the background):
/// `admin.bay.pr-check` fetches the PR's target into a private ref and proves the pushed commit is on it (merge: an
/// ancestor; rebase-merge: `git cherry` finds every commit equivalent); `admin.bay.merged` is the owner's word (a squash
/// merge, or a fetch that cannot run). No timer, no periodic task, no fetch anywhere else.
/// Decision: the busy set of `admin.bay.pr` (`bayPushing`) also holds the bay during the check's fetch, so a push, a land
/// or a drop never interleaves with it.
extension CommandRouter {
    private func awaitingPR(_ a: Bay) throws -> BayPR {
        func refuse(_ pt: String, _ en: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: tr(pt, en)) }
        guard a.state == .aguardandoPR else {
            throw refuse("a baia '\(a.name)' não está aguardando PR (está \(a.state.rawValue))",
                         "the bay '\(a.name)' is not awaiting a PR (it is \(a.state.rawValue))")
        }
        guard let pr = a.pr else {
            throw refuse("a baia '\(a.name)' não tem PR publicado: publique antes", "the bay '\(a.name)' has no published PR: publish first")
        }
        guard bayLandTasks[a.id] == nil, !bayDropping.contains(a.id) else {
            throw ProtocolError(code: .conflict, message: tr("a baia '\(a.name)' já está em andamento", "the bay '\(a.name)' is already in progress"))
        }
        guard !bayPushing.contains(a.id) else { throw Self.bayPushBusy(a) }
        return pr
    }

    /// Writes `aterrissado` (keeping `pr`, its URL stays in the history) when the bay is still awaiting that same PR.
    private func landAwaitingPR(_ a: Bay, pr: BayPR) async throws {
        guard let i = ws.bays.firstIndex(where: { $0.id == a.id }), ws.bays[i].state == .aguardandoPR, ws.bays[i].pr == pr,
              ws.bays[i].go(.aterrissado) else {
            throw ProtocolError(code: .conflict, message: tr("a baia '\(a.name)' mudou durante a conferência; recarregue",
                                                             "the bay '\(a.name)' changed during the check; reload"))
        }
        let b = ws.bays[i], hub = hub
        try await persist()
        Task { await hub.emit(.bay(b)) }
    }

    func bayMerged(_ a: Bay) async throws -> JSONValue {
        let pr = try awaitingPR(a)
        try await landAwaitingPR(a, pr: pr)
        return .object(["name": .string(a.name), "merged": .bool(true), "how": .string("owner"), "state": .string(Bay.State.aterrissado.rawValue)])
    }

    func bayPRCheck(_ a: Bay, paddock p: Paddock) async throws -> JSONValue {
        let pr = try awaitingPR(a)
        guard !pr.remote.hasPrefix("-"), !pr.target.hasPrefix("-"), !pr.target.isEmpty else {
            throw ProtocolError(code: .invalidArgs, message: tr("remoto ou base do PR inválido", "invalid PR remote or target"))
        }
        bayPushing.insert(a.id)   // before the first await (the actor is reentrant)
        defer { bayPushing.remove(a.id) }

        let git = fieldGit(p), dir = git.dir
        let ref = "refs/collie/pr-base/\(a.id.uuidString.prefix(8).lowercased())"
        func run(_ args: [String]) async -> ProcessResult? { try? await git.laneGit(args, in: dir) }
        func out(_ args: [String]) async -> String? {
            await run(args).flatMap { $0.status == 0 ? $0.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : nil }
        }

        // the private ref only: no FETCH_HEAD (a race with other fetches), no refs/remotes (`--refmap=`: git would update
        // the remote-tracking ref of a configured remote opportunistically), no local branch, no tags
        var failure: Error?
        var probe: (how: String?, base: String)?
        do {
            let fetched = try await GitRunner.$sandbox.withValue(nil) {
                try await GitRunner.run(["fetch", "--no-tags", "--no-write-fetch-head", "--no-recurse-submodules", "--refmap=",
                                         pr.remote, "+refs/heads/\(pr.target):\(ref)"],
                                        in: dir, timeout: .seconds(120), cap: Self.bayPushCap)
            }
            guard fetched.status == 0, let base = await out(["rev-parse", "--verify", "\(ref)^{commit}"]) else {
                let shown = PushOutput.shown(fetched.stderr + "\n" + fetched.stdout)
                throw ProtocolError(code: .unavailable, message: tr("não foi possível buscar \(pr.target) em \(pr.remote):\n\(shown)",
                                                                    "could not fetch \(pr.target) from \(pr.remote):\n\(shown)"))
            }
            if await run(["merge-base", "--is-ancestor", pr.pushedHead, ref])?.status == 0 {
                probe = ("ancestor", base)
            } else {
                // rebase-merge: the commits recreated on the base; `-` = an equivalent one is there, `+` = missing
                guard let cherry = await run(["cherry", ref, pr.pushedHead]), cherry.status == 0 else {
                    throw ProtocolError(code: .internal, message: tr("git cherry falhou", "git cherry failed"))
                }
                let lines = cherry.stdout.split(separator: "\n")
                let all = !lines.contains { $0.hasPrefix("+") } && lines.contains { $0.hasPrefix("-") }
                probe = (all ? "cherry" : nil, base)
            }
        } catch { failure = error }
        _ = await run(["update-ref", "-d", ref])   // always, whatever happened above
        if let failure { throw (failure as? ProtocolError) ?? ProtocolError(code: .internal, message: "\(failure)") }
        guard let probe else { throw ProtocolError(code: .internal, message: "pr-check: no result") }

        // commits after the pushed one are never counted as merged
        let unpushed = await out(["rev-list", "--count", "\(pr.pushedHead)..refs/heads/\(a.branch)"]).flatMap { Int($0) } ?? 0
        var o: [String: JSONValue] = ["name": .string(a.name), "base": .string(String(probe.base.prefix(12)))]
        if unpushed > 0 { o["unpushed"] = .number(Double(unpushed)) }
        if let how = probe.how {
            try await landAwaitingPR(a, pr: pr)
            o["merged"] = .bool(true); o["how"] = .string(how); o["state"] = .string(Bay.State.aterrissado.rawValue)
        } else {
            o["merged"] = .bool(false); o["state"] = .string(Bay.State.aguardandoPR.rawValue)
            o["hint"] = .string(tr("a base ainda não contém o commit da baia; se o PR foi mergeado com squash, use 'já foi mergeado'",
                                   "the base does not contain the bay's commit yet; if the PR was squash-merged, use 'already merged'"))
        }
        return .object(o)
    }
}

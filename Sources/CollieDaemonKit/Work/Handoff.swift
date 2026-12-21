import Foundation
import CollieCore
import CollieProtocol

/// M10.1: the handoff a loop leaves when it ends, `<root>/handoff/<paddock id>.md` (one per paddock, overwritten, 0600 in
/// a 0700 dir, at most `maxBytes`): the work, its tasks (done/deferred), short shas, the decisions and pitfalls saved
/// since the loop started (titles and ids, never a body) and the next wave when the repo's roadmap has its file. Only what
/// the daemon already holds; a new Shepherd session reads it with `collie work handoff`.
/// Decision (M10.1): named by the paddock's id, not its name: a name may hold any character, an id is always a safe name.
enum Handoff {
    static let maxBytes = 4096
    /// The state's share, rendered last: it never pushes out the tasks or the new memory.
    static let stateMaxBytes = 1500
    static var none: String { tr("Não há passagem de turno neste cercado: ela é gravada quando um laço termina.", "There is no handoff in this paddock: it is written when a loop ends.") }

    /// Phase 2, task 1: the newest handoffs kept per paddock (one file per work).
    static let keepPerPaddock = 20

    struct Memory: Equatable, Sendable { var id: UUID; var kind: MemoryKind; var title: String }

    static func file(root: URL, paddock: UUID) -> URL {
        root.appendingPathComponent("handoff/\(paddock.uuidString.lowercased()).md")
    }

    /// `<root>/handoff/<paddock id>/<work id>.md`: both ids are UUIDs, so a title never reaches a path.
    static func file(root: URL, paddock: UUID, work: UUID) -> URL {
        root.appendingPathComponent("handoff/\(paddock.uuidString.lowercased())/\(work.uuidString.lowercased()).md")
    }

    /// The handoff of `work`: its own file, the paddock's file as the latest copy, and the oldest files past `keepPerPaddock` gone.
    /// `at` stamps the work file (the order retention and the "latest" list read); a tie is broken by name.
    @discardableResult
    static func write(_ text: String, work: UUID, root: URL, paddock: UUID, at: Date = Date(), latest wantLatest: Bool = true) -> Bool {
        let f = file(root: root, paddock: paddock, work: work)
        guard write(text, to: f) else { return false }
        try? FileManager.default.setAttributes([.modificationDate: at], ofItemAtPath: f.path)
        let latest = wantLatest ? write(text, to: file(root: root, paddock: paddock)) : true
        for old in works(root: root, paddock: paddock).dropFirst(keepPerPaddock) { try? FileManager.default.removeItem(at: old.url) }
        return latest
    }

    /// The paddock's per-work handoffs, newest first.
    static func works(root: URL, paddock: UUID) -> [(id: UUID, url: URL, at: Date)] {
        let dir = file(root: root, paddock: paddock, work: UUID()).deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.compactMap { n -> (UUID, URL, Date)? in
            guard n.hasSuffix(".md"), let id = UUID(uuidString: String(n.dropLast(3))) else { return nil }
            let u = dir.appendingPathComponent(n)
            return (id, u, ((try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date) ?? .distantPast)
        }.sorted { ($0.2, $0.0.uuidString) > ($1.2, $1.0.uuidString) }
    }

    /// Module 2 (task 5, C4): with `state` (nil only with the engine off) its rendering comes last, without `Feito:` (the task list
    /// has it), in at most `stateMaxBytes`; nil: as before.
    static func text(_ w: Work, memories: [Memory], nextWave: String?, state: AgentState? = nil, now: Date = Date()) -> String {
        let ran = w.tasks.filter { t in w.loop?.tasks?.contains(t.id) ?? true }
        let done = ran.filter { $0.state == .done }, deferred = ran.filter { $0.state == .deferred }
        let open = w.loop == nil ? ran.filter { [.open, .inProgress].contains($0.state) } : []   // a loop ran its tasks; a work with none lists what is left
        let how = w.loop?.stopReason.map { tr("parou (\(RerailText.clean($0.label)))", "stopped (\(RerailText.clean($0.label)))") } ?? tr("terminou", "ended")
        let iso = ISO8601DateFormatter()
        var lines = [tr("# Passagem de turno", "# Handoff"),
                     w.loop == nil
                     ? tr("Trabalho «\(RerailText.clean(w.title))» [\(w.id.uuidString.lowercased())]: encerrado em \(iso.string(from: w.closedAt ?? now)), "
                          + "\(done.count) feitas, \(deferred.count) adiadas, \(open.count) abertas. Estado: collie work status; resumo: collie work history --id <id>.",
                          "Work «\(RerailText.clean(w.title))» [\(w.id.uuidString.lowercased())]: closed at \(iso.string(from: w.closedAt ?? now)), "
                          + "\(done.count) done, \(deferred.count) deferred, \(open.count) open. State: collie work status; summary: collie work history --id <id>.")
                     : tr("Trabalho «\(RerailText.clean(w.title))» [\(w.id.uuidString.lowercased())]: o laço \(how) em \(iso.string(from: w.loop?.endedAt ?? now)), "
                        + "\(done.count) feitas, \(deferred.count) adiadas. Estado: collie work status; resumo: collie work history --id <id>.",
                        "Work «\(RerailText.clean(w.title))» [\(w.id.uuidString.lowercased())]: the loop \(how) at \(iso.string(from: w.loop?.endedAt ?? now)), "
                        + "\(done.count) done, \(deferred.count) deferred. State: collie work status; summary: collie work history --id <id>.")]
        if let n = nextWave { lines.append(tr("Próxima onda prevista: \(RerailText.clean(n, max: 200))", "Next wave planned: \(RerailText.clean(n, max: 200))")) }
        // short shas only: a commit subject is agent text
        var seen = Set<String>()
        let commits: [String] = done.flatMap { t -> [String] in t.evidence?.commits ?? [] }
        let shas = commits.compactMap { $0.split(separator: " ").first.map { String($0) } }
            .filter { (4...40).contains($0.count) && $0.allSatisfy(\.isHexDigit) && seen.insert($0).inserted }
        if !shas.isEmpty { lines.append("Commits: " + shas.prefix(30).joined(separator: " ")) }
        if !ran.isEmpty { lines.append(tr("## Tarefas", "## Tasks")) }
        lines += done.map { WorkStatusText.doneLine($0) ?? tr("✓ \(RerailText.clean($0.title)) · marcada à mão, sem check", "✓ \(RerailText.clean($0.title)) · marked by hand, no check") }
        lines += deferred.map { tr("– \(RerailText.clean($0.title)) · adiada: \(RerailText.clean($0.reason ?? $0.lastFailure ?? "sem razão registrada", max: 200))",
                                          "– \(RerailText.clean($0.title)) · deferred: \(RerailText.clean($0.reason ?? $0.lastFailure ?? "no reason recorded", max: 200))") }
        lines += open.map { tr("◦ \(RerailText.clean($0.title)) · aberta", "◦ \(RerailText.clean($0.title)) · open") }
        if !memories.isEmpty { lines.append(tr("## Memória nova (só títulos; o corpo: collie memory get <id>)", "## New memory (titles only; the body: collie memory get <id>)")) }
        lines += memories.map { m in
            "\(m.kind == .pitfall ? tr("armadilha", "pitfall") : tr("decisão", "decision")) \(String(m.id.uuidString.prefix(8)).lowercased()): \(RerailText.clean(m.title, max: 160))"
        }
        if let state {
            var s = state; s.done = []
            let r = s.render(lang: L10n.current).split(separator: "\n").map(String.init)
            lines += AgentState.bounded(r, maxBytes: stateMaxBytes).split(separator: "\n").map(String.init)
        }
        return bounded(lines)
    }

    /// Lines joined up to `maxBytes` UTF-8 bytes; the cut ends with "… e mais <n>".
    static func bounded(_ lines: [String]) -> String {
        var out = ""
        for (i, l) in lines.enumerated() {
            let tail = tr("\n… e mais \(lines.count - i)\n", "\n… and \(lines.count - i) more\n")
            if out.utf8.count + l.utf8.count + 1 + tail.utf8.count > maxBytes { return out + tail }
            out += l + "\n"
        }
        return out
    }

    /// "Onda <n+1> (<path>)" when `title` names "Onda <n>" and `<repo>/docs/superpowers/roadmap/*/onda<n+1>*.md` exists.
    static func nextWave(title: String, repoRoot: URL) -> String? {
        guard let r = title.range(of: #"[Oo]nda (\d+)"#, options: .regularExpression),
              let n = Int(title[r].dropFirst(5)) else { return nil }
        let roadmap = repoRoot.appendingPathComponent("docs/superpowers/roadmap"), fm = FileManager.default
        for dir in ((try? fm.contentsOfDirectory(atPath: roadmap.path)) ?? []).sorted() {
            for f in ((try? fm.contentsOfDirectory(atPath: roadmap.appendingPathComponent(dir).path)) ?? []).sorted()
            where f == "onda\(n + 1).md" || (f.hasPrefix("onda\(n + 1)-") && f.hasSuffix(".md")) {
                return "Onda \(n + 1) (docs/superpowers/roadmap/\(dir)/\(f))"
            }
        }
        return nil
    }

    /// Writes `text` to `url` (a temp file renamed over it), 0600 in a 0700 dir. false: it could not be written.
    @discardableResult
    static func write(_ text: String, to url: URL) -> Bool {
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(dir.path, 0o700)
        let tmp = dir.appendingPathComponent(".\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: tmp.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { return false }
        guard rename(tmp.path, url.path) == 0 else { unlink(tmp.path); return false }
        return true
    }
}

extension CommandRouter {
    /// M10.1: the handoff of `w`'s loop, written for `paddock`. The memories are the paddock repo's decisions and pitfalls
    /// created since the loop started (titles only). Never fails the loop's end.
    func writeHandoff(_ w: Work, paddock: UUID, withState: Bool = true) async {
        let p = ws.paddocks.first(where: { $0.id == paddock })
        var mems: [Handoff.Memory] = []
        if let p, !p.isFolder, let since = w.loop?.startedAt {
            let repo = await memory.repo(for: p.repoRoot)
            let name = p.name
            mems = (try? await repo.run { m in
                m.store.all().records.filter {
                    $0.status == .active && [.decision, .pitfall].contains($0.kind) && $0.createdAt >= since
                        && MemoryService.visible($0, paddock: name, lot: nil)
                }.sorted { $0.createdAt < $1.createdAt }.map { Handoff.Memory(id: $0.id, kind: $0.kind, title: $0.title) }
            }) ?? []
        }
        let next = p.flatMap { $0.isFolder ? nil : Handoff.nextWave(title: w.title, repoRoot: URL(fileURLWithPath: $0.repoRoot)) }
        // module 2, D9: the work's state, always (none with the daemon's brake off, `config.contextEngine`)
        let state = config.contextEngine && withState ? StateStore(root: config.paths.root).load(work: w.id) : nil
        let text = Handoff.text(w, memories: mems, nextWave: next, state: state)
        // a work with no loop never takes the place of a loop's handoff as the paddock's latest
        var latest = true
        if w.loop == nil, let head = (try? String(contentsOf: Handoff.file(root: config.paths.root, paddock: paddock), encoding: .utf8))?
            .split(separator: "\n").prefix(3).joined(separator: "\n"),
           let m = head.firstMatch(of: /\[([0-9a-fA-F-]{36})\]/), let prior = UUID(uuidString: String(m.1)), prior != w.id,
           let pw = try? await work.get(prior), pw.loop != nil { latest = false }
        if !Handoff.write(text, work: w.id, root: config.paths.root, paddock: paddock, latest: latest) { memoryLog("handoff: not written") }
    }

    /// `work.handoff`: with `id` (a work's UUID or its first 8+ hex characters) that work's handoff; without, the paddock's latest
    /// plus the other works that have one (id8 · title · end time), newest first, at most 5.
    func handoffReply(paddock: UUID, id: String?) async -> JSONValue {
        let root = config.paths.root, listed = Handoff.works(root: root, paddock: paddock)
        func read(_ u: URL) -> String? {
            (try? Data(contentsOf: u)).flatMap { $0.count <= 2 * Handoff.maxBytes ? String(data: $0, encoding: .utf8) : nil }
        }
        var text: String?
        if let id {
            let p = id.trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: "-", with: "")
            let hit = p.count >= 8 ? listed.filter { $0.id.uuidString.lowercased().replacingOccurrences(of: "-", with: "").hasPrefix(p) } : []
            text = hit.count == 1 ? read(hit[0].url) : nil
        } else {
            text = read(Handoff.file(root: root, paddock: paddock))
            let others = listed.dropFirst().prefix(5)
            if text != nil, !others.isEmpty {
                let iso = ISO8601DateFormatter()
                var rows: [String] = []
                for o in others {
                    let w = try? await work.get(o.id)
                    let end = w?.loop?.endedAt ?? w?.closedAt ?? o.at
                    rows.append("\(String(o.id.uuidString.prefix(8)).lowercased()) · \(RerailText.clean(w?.title ?? "?", max: 80)) · \(iso.string(from: end))")
                }
                text = (text ?? "") + "\n" + tr("## Outros trabalhos (collie work handoff --id <id>)", "## Other works (collie work handoff --id <id>)") + "\n" + rows.joined(separator: "\n") + "\n"
            }
        }
        return .object(["output": .string(text ?? Handoff.none), "exists": .bool(text != nil)])
    }
}

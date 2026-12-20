import Foundation
import CollieCore
import CollieProtocol

/// `memory.stats`: the event log (`MemoryEventLog`) summed up — usage, maintenance, the learning signal, cost and week-over-
/// week trends. Pure (`compute`): the router hands it the events already filtered to the caller's scope.
/// Savings are never estimated: with no controlled comparison, only trends are shown, with `caveat` saying so.
enum MemoryObservability {
    /// A failure reason's head: the text before its first `:`, `(` or newline, past a leading "curator: " (else every
    /// internal error would share one bucket), at most 60 characters; empty or missing: "unknown".
    static func reasonBucket(_ reason: String?) -> String {
        var s = (reason ?? "").trimmingCharacters(in: .whitespacesAndNewlines)[...]
        if s.hasPrefix("curator: ") { s = s.dropFirst(9) }
        let head = s.prefix { $0 != ":" && $0 != "(" && $0 != "\n" }.trimmingCharacters(in: .whitespaces)
        return head.isEmpty ? "unknown" : String(head.prefix(60))
    }
    static var caveat: String { tr("economia não medida diretamente (sem comparação controlada); tendências apenas", "savings not measured directly (no controlled comparison); trends only") }
    static let deadAfterDays = 30, repeatWithinDays = 14, topMax = 10, candidatesTop = 5

    struct Day: Codable, Sendable, Equatable { var day: String; var value: Double }
    struct MemoryRef: Codable, Sendable, Equatable { var id: UUID; var title: String?; var count: Int }
    struct Repeat: Codable, Sendable, Equatable {
        var subject: String
        /// Corrections of this subject in the period, and how many of them came ≤ 14 days after another one.
        var corrections: Int, repeats: Int
        var last: Date
        /// The memory the latest correction was about (its nearest stored memory), when there was one.
        var memory: UUID?
    }
    struct Usage: Codable, Sendable, Equatable {
        var injectionsPerDay: [Day] = [], prompts = 0, promptsWithMemory = 0
        /// promptsWithMemory / prompts; nil without prompts.
        var coverage: Double?
        var top: [MemoryRef] = []
        /// Active memories older than 30 days that were not injected in the last 30 (`deadShare` of those old enough).
        /// Enforced memories (`enforcedBy`) are not injected by design: out of `dead` and its share, counted in `enforced`.
        var dead: [MemoryRef] = [], deadShare: Double?
        var enforced = 0
        /// B3.6: the period's memories whose check is gone (`enforcedGonePass`), one line each, newest first: the path
        /// (`MapDrift.shownPath`: "caminho recusado" when not plain) and the short id. They are injected again.
        var enforcedGone: [String] = []
        var searches = 0, searchHits = 0
        /// M10.4: near-duplicate memories left out of an injection block (`InjectionDedup`), summed over the period.
        var collapsed = 0
        /// Beside `coverage` (prompts with a memory), how often an injected memory was used (Leva 1).
        var precision = Precision()
        /// Item 2 phase 1, beside `precision`: how many of its candidates also had evidence.
        var evidence = Evidence()
        /// mb2: `evidence.evidenced` ÷ `precision.injected` (0 without an injection), beside the loose `precision.rate`.
        /// Optional: a report from before mb2 decodes.
        var evidenceRate: Double? = nil
    }
    /// Leva 1 precision (spec 2026-11-17 memory measurement baseline). Per memory id, not per prompt: `addUse` counts ids.
    /// `injected`: ids injected by prompt relevance (`injected` at `prompt`; pulls, start, rules not). `candidates`: those of
    /// them that can earn a use (`eligible`, logged since Leva 1). `used`: ids the next prompt counted (`used` events);
    /// `corrected`: ids a correction dropped; `unresolved`: the rest (no next prompt, a wrong/outdated flag, or still pending).
    /// `rate` = used ÷ candidates, nil without a candidate. `flags`: explicit `--useful` flags, outside the rate (they can
    /// name any injected memory, not only a prompt's). Each side is counted by its own event's time: an injection and its
    /// use on two sides of the period's edge fall apart (ponytail: one prompt per edge; pair by session if it matters).
    /// `def`: the definition's version (1: this one); a trend across two `def`s is not comparable.
    struct Precision: Codable, Sendable, Equatable {
        var def = 1
        var injected = 0, candidates = 0, used = 0, corrected = 0, unresolved = 0, flags = 0
        var rate: Double?
    }
    /// Use with evidence (spec 2026-11-17 memory useful evidence, phase 1: measured, no rule reads it), `def` 1.
    /// `candidates`: the v1 precision's. `evidenced`: of the ids a next prompt counted (v1 `used`), those its turn cited or
    /// `memory.get` read (`evidenced` of a prompt's `used`, each id once), so `evidenced ≤ used`; `rate` = evidenced ÷
    /// candidates, nil without a candidate. `byKind`: every evidence of the period by kind (cite|get|flag); `flag` names
    /// any injected memory, not a prompt's, so like the v1 `flags` it stays outside the rate.
    struct Evidence: Codable, Sendable, Equatable {
        var def = 1, candidates = 0, evidenced = 0
        var rate: Double?
        var byKind: [String: Int] = [:]
    }
    struct Maintenance: Codable, Sendable, Equatable {
        var createdBySource: [String: Int] = [:]
        var undone = 0, undonePct: Double?
        var merges = 0, supersedes = 0, retractionsDelivered = 0, consolidations = 0, archivedLowScore = 0
        /// Open "Parece uma correção sua" confirmations, and open asks (two memories that contradict each other).
        var pendingAsks = 0, openContradictions = 0
        var averageAgeDays: Double?, averageScore: Double?
        var curatorQueued = 0, curatorFailed = 0, curatorRuns = 0, curatorRunFailures = 0
        var lastCuratorRun: Date?
        /// ma4 2b: the period's failed runs by their reason's head (`reasonBucket`; empty: "unknown") and by provider.
        var curatorFailuresByReason: [String: Int] = [:], curatorFailuresByProvider: [String: Int] = [:]
    }
    struct Learning: Codable, Sendable, Equatable {
        var corrections = 0, repeatCorrections = 0
        var repeats: [Repeat] = []
    }
    struct Cost: Codable, Sendable, Equatable {
        var curatorTokensPerDay: [Day] = [], curatorUSDPerDay: [Day] = [], injectedTokensPerDay: [Day] = [], sessionTokensPerDay: [Day] = []
        var curatorTokens = 0, curatorUSD = 0.0, injectedTokens = 0
        var sessionInput = 0, sessionOutput = 0, sessionCacheRead = 0, sessionCacheCreation = 0
        var completedTasks = 0
        /// Session tokens (all four kinds) of the works completed in the period, per work; nil without one.
        var sessionTokensPerTask: Double?
        /// M10.1: the Shepherd's context per session (the last measure and the most), the highest first; numbers only.
        var pastorContext: [PastorContext] = []
    }
    struct PastorContext: Codable, Sendable, Equatable { var session: String; var current: Int; var max: Int }
    struct Week: Codable, Sendable, Equatable {
        var start: Date
        var tokensPerTask: Double?, searchesPerTask: Double?, coverage: Double?
        var repeatCorrections = 0, completedTasks = 0
        var precision: Double?
        /// `Evidence.rate` of the week.
        var evidence: Double?
    }
    struct Lifecycle: Codable, Sendable, Equatable {
        /// Effective tiers of the eligible active project records, and how many of them are contested now.
        var provisional = 0, earned = 0, longTerm = 0, contestedOpen = 0
        /// Counted from the period's events.
        var promotions = 0, demotions = 0, provisionalArchived = 0
        var flags = Flags(), verify = Verify()
        /// mb2 (optional: a report from before it decodes). `earnedBy`: the effective earned tiers by what gave them
        /// (`LifecycleEntry.earnedBy`; nil or `implicit`: implicit, another value: unknown). `byCohort`: each tier by when
        /// it began (`tierSince`; no entry: `createdAt`) against `LifecycleRules.evidenceRuleSince` (that instant: after).
        /// `provisionalExpiring`: `LifecycleRules.expiringSoon`.
        var earnedBy: EarnedBy? = nil
        var byCohort: Cohorts? = nil
        var provisionalExpiring: Int? = nil
        struct EarnedBy: Codable, Sendable, Equatable {
            var evidence = 0, implicit = 0, unknown = 0
            mutating func add(_ by: String?) {
                switch by { case "evidence": evidence += 1; case nil, "implicit": implicit += 1; default: unknown += 1 }
            }
        }
        struct Cohort: Codable, Sendable, Equatable {
            var before = 0, after = 0
            mutating func add(_ since: Date) { if since >= LifecycleRules.evidenceRuleSince { after += 1 } else { before += 1 } }
        }
        struct Cohorts: Codable, Sendable, Equatable { var provisional = Cohort(), earned = Cohort(), longTerm = Cohort() }
        struct Flags: Codable, Sendable, Equatable { var useful = 0, wrong = 0, outdated = 0 }
        struct Verify: Codable, Sendable, Equatable { var valid = 0, invalid = 0, deferred = 0 }
    }
    struct Trends: Codable, Sendable, Equatable { var current: Week; var previous: Week }
    /// PRD B3 req. 4: recurring pitfalls no check enforces yet (`MemoryRecord.isEnforceCandidate`, verified only), as they are now (not
    /// the period's). `top`: the 5 most repeated, `count` = hits; the whole list: `collie memory list --candidates`.
    /// One engine's deliveries in the period: `injected` events, their UTF-8 bytes, `noHit` events (it stayed silent) and
    /// the p50/p95 of `ms` (nearest rank; nil without a measured delivery).
    struct EngineCounters: Codable, Sendable, Equatable {
        var deliveries = 0, bytes = 0, silent = 0
        var p50: Double?, p95: Double?
    }
    struct Candidates: Codable, Sendable, Equatable { var count = 0; var top: [MemoryRef] = [] }
    /// One agent's memory use (spec 2026-11-17 cursor memory §6). `obedience`: of the Collie asks delivered to it, the
    /// share followed by a `memory_task` before the ask ended (nil without asks); the user's own typing is not seen.
    /// `useful`: its `--useful` flags (a hookless agent has no prompt to count a use by).
    struct AgentUsage: Codable, Sendable, Equatable {
        var sessions = 0, sessionsWithStart = 0, pulls = 0
        var pullsPerSession: Double?
        var asksDelivered = 0
        var obedience: Double?
        var useful = 0
        /// Its prompts' precision (a hookless agent has none: `candidates` 0, `rate` nil).
        var precision = Precision()
        var evidence = Evidence()
        /// mb1 (optional: a report from before it decodes; `compute` always sets them). `taskPulls`: its active searches
        /// (`searched`, a `memory_task` pull) from a loop task's terminal (`loopTask`), after the loop summoned it.
        /// `tasksWithPull`: of its loop tasks, the share with ≥ 1 such search (0 without one). ponytail: the window is the
        /// attempt's terminal, not "before the first commit" (the memory log sees no commit); a search after it counts too.
        var taskPulls: Int? = nil
        var tasksWithPull: Double? = nil
    }
    struct Report: Codable, Sendable, Equatable {
        var since: Date, until: Date
        /// The oldest event read (the log may be younger than the period: dead memories need 30 days of it).
        var logSince: Date?
        var caveat = MemoryObservability.caveat
        var usage = Usage(), maintenance = Maintenance(), learning = Learning(), cost = Cost(), lifecycle = Lifecycle()
        var trends: Trends
        var candidates = Candidates()
        /// Keyed by agent; events from before the agent was logged are in none.
        var byAgent: [String: AgentUsage] = [:]
        /// Keyed by `old` | `new` (`MemoryEvent.engine`; a line without the stamp is the old engine's).
        var byEngine: [String: EngineCounters] = [:]
        /// P1: the context layer's own numbers (`metrics/context.jsonl` and the `contextRotation` events); nil in a report
        /// from before it.
        var context: ContextMetrics.Stats? = nil
    }

    /// `since` — `7d`, `24h`, `2w` or an ISO 8601 date — as a date before `now`; nil when unreadable.
    static func since(_ s: String, now: Date) -> Date? {
        if let d = ISO8601DateFormatter().date(from: s) { return d }
        guard let unit = s.last, let n = Double(s.dropLast()), n >= 0 else { return nil }
        let secs: Double? = switch unit { case "h": 3_600; case "d": 86_400; case "w": 7 * 86_400; default: nil }
        return secs.map { now.addingTimeInterval(-n * $0) }
    }

    /// Events from at least 30 days before `now` (dead memories, repeats and the previous week look back further than the
    /// period); `records`: the active memories in scope; `openDigest`: the digest's open asks/confirmations;
    /// `verified`: `MemoryProvenance.isVerified` (a candidate must be the daemon's text).
    static func compute(events: [MemoryEvent], since: Date, now: Date, records: [MemoryRecord], verified: (MemoryRecord) -> Bool,
                        scores: [UUID: Double],
                        openDigest: [DigestEntry], curator: CuratorStatus?, lifecycle: [UUID: LifecycleEntry] = [:],
                        calendar: Calendar = .current) -> Report {
        let inPeriod = events.filter { $0.at >= since && $0.at <= now }
        let titles = Dictionary(records.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        var r = Report(since: since, until: now, logSince: events.map(\.at).min(),
                       trends: Trends(current: week(events, from: now.addingTimeInterval(-7 * 86_400), to: now),
                                      previous: week(events, from: now.addingTimeInterval(-14 * 86_400), to: now.addingTimeInterval(-7 * 86_400))))
        func series(_ type: MemoryEvent.Kind, _ value: (MemoryEvent) -> Double) -> [Day] {
            perDay(inPeriod.filter { $0.type == type }, from: since, to: now, calendar: calendar, value)
        }

        // usage
        let injected = inPeriod.filter { $0.type == .injected }
        r.usage.injectionsPerDay = series(.injected) { _ in 1 }
        let p = prompts(inPeriod)
        r.usage.prompts = p.all; r.usage.promptsWithMemory = p.with; r.usage.coverage = p.coverage
        var counts: [UUID: Int] = [:]
        for e in injected where e.where != "retraction" { for id in e.ids ?? [] { counts[id, default: 0] += 1 } }
        r.usage.top = counts.sorted { ($0.value, $0.key.uuidString) > ($1.value, $1.key.uuidString) }.prefix(topMax)
            .map { MemoryRef(id: $0.key, title: titles[$0.key], count: $0.value) }
        let deadCut = now.addingTimeInterval(-Double(deadAfterDays) * 86_400)
        let recent = Set(events.filter { $0.type == .injected && $0.at >= deadCut && $0.where != "retraction" }.flatMap { $0.ids ?? [] })
        r.usage.enforced = records.filter { $0.enforcedBy != nil }.count
        let old = records.filter { $0.createdAt <= deadCut && $0.enforcedBy == nil }
        let dead = old.filter { !recent.contains($0.id) }.sorted { $0.updatedAt < $1.updatedAt }
        r.usage.dead = dead.map { MemoryRef(id: $0.id, title: $0.title, count: 0) }
        r.usage.deadShare = old.isEmpty ? nil : Double(dead.count) / Double(old.count)
        let searched = inPeriod.filter { $0.type == .searched }
        r.usage.searches = searched.count; r.usage.searchHits = searched.reduce(0) { $0 + ($1.hits ?? 0) }
        r.usage.collapsed = injected.reduce(0) { $0 + ($1.collapsed?.count ?? 0) }
        r.usage.precision = precision(inPeriod)
        // the path again through `shownPath`: an older log line may carry a raw one
        r.usage.enforcedGone = inPeriod.filter { $0.type == .enforced && $0.mode == "gone" }.sorted { $0.at > $1.at }.map {
            tr("checagem sumiu (\(MapDrift.shownPath($0.reason))): \($0.ids?.first.map { String($0.uuidString.prefix(8)).lowercased() } ?? "?") voltou à injeção",
               "check gone (\(MapDrift.shownPath($0.reason))): \($0.ids?.first.map { String($0.uuidString.prefix(8)).lowercased() } ?? "?") is back in injection")
        }
        let cands = records.filter { $0.isEnforceCandidate(verified: verified($0)) }.sorted { ($0.hits ?? 0, $0.updatedAt) > ($1.hits ?? 0, $1.updatedAt) }
        r.candidates = Candidates(count: cands.count, top: cands.prefix(candidatesTop).map { MemoryRef(id: $0.id, title: $0.title, count: $0.hits ?? 0) })
        r.usage.evidence = evidence(inPeriod)
        r.usage.evidenceRate = rate(r.usage.evidence.evidenced, of: r.usage.precision.injected)

        // maintenance
        var m = Maintenance()
        for e in inPeriod where e.type == .created { m.createdBySource[e.source ?? "user", default: 0] += 1 }
        let changes = inPeriod.filter { [.created, .merged, .superseded, .archived, .retracted].contains($0.type) }.count
        m.undone = inPeriod.filter { $0.type == .undone }.count
        m.undonePct = changes == 0 ? nil : Double(m.undone) / Double(changes)
        m.merges = inPeriod.filter { $0.type == .merged }.count
        m.supersedes = inPeriod.filter { $0.type == .superseded }.count
        m.retractionsDelivered = injected.filter { $0.where == "retraction" }.reduce(0) { $0 + ($1.ids?.count ?? 0) }
        let allRuns = inPeriod.filter { $0.type == .curatorRun }
        let runs = allRuns.filter { $0.test != true }   // ma4 2d: "Testar" calls are not runs
        m.consolidations = runs.filter { $0.job == CuratorJobKind.consolidate.rawValue && $0.ok == true }.count
        m.archivedLowScore = inPeriod.filter { $0.type == .archived && $0.source == "consolidation" }.count
        m.pendingAsks = openDigest.filter { $0.action == "confirmar" && !$0.resolved && !$0.undone }.count
        m.openContradictions = openDigest.filter { $0.action == "ask" && !$0.resolved && !$0.undone }.count
        if !records.isEmpty {
            m.averageAgeDays = records.reduce(0) { $0 + max(0, now.timeIntervalSince($1.createdAt)) / 86_400 } / Double(records.count)
            m.averageScore = records.reduce(0) { $0 + (scores[$1.id] ?? 1) } / Double(records.count)
        }
        m.curatorQueued = curator?.queued ?? 0; m.curatorFailed = curator?.failed ?? 0
        let failures = runs.filter { $0.ok != true }
        m.curatorRuns = runs.count; m.curatorRunFailures = failures.count
        for e in failures {
            m.curatorFailuresByReason[reasonBucket(e.reason), default: 0] += 1
            m.curatorFailuresByProvider[e.provider ?? "unknown", default: 0] += 1
        }
        m.lastCuratorRun = events.filter { $0.type == .curatorRun }.map(\.at).max()
        r.maintenance = m

        // lifecycle
        var lc = Lifecycle(), by = Lifecycle.EarnedBy(), co = Lifecycle.Cohorts(), expiring = 0
        for r in records where LifecycleRules.eligible(r) {
            guard let e = lifecycle[r.id] else { lc.provisional += 1; co.provisional.add(r.createdAt); continue }   // no entry yet: provisional
            switch LifecycleRules.tier(for: e, now: now) {
            case .provisional:
                lc.provisional += 1; co.provisional.add(e.tierSince)
                if LifecycleRules.expiringSoon(r, e, now: now) { expiring += 1 }
            case .earned:   // stored provisional but earned by `tier`: by evidence (ma3), as the next pass writes it
                lc.earned += 1; co.earned.add(e.tierSince); by.add(e.tier == .provisional ? "evidence" : e.earnedBy)
            case .longTerm: lc.longTerm += 1; co.longTerm.add(e.tierSince)
            }
            if e.contestedNow { lc.contestedOpen += 1 }
        }
        lc.earnedBy = by; lc.byCohort = co; lc.provisionalExpiring = expiring
        for e in inPeriod {
            switch e.type {
            case .promoted: lc.promotions += 1
            case .demoted: lc.demotions += 1
            case .archivedUnused: lc.provisionalArchived += 1
            case .flagged:
                switch e.verdict { case "useful": lc.flags.useful += 1; case "wrong": lc.flags.wrong += 1; case "outdated": lc.flags.outdated += 1; default: break }
            case .verified:
                switch e.verdict { case "valid": lc.verify.valid += 1; case "invalid": lc.verify.invalid += 1; case "deferred": lc.verify.deferred += 1; default: break }
            default: break
            }
        }
        r.lifecycle = lc

        // learning
        let fix = repeats(events, from: since, to: now)
        r.learning.corrections = fix.corrections; r.learning.repeatCorrections = fix.list.reduce(0) { $0 + $1.repeats }
        r.learning.repeats = fix.list

        // cost
        var c = Cost()
        c.curatorTokensPerDay = series(.curatorRun) { Double(($0.inputTokens ?? 0) + ($0.outputTokens ?? 0)) }
        c.curatorUSDPerDay = series(.curatorRun) { $0.costUSD ?? 0 }
        c.injectedTokensPerDay = series(.injected) { Double($0.tokens ?? 0) }
        c.sessionTokensPerDay = series(.sessionUsage) { Double(sessionTokens($0)) }
        c.curatorTokens = allRuns.reduce(0) { $0 + ($1.inputTokens ?? 0) + ($1.outputTokens ?? 0) }
        c.curatorUSD = allRuns.reduce(0) { $0 + ($1.costUSD ?? 0) }
        c.injectedTokens = injected.reduce(0) { $0 + ($1.tokens ?? 0) }
        for e in inPeriod where e.type == .sessionUsage {
            c.sessionInput += e.inputTokens ?? 0; c.sessionOutput += e.outputTokens ?? 0
            c.sessionCacheRead += e.cacheRead ?? 0; c.sessionCacheCreation += e.cacheCreation ?? 0
        }
        r.byAgent = agents(inPeriod, now: now)
        r.byEngine = engines(inPeriod)
        let t = tasks(events, from: since, to: now)
        c.completedTasks = t.count; c.sessionTokensPerTask = t.perTask
        c.pastorContext = pastorContext(inPeriod)
        r.cost = c
        return r
    }

    /// M10.1: per session, the last `pastorContext` measure and the most; at most `topMax` sessions, the highest first.
    static func pastorContext(_ es: [MemoryEvent]) -> [PastorContext] {
        var out: [String: PastorContext] = [:]
        for e in es.sorted(by: { $0.at < $1.at }) where e.type == .pastorContext {
            guard let s = e.session, let n = e.tokens else { continue }
            out[s] = PastorContext(session: s, current: n, max: Swift.max(n, out[s]?.max ?? 0))
        }
        return out.values.sorted { ($0.max, $0.session) > ($1.max, $1.session) }.prefix(topMax).map { $0 }
    }

    static func sessionTokens(_ e: MemoryEvent) -> Int {
        (e.inputTokens ?? 0) + (e.outputTokens ?? 0) + (e.cacheRead ?? 0) + (e.cacheCreation ?? 0)
    }

    private static func engines(_ es: [MemoryEvent]) -> [String: EngineCounters] {
        var out: [String: EngineCounters] = [:], times: [String: [Double]] = [:]
        for e in es where e.type == .injected || e.type == .noHit {
            let k = e.engine ?? "old"
            if e.type == .noHit { out[k, default: .init()].silent += 1; continue }
            out[k, default: .init()].deliveries += 1
            out[k, default: .init()].bytes += e.bytes ?? 0
            if let ms = e.ms { times[k, default: []].append(ms) }
        }
        for (k, xs) in times {
            let s = xs.sorted()
            func rank(_ q: Double) -> Double { s[max(0, Int((q * Double(s.count)).rounded(.up)) - 1)] }
            out[k]?.p50 = rank(0.5); out[k]?.p95 = rank(0.95)
        }
        return out
    }

    private static func agents(_ es: [MemoryEvent], now: Date) -> [String: AgentUsage] {
        var out: [String: AgentUsage] = [:]
        var loopAt: [UUID: Date] = [:]   // mb1: each loop task's terminal, from its first summon
        for e in es where e.type == .loopTask { if let t = e.terminal, loopAt[t].map({ e.at < $0 }) ?? true { loopAt[t] = e.at } }
        for (agent, xs) in Dictionary(grouping: es.filter { $0.agent != nil }, by: { $0.agent! }) {
            func key(_ e: MemoryEvent) -> String? { e.session ?? e.terminal?.uuidString }
            var u = AgentUsage()
            u.sessions = Set(xs.compactMap { [.injected, .noHit, .searched].contains($0.type) ? key($0) : nil }).count
            u.sessionsWithStart = Set(xs.filter { $0.type == .injected && ["start", "compact", "focus"].contains($0.where ?? "") }.compactMap(key)).count
            let pulls = xs.filter { [.injected, .noHit].contains($0.type) && $0.where == "pull" }
            u.pulls = pulls.count
            u.pullsPerSession = u.sessions == 0 ? nil : Double(u.pulls) / Double(u.sessions)
            let delivered = xs.filter { $0.type == .askDelivered }
            u.asksDelivered = delivered.count
            if !delivered.isEmpty {
                // P5: one pass to index the ends and the pulls (it was delivered × events: the 30 s `memory stats`)
                var doneAt: [UUID?: Date] = [:]
                for e in xs where e.type == .askDone && doneAt[e.ask] == nil { doneAt[e.ask] = e.at }
                let pullsAt = Dictionary(grouping: pulls, by: \.terminal).mapValues { $0.map(\.at).sorted() }
                let obeyed = delivered.filter { d in
                    let end = doneAt[d.ask] ?? now
                    guard let ts = pullsAt[d.terminal] else { return false }
                    var lo = 0, hi = ts.count   // the first pull at or after the delivery
                    while lo < hi { let mid = (lo + hi) / 2; if ts[mid] < d.at { lo = mid + 1 } else { hi = mid } }
                    return lo < ts.count && ts[lo] <= end
                }
                u.obedience = Double(obeyed.count) / Double(delivered.count)
            }
            u.useful = xs.filter { $0.type == .flagged && $0.verdict == "useful" }.count
            u.precision = precision(xs)
            u.evidence = evidence(xs)
            let tasks = Set(xs.compactMap(\.terminal)).filter { loopAt[$0] != nil }
            let taskPulls = xs.filter { e in
                guard let t = e.terminal, let at = loopAt[t], e.at >= at else { return false }
                return e.type == .searched || ([.injected, .noHit].contains(e.type) && e.where == "pull")
            }
            u.taskPulls = taskPulls.count
            u.tasksWithPull = rate(Set(taskPulls.compactMap(\.terminal)).count, of: tasks.count)
            out[agent] = u
        }
        return out
    }

    static func precision(_ es: [MemoryEvent]) -> Precision {
        var p = Precision()
        for e in es {
            switch e.type {
            case .injected where e.where == "prompt": p.injected += e.ids?.count ?? 0; p.candidates += e.eligible ?? 0
            case .used where e.where != nil: break   // a `get`/`flag` use (item 2): not a prompt's
            case .used where e.reason == "correction": p.corrected += e.hits ?? 0
            case .used: p.used += e.ids?.count ?? 0
            case .flagged where e.verdict == "useful": p.flags += 1
            default: break
            }
        }
        p.unresolved = max(0, p.candidates - p.used - p.corrected)
        p.rate = p.candidates == 0 ? nil : Double(p.used) / Double(p.candidates)
        return p
    }

    /// `n` ÷ `of`; 0 when `of` is 0.
    static func rate(_ n: Int, of: Int) -> Double { of == 0 ? 0 : Double(n) / Double(of) }

    static func evidence(_ es: [MemoryEvent]) -> Evidence {
        var e = Evidence(candidates: precision(es).candidates)
        for x in es where x.type == .used {
            for k in x.evidence ?? [] { e.byKind[k, default: 0] += 1 }
            if x.where == nil, x.reason == nil { e.evidenced += Set(x.evidenced ?? []).count }   // an id cited and read: once
        }
        e.rate = e.candidates == 0 ? nil : Double(e.evidenced) / Double(e.candidates)
        return e
    }

    /// A prompt is a `noHit` or an `injected` at `prompt` (pushed rules are `rule`: not a prompt of their own).
    private static func prompts(_ es: [MemoryEvent]) -> (all: Int, with: Int, coverage: Double?) {
        let with = es.filter { $0.type == .injected && $0.where == "prompt" }.count
        let all = with + es.filter { $0.type == .noHit && $0.where != "pull" }.count   // a `memory.task` pull is not a prompt
        return (all, with, all == 0 ? nil : Double(with) / Double(all))
    }

    /// Works completed (closed, not by a removal) in [from, to], and their session tokens per work (usage logged any time).
    private static func tasks(_ events: [MemoryEvent], from: Date, to: Date) -> (count: Int, perTask: Double?) {
        let done = Set(events.filter { $0.type == .workClosed && $0.at >= from && $0.at <= to && $0.reason != "removed" }.compactMap(\.work))
        guard !done.isEmpty else { return (0, nil) }
        let tokens = events.filter { $0.type == .sessionUsage && $0.work.map(done.contains) == true }.reduce(0) { $0 + sessionTokens($1) }
        return (done.count, Double(tokens) / Double(done.count))
    }

    /// Corrections in [from, to] by subject (scoped by lot/project: the same words in two projects are two subjects); a
    /// repeat is one that came ≤ 14 days after an earlier correction of its subject (looked up in all `events`).
    private static func repeats(_ events: [MemoryEvent], from: Date, to: Date) -> (corrections: Int, list: [Repeat]) {
        func key(_ e: MemoryEvent) -> String? {
            e.subject.map { "\(e.lot?.uuidString ?? "")|\(e.project ?? "")|\($0)" }
        }
        let all = events.filter { $0.type == .correction }.sorted { $0.at < $1.at }
        var last: [String: Date] = [:], out: [String: Repeat] = [:], order: [String] = [], n = 0
        for e in all {
            guard let k = key(e) else { continue }
            defer { last[k] = e.at }
            guard e.at >= from, e.at <= to else { continue }
            n += 1
            let again = last[k].map { e.at.timeIntervalSince($0) <= Double(repeatWithinDays) * 86_400 } ?? false
            if out[k] == nil { order.append(k) }
            var r = out[k] ?? Repeat(subject: e.subject ?? "", corrections: 0, repeats: 0, last: e.at, memory: nil)
            r.corrections += 1; r.repeats += again ? 1 : 0; r.last = e.at; r.memory = e.ids?.first ?? r.memory
            out[k] = r
        }
        return (n, order.compactMap { out[$0] }.filter { $0.repeats > 0 }.sorted { ($0.repeats, $0.last) > ($1.repeats, $1.last) })
    }

    private static func week(_ events: [MemoryEvent], from: Date, to: Date) -> Week {
        let w = events.filter { $0.at >= from && $0.at < to }
        let t = tasks(events, from: from, to: to.addingTimeInterval(-0.001))
        let searches = w.filter { $0.type == .searched }.count
        return Week(start: from, tokensPerTask: t.perTask, searchesPerTask: t.count == 0 ? nil : Double(searches) / Double(t.count),
                    coverage: prompts(w).coverage, repeatCorrections: repeats(events, from: from, to: to.addingTimeInterval(-0.001)).list.reduce(0) { $0 + $1.repeats },
                    completedTasks: t.count, precision: precision(w).rate, evidence: evidence(w).rate)
    }

    /// One value per local day from `from` to `to` (days without events: 0).
    private static func perDay(_ es: [MemoryEvent], from: Date, to: Date, calendar: Calendar, _ value: (MemoryEvent) -> Double) -> [Day] {
        var sums: [String: Double] = [:]
        for e in es { sums[MemoryEventLog.day(e.at, calendar: calendar), default: 0] += value(e) }
        var out: [Day] = [], d = calendar.startOfDay(for: from)
        while d <= to, out.count < 400 {
            let k = MemoryEventLog.day(d, calendar: calendar)
            out.append(Day(day: k, value: sums[k] ?? 0))
            guard let next = calendar.date(byAdding: .day, value: 1, to: d) else { break }
            d = next
        }
        return out
    }
}

/// mb2: `collie memory stats` without `--json`: usage, the loose and the strict rate, tiers, earned by and the ma3 cohorts.
/// The JSON keeps its names; only this text labels `precision.rate` loose.
public enum MemoryStatsText {
    /// The report `memory.stats` returned as lines; nil when it is not one (the CLI then prints the JSON).
    public static func text(_ v: JSONValue) -> String? {
        let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601
        guard let data = try? JSONEncoder().encode(v), let r = try? d.decode(MemoryObservability.Report.self, from: data) else { return nil }
        return text(r)
    }

    static func text(_ r: MemoryObservability.Report) -> String {
        func pct(_ x: Double?) -> String { x.map { String(format: "%.1f%%", $0 * 100) } ?? "–" }
        let u = r.usage, p = u.precision, lc = r.lifecycle, by = lc.earnedBy ?? .init(), co = lc.byCohort ?? .init()
        let since = LifecycleRules.dayFormatter.string(from: LifecycleRules.evidenceRuleSince)
        func cohort(_ c: MemoryObservability.Lifecycle.Cohort) -> String { "\(c.before)/\(c.after)" }
        return ([
            tr("Cobertura: \(pct(u.coverage)) dos prompts com memória (\(u.promptsWithMemory) de \(u.prompts))",
               "Coverage: \(pct(u.coverage)) of prompts with memory (\(u.promptsWithMemory) of \(u.prompts))"),
            tr("Precisão (frouxo): \(pct(p.rate)) das injetadas contadas como usadas (\(p.used) de \(p.candidates))",
               "Precision (loose): \(pct(p.rate)) of injected counted as used (\(p.used) of \(p.candidates))"),
            tr("Uso com evidência: \(pct(u.evidenceRate ?? 0)) das injeções (\(u.evidence.evidenced) de \(p.injected))",
               "Use with evidence: \(pct(u.evidenceRate ?? 0)) of injections (\(u.evidence.evidenced) of \(p.injected))"),
            tr("Níveis: provisória \(lc.provisional) · earned \(lc.earned) · longTerm \(lc.longTerm) · contestadas \(lc.contestedOpen)",
               "Tiers: provisional \(lc.provisional) · earned \(lc.earned) · longTerm \(lc.longTerm) · contested \(lc.contestedOpen)"),
            tr("earned por: evidência \(by.evidence) · implícito \(by.implicit) · desconhecido \(by.unknown)",
               "earned by: evidence \(by.evidence) · implicit \(by.implicit) · unknown \(by.unknown)"),
            tr("Coorte antes/depois de \(since): provisória \(cohort(co.provisional)) · earned \(cohort(co.earned)) · longTerm \(cohort(co.longTerm))",
               "Cohort before/after \(since): provisional \(cohort(co.provisional)) · earned \(cohort(co.earned)) · longTerm \(cohort(co.longTerm))"),
            tr("Provisórias vencendo em 7 dias sem evidência: \(lc.provisionalExpiring ?? 0)",
               "Provisional expiring within 7 days with no evidence: \(lc.provisionalExpiring ?? 0)"),
        ] + r.byEngine.sorted { $0.key < $1.key }.map { k, c in
            func ms(_ x: Double?) -> String { x.map { String(format: "%.0f ms", $0) } ?? "–" }
            return tr("Motor \(k): \(c.deliveries) entregas · \(c.bytes) bytes · \(c.silent) em silêncio · p50 \(ms(c.p50)) · p95 \(ms(c.p95))",
                      "Engine \(k): \(c.deliveries) deliveries · \(c.bytes) bytes · \(c.silent) silent · p50 \(ms(c.p50)) · p95 \(ms(c.p95))")
        } + (r.context.map { c in
            let rot = c.rotations.values.reduce(0, +)
            return [tr("Contexto: \(c.wraps) saídas embrulhadas, \(c.readBack) lidas de volta em 10 min, \(c.budgetDrops) cortes do orçamento, \(rot) rotações",
                       "Context: \(c.wraps) outputs wrapped, \(c.readBack) read back within 10 min, \(c.budgetDrops) budget cuts, \(rot) rotations")]
        } ?? []) + [r.caveat]).joined(separator: "\n") + "\n"
    }
}

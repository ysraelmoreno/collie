import Foundation
import Yams
import CollieCore
import CollieProtocol

enum FabYAML: YAMLReading {
    static var noun: (pt: String, en: String) { ("fluxo", "flow") }

    private static let commonKeys: Set<String> = ["needs", "on"]
    private static let allowed: [String: Set<String>] = [
        "source": ["source", "triage"],
        "task": ["agent", "spec", "scope", "check", "produces", "delegate", "verify"],
        "expand": ["expand", "delegate", "verify"],
        "decide": ["check", "criterion", "judge"],
        "review": ["review"],
        "human": ["human"],
        "land": ["land", "mode"],
    ]
    private static let known: Set<String> = commonKeys.union(allowed.values.reduce(into: Set<String>()) { $0.formUnion($1) })

    static func parse(_ text: String) throws(ProtocolError) -> FabDoc {
        guard text.utf8.count <= FabFormat.maxBytes else {
            throw ProtocolError(code: .invalidArgs, message: tr("fluxo: arquivo grande demais (máximo \(FabFormat.maxBytes / 1024) KiB)",
                                                                "flow: file too large (max \(FabFormat.maxBytes / 1024) KiB)"))
        }
        var s = text.replacingOccurrences(of: "\r\n", with: "\n")
        if s.unicodeScalars.first == "\u{FEFF}" { s.unicodeScalars.removeFirst() }
        try scan(s)
        let root: Node?
        do { root = try Yams.compose(yaml: s) } catch { throw syntax(error) }
        guard let root else { throw bad(1, tr("documento vazio", "empty document")) }
        return try document(root)
    }

    private static func document(_ root: Node) throws(ProtocolError) -> FabDoc {
        var doc = FabDoc(name: ""), named = false
        for (key, at, value) in try pairs(root) {
            switch key {
            case "name": if !absent(value) { doc.name = try text(value); named = true }
            case "mode":
                guard try text(value) == "continuous" else { throw bad(value, tr("'mode' só aceita continuous", "'mode' only accepts continuous")) }
            case "budget": doc.budget = try budget(value)
            case "gate": if !absent(value) { doc.gate = try text(value) }
            case "max-terminals": doc.maxTerminals = try optionalCount(value)
            case "lanes": for l in try pairs(value) { doc.lanes.append(try lane(l.key, l.value)) }
            case "steps":
                let entries = try pairs(value)
                guard entries.count <= FabFormat.maxSteps else {
                    throw bad(value, tr("passos demais (máximo \(FabFormat.maxSteps))", "too many steps (max \(FabFormat.maxSteps))"))
                }
                for st in entries { doc.steps.append(try step(st.key, st.at, st.value)) }
            default: throw unknown(key, at)
            }
        }
        guard named else { throw bad(root, tr("falta 'name'", "missing 'name'")) }
        return doc
    }

    private static func integer(_ n: Node) throws(ProtocolError) -> Int {
        guard let s = n.scalar, s.style == .plain, s.string.wholeMatch(of: /-?[0-9]+/) != nil, let v = Int(s.string) else {
            throw bad(n, tr("esperava um número inteiro", "expected a whole number"))
        }
        return v
    }

    private static func count(_ n: Node) throws(ProtocolError) -> Int {
        let v = try integer(n)
        guard v >= 1 else { throw bad(n, tr("precisa ser 1 ou mais", "must be 1 or more")) }
        return v
    }

    private static func limit(_ n: Node, star: Bool = false) throws(ProtocolError) -> FabLimit {
        if absent(n) { return .unlimited }
        if let s = n.scalar {
            if s.string == "unlimited" { return .unlimited }
            if star, s.string == "*" { return .unlimited }
        }
        return .count(try count(n))
    }

    private static func optionalCount(_ n: Node) throws(ProtocolError) -> Int? {
        if case .count(let v) = try limit(n) { return v }
        return nil
    }

    private static func strings(_ n: Node) throws(ProtocolError) -> [String] {
        if absent(n) { return [] }
        if n.sequence != nil {
            var out: [String] = []
            for item in try items(n) { out.append(try text(item)) }
            return out
        }
        return try text(n).split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func optionalText(_ n: Node) throws(ProtocolError) -> String? {
        if absent(n) { return nil }
        return try text(n)
    }

    private static func field(_ f: [String: Node], _ key: String) throws(ProtocolError) -> String? {
        guard let n = f[key] else { return nil }
        return try optionalText(n)
    }

    private static func list(_ f: [String: Node], _ key: String) throws(ProtocolError) -> [String] {
        guard let n = f[key] else { return [] }
        return try strings(n)
    }

    private static func delegateField(_ f: [String: Node]) throws(ProtocolError) -> FabDelegate? {
        guard let n = f["delegate"] else { return nil }
        return try delegate(n)
    }

    private static func budget(_ node: Node) throws(ProtocolError) -> FabBudget {
        if absent(node) { return FabBudget() }
        if let s = node.scalar {
            guard s.string == "unlimited" else {
                throw bad(node, tr("esperava unlimited ou {attempts, tokens, minutes, daily}", "expected unlimited or {attempts, tokens, minutes, daily}"))
            }
            return FabBudget()
        }
        var b = FabBudget()
        for (key, at, value) in try pairs(node) {
            switch key {
            case "attempts": b.attempts = try optionalCount(value)
            case "tokens": b.tokens = try optionalText(value)
            case "minutes": b.minutes = try optionalCount(value)
            case "daily": b.daily = try optionalText(value)
            default: throw unknown(key, at)
            }
        }
        return b
    }

    private static func lane(_ id: String, _ node: Node) throws(ProtocolError) -> FabLane {
        var l = FabLane(id: id)
        for (key, at, value) in try pairs(node) {
            switch key {
            case "herd": l.herd = try text(value)
            case "wip": l.wip = try integer(value)
            case "steps": l.steps = try strings(value)
            case "status":
                for (k, a, v) in try pairs(value) {
                    switch k {
                    case "enter": l.enter = try optionalText(v)
                    case "done": l.done = try optionalText(v)
                    case "fail": l.fail = try optionalText(v)
                    default: throw unknown(k, a)
                    }
                }
            default: throw unknown(key, at)
            }
        }
        return l
    }

    private static func step(_ id: String, _ at: Node, _ node: Node) throws(ProtocolError) -> FabStep {
        var f: [String: Node] = [:]
        for (key, keyNode, value) in try pairs(node) {
            guard known.contains(key) else { throw unknown(key, keyNode) }
            f[key] = value
        }
        var kinds: [String] = []
        if f["source"] != nil { kinds.append("source") }
        if f["expand"] != nil { kinds.append("expand") }
        if f["review"] != nil { kinds.append("review") }
        if f["human"] != nil { kinds.append("human") }
        if let l = f["land"], try bool(l) { kinds.append("land") }
        if f["agent"] != nil || f["spec"] != nil { kinds.append("task") }
        else if f["check"] != nil || f["criterion"] != nil { kinds.append("decide") }
        let name = String(id.prefix(40))
        guard kinds.count == 1, let type = kinds.first else {
            throw bad(at, kinds.isEmpty ? tr("'\(name)': sem tipo de passo", "'\(name)': no step type")
                                        : tr("'\(name)': mais de um tipo (\(kinds.joined(separator: ", ")))",
                                             "'\(name)': more than one type (\(kinds.joined(separator: ", ")))"))
        }
        let ok = commonKeys.union(allowed[type] ?? [])
        for (key, keyNode, _) in try pairs(node) where !ok.contains(key) {
            throw bad(keyNode, tr("'\(key.prefix(40))' não vale em passo do tipo \(type)", "'\(key.prefix(40))' does not apply to a \(type) step"))
        }
        let kind: FabStepKind
        switch type {
        case "source": kind = try source(f["source"]!, triage: f["triage"])
        case "task":
            kind = .task(agent: try field(f, "agent") ?? "", spec: try field(f, "spec") ?? "",
                         scope: try list(f, "scope"), check: try field(f, "check"),
                         produces: try field(f, "produces"), delegate: try delegateField(f))
        case "expand": kind = try expand(f["expand"]!, delegate: try delegateField(f))
        case "decide":
            kind = .decide(check: try field(f, "check"), criterion: try field(f, "criterion"), judge: try field(f, "judge"))
        case "review": kind = try review(f["review"]!)
        case "human":
            guard try text(f["human"]!) == "allow" else { throw bad(f["human"]!, tr("esperava human: allow", "expected human: allow")) }
            kind = .human
        default: kind = .land(try landMode(f["mode"]))
        }
        var fail: FabFail?
        if let on = f["on"] { fail = try onClause(on) }
        var verify: FabVerify?
        if let v = f["verify"] { verify = try verifyClause(v) }
        return FabStep(id: id, needs: try list(f, "needs"), kind: kind, onFail: fail, verify: verify, line: at.mark?.line ?? 0)
    }

    private static func verifyClause(_ node: Node) throws(ProtocolError) -> FabVerify? {
        if absent(node) { return nil }
        var v = FabVerify()
        for (key, at, value) in try pairs(node) {
            switch key {
            case "check": v.check = try optionalText(value)
            case "judge": v.judge = try optionalText(value)
            case "spec": v.spec = try optionalText(value)
            default: throw unknown(key, at)
            }
        }
        return v
    }

    private static func landMode(_ node: Node?) throws(ProtocolError) -> FabLandMode {
        guard let node, !absent(node) else { return .merge }
        guard let m = FabLandMode(rawValue: try text(node)) else {
            throw bad(node, tr("'mode' do land só aceita merge ou pr", "land 'mode' only accepts merge or pr"))
        }
        return m
    }

    private static func delegate(_ node: Node) throws(ProtocolError) -> FabDelegate? {
        if absent(node) { return nil }
        var d = FabDelegate()
        for (key, at, value) in try pairs(node) {
            switch key {
            case "workers": d.workers = try limit(value, star: true)
            case "agents": d.agents = try strings(value)
            default: throw unknown(key, at)
            }
        }
        return d
    }

    private static func source(_ node: Node, triage: Node?) throws(ProtocolError) -> FabStepKind {
        var spec = FabSourceSpec(provider: "")
        for (key, at, value) in try pairs(node) {
            switch key {
            case "provider": spec.provider = try text(value)
            case "server": spec.server = try optionalText(value)
            case "discover": spec.discover = try optionalText(value)
            case "query": spec.query = try optionalText(value) ?? ""
            case "poll": spec.poll = try optionalCount(value)
            case "repo": spec.repo = try optionalText(value)
            case "folder": spec.folder = try optionalText(value)
            case "command": spec.command = try optionalText(value)
            case "list": spec.commands.list = try optionalText(value)
            case "claim":
                if value.mapping != nil { spec.claimLabels = try labelEdit(value) } else { spec.commands.claim = try optionalText(value) }
            case "report": spec.commands.report = try optionalText(value)
            case "close": spec.commands.close = try optionalText(value)
            case "tools": spec.tools = try ops(value)
            case "accept":
                for (k, a, v) in try pairs(value) {
                    switch k {
                    case "authors": spec.authors = try strings(v)
                    case "unverified": spec.unverified = try bool(v)
                    default: throw unknown(k, a)
                    }
                }
            default: throw unknown(key, at)
            }
        }
        if let triage, !absent(triage) { spec.triage = try self.triage(triage) }
        return .source(spec)
    }

    private static func labelEdit(_ node: Node) throws(ProtocolError) -> FabLabelEdit {
        var e = FabLabelEdit()
        for (key, at, value) in try pairs(node) {
            switch key {
            case "add": e.add = try strings(value)
            case "remove": e.remove = try strings(value)
            default: throw unknown(key, at)
            }
        }
        return e
    }

    private static func triage(_ node: Node) throws(ProtocolError) -> FabTriage {
        var t = FabTriage()
        for (key, at, value) in try pairs(node) {
            switch key {
            case "agent": t.agent = try optionalText(value) ?? ""
            case "spec": t.spec = try optionalText(value) ?? ""
            case "may":
                if absent(value) { continue }
                for (k, a, v) in try pairs(value) {
                    switch k {
                    case "labels": t.may.labels = try strings(v)
                    case "lanes": t.may.lanes = try strings(v)
                    default: throw unknown(k, a)
                    }
                }
            default: throw unknown(key, at)
            }
        }
        return t
    }

    private static func ops(_ node: Node) throws(ProtocolError) -> FabSourceOps {
        var o = FabSourceOps()
        if absent(node) { return o }
        for (key, at, value) in try pairs(node) {
            switch key {
            case "list": o.list = try optionalText(value)
            case "claim": o.claim = try optionalText(value)
            case "report": o.report = try optionalText(value)
            case "close": o.close = try optionalText(value)
            default: throw unknown(key, at)
            }
        }
        return o
    }

    private static func expand(_ node: Node, delegate: FabDelegate?) throws(ProtocolError) -> FabStepKind {
        var from = "", agent = "", max = FabLimit.unlimited
        for (key, at, value) in try pairs(node) {
            switch key {
            case "from": from = try text(value)
            case "agent": agent = try text(value)
            case "max": max = try limit(value)
            default: throw unknown(key, at)
            }
        }
        return .expand(from: from, agent: agent, max: max, delegate: delegate)
    }

    private static func review(_ node: Node) throws(ProtocolError) -> FabStepKind {
        var persona = "", rounds = 3, until = "no-major"
        for (key, at, value) in try pairs(node) {
            switch key {
            case "persona": persona = try text(value)
            case "rounds": rounds = try count(value)
            case "until": until = try text(value)
            default: throw unknown(key, at)
            }
        }
        return .review(persona: persona, rounds: rounds, until: until)
    }

    private static func onClause(_ node: Node) throws(ProtocolError) -> FabFail? {
        var result: FabFail?
        for (key, at, value) in try pairs(node) {
            guard key == "fail" else { throw unknown(key, at) }
            if let s = value.scalar {
                guard s.string == "human" else {
                    throw bad(value, tr("esperava human ou {goto, max, then}", "expected human or {goto, max, then}"))
                }
                continue
            }
            let entries = try pairs(value)
            if entries.contains(where: { $0.key == "dev" || $0.key == "env" }) {
                var fail = FabFail(goto: "")
                for (k, a, v) in entries {
                    switch k {
                    case "dev": try devRoute(v, into: &fail)
                    case "env": fail.env = try retryClause(v)
                    default: throw unknown(k, a)
                    }
                }
                result = fail
                continue
            }
            var fail = FabFail(goto: "")
            try devRoute(value, into: &fail)
            result = fail
        }
        return result
    }

    private static func thenValue(_ v: Node) throws(ProtocolError) -> FabThen {
        guard let then = FabThen(rawValue: try text(v)) else { throw bad(v, tr("then: human, defer ou stop", "then: human, defer or stop")) }
        return then
    }

    private static func devRoute(_ node: Node, into fail: inout FabFail) throws(ProtocolError) {
        var hasGoto = false
        for (k, a, v) in try pairs(node) {
            switch k {
            case "goto": fail.goto = try text(v); hasGoto = true
            case "max": fail.max = try limit(v)
            case "then": fail.then = try thenValue(v)
            case "reset": fail.reset = try bool(v)
            case "escalate": fail.escalate = try escalateClause(v)
            default: throw unknown(k, a)
            }
        }
        guard hasGoto else { throw bad(node, tr("falta 'goto'", "missing 'goto'")) }
    }

    private static func escalateClause(_ node: Node) throws(ProtocolError) -> FabEscalate {
        var e = FabEscalate(goto: "")
        var hasGoto = false
        for (k, a, v) in try pairs(node) {
            switch k {
            case "goto": e.goto = try text(v); hasGoto = true
            case "max": e.max = try limit(v)
            default: throw unknown(k, a)
            }
        }
        guard hasGoto else { throw bad(node, tr("falta 'goto'", "missing 'goto'")) }
        return e
    }

    private static func retryClause(_ node: Node) throws(ProtocolError) -> FabRetry {
        var r = FabRetry(retry: 0)
        var hasRetry = false
        for (k, a, v) in try pairs(node) {
            switch k {
            case "retry": r.retry = try integer(v); hasRetry = true
            case "then": r.then = try thenValue(v)
            default: throw unknown(k, a)
            }
        }
        guard hasRetry else { throw bad(node, tr("falta 'retry'", "missing 'retry'")) }
        return r
    }
}

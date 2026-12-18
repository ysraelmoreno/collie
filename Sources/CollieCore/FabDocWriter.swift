import Foundation

extension FabDoc {
    public func yaml() -> String { Self.block(tree, indent: "") }
    public func json() -> String { Self.jsonBlock(tree, indent: "") + "\n" }

    public static func hasComment(_ text: String) -> Bool { HerdDoc.hasComment(text) }
}

extension FabDoc {
    private indirect enum Node {
        case literal(String)
        case word(String)
        case text(String)
        case list([Node])
        case map([(String, Node)], inline: Bool)
    }

    private var tree: Node {
        var root: [(String, Node)] = [("name", .text(name))]
        if isContinuous { root.append(("mode", .word("continuous"))) }
        root.append(("budget", Self.node(budget)))
        if let gate { root.append(("gate", .text(gate))) }
        if let maxTerminals { root.append(("max-terminals", .literal(String(maxTerminals)))) }
        if !lanes.isEmpty { root.append(("lanes", .map(lanes.map { ($0.id, Self.node($0)) }, inline: false))) }
        root.append(("steps", .map(steps.map { ($0.id, Self.node($0)) }, inline: false)))
        return .map(root, inline: false)
    }

    private static func node(_ b: FabBudget) -> Node {
        var m: [(String, Node)] = []
        if let v = b.attempts { m.append(("attempts", .literal(String(v)))) }
        if let v = b.tokens { m.append(("tokens", .text(v))) }
        if let v = b.minutes { m.append(("minutes", .literal(String(v)))) }
        if let v = b.daily { m.append(("daily", .text(v))) }
        return m.isEmpty ? .word("unlimited") : .map(m, inline: true)
    }

    private static func node(_ l: FabLane) -> Node {
        var m: [(String, Node)] = [("herd", .text(l.herd)), ("wip", .literal(String(l.wip))), ("steps", .list(l.steps.map(Node.word)))]
        var status: [(String, Node)] = []
        if let v = l.enter { status.append(("enter", .text(v))) }
        if let v = l.done { status.append(("done", .text(v))) }
        if let v = l.fail { status.append(("fail", .text(v))) }
        if !status.isEmpty { m.append(("status", .map(status, inline: true))) }
        return .map(m, inline: true)
    }

    private static func node(_ limit: FabLimit) -> Node {
        switch limit {
        case .count(let n): .literal(String(n))
        case .unlimited: .word("unlimited")
        }
    }

    private static func node(_ d: FabDelegate) -> Node {
        var m: [(String, Node)] = [("workers", node(d.workers))]
        if !d.agents.isEmpty { m.append(("agents", .list(d.agents.map(Node.text)))) }
        return .map(m, inline: true)
    }

    private static func entries(_ ops: FabSourceOps, claim: FabLabelEdit? = nil) -> [(String, Node)] {
        var m: [(String, Node)] = []
        if let v = ops.list { m.append(("list", .text(v))) }
        if let claim { m.append(("claim", node(claim))) } else if let v = ops.claim { m.append(("claim", .text(v))) }
        if let v = ops.report { m.append(("report", .text(v))) }
        if let v = ops.close { m.append(("close", .text(v))) }
        return m
    }

    private static func node(_ src: FabSourceSpec) -> Node {
        var m: [(String, Node)] = [("provider", .text(src.provider))]
        if let v = src.server { m.append(("server", .text(v))) }
        if let v = src.repo { m.append(("repo", .text(v))) }
        if let v = src.folder { m.append(("folder", .text(v))) }
        if let v = src.command { m.append(("command", .text(v))) }
        m += entries(src.commands, claim: src.claimLabels)
        if let v = src.discover { m.append(("discover", .text(v))) }
        if !src.tools.isEmpty { m.append(("tools", .map(entries(src.tools), inline: true))) }
        m.append(("query", .text(src.query)))
        if let v = src.poll { m.append(("poll", .literal(String(v)))) }
        var accept: [(String, Node)] = []
        if !src.authors.isEmpty { accept.append(("authors", .list(src.authors.map(Node.text)))) }
        if src.unverified { accept.append(("unverified", .literal("true"))) }
        if !accept.isEmpty { m.append(("accept", .map(accept, inline: true))) }
        return .map(m, inline: true)
    }

    private static func node(_ e: FabLabelEdit) -> Node {
        .map([("add", .list(e.add.map(Node.text))), ("remove", .list(e.remove.map(Node.text)))], inline: true)
    }

    private static func node(_ t: FabTriage) -> Node {
        let may: Node = .map([("labels", .list(t.may.labels.map(Node.text))), ("lanes", .list(t.may.lanes.map(Node.word)))], inline: true)
        return .map([("agent", .text(t.agent)), ("spec", .text(t.spec)), ("may", may)], inline: true)
    }

    private static func node(_ s: FabStep) -> Node {
        var m: [(String, Node)] = []
        if !s.needs.isEmpty { m.append(("needs", .list(s.needs.map(Node.word)))) }
        var failsToHuman = false
        switch s.kind {
        case .source(let spec):
            m.append(("source", node(spec)))
            if let triage = spec.triage { m.append(("triage", node(triage))) }
        case .task(let agent, let spec, let scope, let check, let produces, let delegate):
            m.append(("agent", .text(agent)))
            m.append(("spec", .text(spec)))
            if !scope.isEmpty { m.append(("scope", .list(scope.map(Node.text)))) }
            if let check { m.append(("check", .text(check))) }
            if let produces { m.append(("produces", .text(produces))) }
            if let delegate { m.append(("delegate", node(delegate))) }
        case .expand(let from, let agent, let max, let delegate):
            m.append(("expand", .map([("from", .text(from)), ("agent", .text(agent)), ("max", node(max))], inline: true)))
            if let delegate { m.append(("delegate", node(delegate))) }
        case .decide(let check, let criterion, let judge):
            if let check { m.append(("check", .text(check))) }
            if let criterion { m.append(("criterion", .text(criterion))) }
            if let judge { m.append(("judge", .text(judge))) }
            failsToHuman = true
        case .review(let persona, let rounds, let until):
            m.append(("review", .map([("persona", .text(persona)), ("rounds", .literal(String(rounds))), ("until", .text(until))], inline: true)))
            failsToHuman = true
        case .human: m.append(("human", .word("allow")))
        case .land(let mode):
            m.append(("land", .literal("true")))
            if mode != .merge { m.append(("mode", .word(mode.rawValue))) }
        }
        if let v = s.verify {
            var verify: [(String, Node)] = []
            if let c = v.check { verify.append(("check", .text(c))) }
            if let j = v.judge { verify.append(("judge", .text(j))) }
            if let sp = v.spec { verify.append(("spec", .text(sp))) }
            m.append(("verify", .map(verify, inline: true)))
        }
        if let f = s.onFail {
            var fail: [(String, Node)] = [("goto", .text(f.goto)), ("max", node(f.max)), ("then", .word(f.then.rawValue))]
            if f.reset { fail.append(("reset", .literal("true"))) }
            if f.env != nil || f.escalate != nil {
                var split: [(String, Node)] = []
                if !f.goto.isEmpty {
                    if let e = f.escalate { fail.append(("escalate", .map([("goto", .text(e.goto)), ("max", node(e.max))], inline: true))) }
                    split.append(("dev", .map(fail, inline: true)))
                }
                if let r = f.env { split.append(("env", .map([("retry", .literal(String(r.retry))), ("then", .word(r.then.rawValue))], inline: true))) }
                m.append(("on", .map([("fail", .map(split, inline: true))], inline: false)))
            } else {
                m.append(("on", .map([("fail", .map(fail, inline: true))], inline: false)))
            }
        } else if failsToHuman {
            m.append(("on", .map([("fail", .word("human"))], inline: false)))
        }
        return .map(m, inline: false)
    }

    private static func block(_ n: Node, indent: String) -> String {
        guard case .map(let m, let inline) = n, !inline, !m.isEmpty else { return indent + flow(n) + "\n" }
        let inner = indent + "  "
        return m.map { key, value in
            if case .map(let sub, false) = value, !sub.isEmpty { return indent + yamlKey(key) + ":\n" + block(value, indent: inner) }
            return indent + yamlKey(key) + ": " + flow(value) + "\n"
        }.joined()
    }

    private static func flow(_ n: Node) -> String {
        switch n {
        case .literal(let s): s
        case .word(let s): isBare(s) ? s : quoted(s)
        case .text(let s): quoted(s)
        case .list(let l): "[" + l.map { flow($0) }.joined(separator: ", ") + "]"
        case .map(let m, _): m.isEmpty ? "{}" : "{ " + m.map { yamlKey($0.0) + ": " + flow($0.1) }.joined(separator: ", ") + " }"
        }
    }

    private static func jsonBlock(_ n: Node, indent: String) -> String {
        guard case .map(let m, let inline) = n, !inline, !m.isEmpty else { return jsonFlow(n) }
        let inner = indent + "  "
        let body = m.map { inner + quoted($0.0) + ": " + jsonBlock($0.1, indent: inner) }.joined(separator: ",\n")
        return "{\n" + body + "\n" + indent + "}"
    }

    private static func jsonFlow(_ n: Node) -> String {
        switch n {
        case .literal(let s): s
        case .word(let s), .text(let s): quoted(s)
        case .list(let l): "[" + l.map { jsonFlow($0) }.joined(separator: ", ") + "]"
        case .map(let m, _): "{" + m.map { quoted($0.0) + ": " + jsonFlow($0.1) }.joined(separator: ", ") + "}"
        }
    }

    private static func yamlKey(_ s: String) -> String { isBare(s) ? s : quoted(s) }

    private static func isBare(_ s: String) -> Bool {
        guard let first = s.utf8.first, (97...122).contains(first) else { return false }
        return s.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
            && !["true", "false", "yes", "no", "on", "off", "null"].contains(s)
    }

    private static func needsEscape(_ u: Unicode.Scalar) -> Bool {
        switch u.value {
        case 0..<0x20, 0x7F...0x9F, 0x2028, 0x2029, 0xFEFF, 0xFFFE, 0xFFFF: true
        default: false
        }
    }

    private static func quoted(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if needsEscape(u) { out += String(format: "\\u%04x", u.value) } else { out.unicodeScalars.append(u) }
            }
        }
        return out + "\""
    }
}

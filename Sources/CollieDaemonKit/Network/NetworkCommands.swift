import Foundation
import CollieCore
import CollieProtocol
import CollieNetwork

extension CommandRouter {
    /// A `network.*` command, run by the daemon. The leash is the permission, as for `device.*`: a terminal must reach a
    /// network panel (captured traffic carries tokens and cookies); the app (admin) needs none. The commands are
    /// panel-free otherwise (panels are not bound to a serial): `--serial`, else the only emulator online (attach) or the
    /// only one being captured (the rest).
    /// n3: a terminal's own session (`term:<its id>`, `summon --net`) needs no panel: there it captures and mocks its own
    /// calls (memory 76CF74D6: the panel leash stays for every other target). With no panel reachable, its own session
    /// is the default target. Another terminal's `term:` is never reachable from a terminal.
    func networkCommand(_ r: Request, peer: pid_t) async throws -> JSONValue {
        let caller = try await principal(r, peer: peer)   // nil = admin
        let own = caller.map { NetTarget.terminal($0.id).id }
        let panel = caller.map { me in ConnectionGraph.reachablePanels(from: me.id, in: ws).contains { $0.pluginId == "network" } } ?? true
        let given = try Self.targetArg(serial: str(r, "serial"), target: str(r, "target"))
        // n5: the whole Mac carries every app's secrets: a terminal (CLI or MCP) never reads, mocks or switches `host`
        // (access grants have no network kind yet: refused until the owner can grant it per terminal)
        if caller != nil, given == NetTarget.host.id {
            throw ProtocolError(code: .unauthorized, message: tr(
                "o tráfego do modo host (o Mac inteiro) é só do dono; peça acesso ao dono (access.request) em vez de ler por aqui",
                "host mode traffic (the whole Mac) is the owner's alone; ask the owner (access.request) instead of reading it here"))
        }
        if caller != nil, let g = given, NetTarget(id: g)?.kind == "terminal", g != own {
            throw ProtocolError(code: .unauthorized, message: tr("um terminal só usa a própria sessão de rede (\(own ?? ""))",
                                                                 "a terminal uses only its own network session (\(own ?? ""))"))
        }
        // the default only for a `--net` terminal (its session up, or marked to start with it): any other keeps today's leash
        let netOn: Bool
        if let me = caller, let own { let live = await network.isAttached(own); netOn = me.net == true || live } else { netOn = false }
        let ownScope = caller != nil && r.command != Commands.networkTargets && (given == own || (given == nil && !panel && netOn))
        if !panel && !ownScope {
            throw ProtocolError(code: .notFound, message: tr(
                "Nenhum painel de rede alcançável. Abra um com `panel open network` (ou, para o próprio tráfego, summon --net).",
                "No network panel reachable. Open one with `panel open network` (or, for your own traffic, summon --net)."))
        }
        if r.command.hasPrefix("network.rule-") { return try await networkRuleCommand(r, caller: caller, own: ownScope ? own : nil) }
        if let own, ownScope { return try await ownNetworkCommand(r, caller!, target: own) }
        if let g = given, NetTarget(id: g)?.kind == "terminal", r.command == "network.attach" {   // the app on a terminal
            return try await attachTerminal(g)
        }
        if r.command == Commands.networkTargets { return await network.targets(terminals: await networkTerminals(caller), owner: caller == nil) }
        if r.command == "network.status", given == NetTarget.host.id { return await network.hostStatus() }
        if r.command == "network.status", given == nil, Self.defaultable(await network.attached, own: own).isEmpty {
            return .object(["attached": .bool(false)])
        }
        let serial = try await networkSerial(r, own: own)
        switch r.command {
        case "network.attach": return try await network.attach(serial)
        case "network.detach": return try await network.detach(serial, purge: r.args["purge"] == .bool(true))
        case "network.status": return await network.status(serial)
        case "network.list":
            return try await network.list(serial, limit: try DeviceService.int(r.args, "limit", 1...10_000) ?? 100, host: str(r, "host"))
        case "network.get": return try await network.get(serial, id: try flowId(r), mask: caller != nil)
        case "network.curl": return try await network.curl(serial, id: try flowId(r), mask: caller != nil)
        case "network.clear": return try await network.clear(serial)
        default: throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(r.command)'")
        }
    }

    /// n3: `network.*` of a terminal on its own `term:` session. Captured only when it was launched with it (`--net`):
    /// a running terminal never gets the proxy afterwards (its environment is fixed), and is never restarted for it.
    private func ownNetworkCommand(_ r: Request, _ me: TerminalRecord, target: String) async throws -> JSONValue {
        let live = await network.isAttached(target)
        switch r.command {
        case "network.attach":
            if live { return await network.status(target) }
            return try await attachTerminal(target)
        case "network.detach":
            if let i = ws.terminals.firstIndex(where: { $0.id == me.id }), ws.terminals[i].net != nil { ws.terminals[i].net = nil; try await persist() }
            return try await network.detach(target)
        case "network.status": return await network.status(target)
        default: break
        }
        guard live else { throw Self.noNet(target) }
        switch r.command {
        case "network.list":
            return try await network.list(target, limit: try DeviceService.int(r.args, "limit", 1...10_000) ?? 100, host: str(r, "host"))
        case "network.get": return try await network.get(target, id: try flowId(r), mask: r.args["reveal"] != .bool(true))
        case "network.curl": return try await network.curl(target, id: try flowId(r), mask: r.args["reveal"] != .bool(true))
        case "network.clear": return try await network.clear(target)
        default: throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(r.command)'")
        }
    }

    static func noNet(_ target: String) -> ProtocolError {
        ProtocolError(code: .unavailable, message: tr(
            "\(target) não é capturado: este terminal não foi iniciado com --net (summon --net, ou network.attach --target \(target) antes de ele iniciar)",
            "\(target) is not captured: this terminal was not started with --net (summon --net, or network.attach --target \(target) before it starts)"))
    }

    /// `network.attach --target term:<id>`: a terminal not running yet is marked to start with the proxy (`net`); a
    /// running one is refused, never restarted.
    func attachTerminal(_ target: String) async throws -> JSONValue {
        guard case .terminal(let id)? = NetTarget(id: target), let i = ws.terminals.firstIndex(where: { $0.id == id }) else {
            throw ProtocolError(code: .notFound, message: "No terminal for \(target)")
        }
        if await network.isAttached(target) { return await network.status(target) }
        if await registry.process(id)?.isRunning ?? false {
            throw ProtocolError(code: .unavailable, message: tr(
                "o terminal já está rodando e seu ambiente não muda: reinicie o terminal com --net",
                "the terminal is already running and its environment cannot change: restart the terminal with --net"))
        }
        ws.terminals[i].net = true
        try await persist()
        return .object(["target": .string(target), "attached": .bool(false), "pending": .bool(true)])
    }

    /// `network.rule-*`: the map rules, global (no serial, except `rule-add --from`, whose flow is on one).
    /// n3: `own` (a terminal on its own `term:`): only the rules it owns, and a new one is its own, targeted at that
    /// session and born as asked (it affects only its own process: no card). Any terminal sees and touches only the
    /// rules nobody owns (as before) and its own: another agent's are never reachable.
    private func networkRuleCommand(_ r: Request, caller: TerminalRecord?, own: String?) async throws -> JSONValue {
        let rules = network.rules
        func visible(_ rule: MapRule) -> Bool {
            guard let me = caller else { return true }
            // n11: a `--target host` rule mocks the whole Mac: the owner's alone (read, switch, remove, clear), from the app
            if rule.target == NetTarget.host.id { return false }
            // n9: an app rule aimed at another terminal's `term:` is that terminal's business, not this one's
            if let t = rule.target, NetTarget(id: t)?.kind == "terminal", t != NetTarget.terminal(me.id).id { return false }
            // n13: an untargeted rule another agent made (`creator`) mocks that agent's `term:`: never this one's business
            if let c = rule.creator, c != me.id { return false }
            return rule.owner == me.id || (own == nil && rule.owner == nil)
        }
        // n9: a terminal reads rules with credentials masked (a rule copied `--from` a flow carries its Set-Cookie)
        func out(_ rule: MapRule) -> JSONValue { NetworkService.ruleJSON(rule, mask: caller != nil, termName: termName(rule.target)) }
        func seen(_ id: String) async throws -> MapRule {
            let rule = try await rules.rule(id)
            guard visible(rule) else { throw ProtocolError(code: .notFound, message: "No rule '\(id)'") }
            return rule
        }
        switch r.command {
        case "network.rule-add":
            var body: Data?
            // n4: `--file` is `--body-file` by another name: read once, now, and copied into the store
            if str(r, "body-file") != nil, str(r, "file") != nil {
                throw ProtocolError(code: .invalidArgs, message: tr("passe --file ou --body-file, não os dois", "pass --file or --body-file, not both"))
            }
            if let path = str(r, "body-file") { body = try await ruleBodyFile(path, r, caller: caller) }
            if let path = str(r, "file") { body = try await ruleBodyFile(path, r, caller: caller, flag: "--file") }
            if let own, str(r, "from") != nil, !(await network.isAttached(own)) { throw Self.noNet(own) }
            var serial: String?
            if str(r, "from") != nil { if let own { serial = own } else { serial = try await networkSerial(r, own: caller.map { NetTarget.terminal($0.id).id }) } }
            // n15: a terminal copying a flow of a session that is not its own `term:` gets its secrets masked at the source
            let foreign = caller.map { me in own == nil && serial.map { $0 != NetTarget.terminal(me.id).id } == true } ?? false
            var rule = try await network.makeRule(r.args, bodyFile: body, serial: serial, maskFrom: foreign)
            rule.target = str(r, "target").flatMap { $0.isEmpty ? nil : $0 }   // checked by networkCommand (targetArg)
            if let own, let me = caller {   // its own session: owned, scoped, born as asked
                rule.owner = me.id; rule.target = own
                return out(try await rules.add(rule))
            }
            let wanted = rule.enabled
            // a terminal's rule is born off; only the card turns it on. n10: untargeted, it is marked as this agent's
            // (`creator`): it never applies on host nor on another agent's `term:`
            if let me = caller { rule.enabled = false; if rule.target == nil { rule.creator = me.id } }
            rule = try await rules.add(rule)
            if let me = caller, wanted { try await approveRule(rule, by: me) }
            return out(try await rules.rule(rule.id))
        case "network.rule-list": return .array(await rules.all().filter(visible).map(out))
        case "network.rule-remove": try await rules.remove(try await seen(try need(r, "id")).id); return .object([:])
        case "network.rule-enable", "network.rule-disable":
            let rule = try await seen(try need(r, "id"))
            let on = r.command == "network.rule-enable"
            if on, let me = caller, rule.owner != me.id, !rule.enabled { try await approveRule(rule, by: me) }
            try await rules.setEnabled(rule.id, on)
            return out(try await rules.rule(rule.id))
        case "network.rule-clear":
            if caller == nil { await rules.clear() } else { await rules.remove(ids: Set(await rules.all().filter(visible).map(\.id))) }
            return .object([:])
        default: throw ProtocolError(code: .invalidArgs, message: "Unknown command '\(r.command)'")
        }
    }

    /// A terminal's rule turns on only with the user's Permitir on a card (the apps' `confirm` card); Negar or no
    /// answer: it stays off and the call is refused.
    private func approveRule(_ rule: MapRule, by me: TerminalRecord) async throws {
        let card = Self.ruleCard(rule, by: me, paddockName: ws.paddocks.first { $0.id == me.paddockId }?.name ?? "",
                                 termName: termName(rule.target))
        guard await confirmCard(card, wait: config.ruleCardWait) else {
            throw ProtocolError(code: .unauthorized, message: "the user did not allow map rule '\(rule.id)'; it stays off (network.rule-list)")
        }
        try await network.rules.setEnabled(rule.id, true)
    }

    /// The confirm card of a terminal's rule. n10 (7): with no owner and no target, `scope` says where it applies
    /// (`NetworkService.reach`), in the card's Alcance row. n11: with a target, that row names it.
    static func ruleCard(_ rule: MapRule, by me: TerminalRecord, paddockName: String, termName: String? = nil) -> AppCard {
        AppCard(kind: .confirm, paddock: me.paddockId ?? UUID(), paddockName: paddockName, app: "network", name: "Rede", base: nil,
                call: String(cardText(rule).prefix(300)), command: "rule", by: me.id, scope: NetworkService.reach(rule, termName: termName))
    }

    /// n11: the name of the terminal a `term:` target points at (nil: not a terminal, or gone).
    func termName(_ target: String?) -> String? {
        guard let t = target, case .terminal(let id)? = NetTarget(id: t) else { return nil }
        return ws.terminals.first { $0.id == id }?.name
    }

    /// Two lines, as the card shows them: the request ("GET api.example.com/pdp") and the response ("418 · 2 KB · atraso 300 ms").
    /// n15: a rule copied from another session's real flow says so, and whether secrets were masked.
    static func cardText(_ r: MapRule) -> String {
        guard let from = r.copiedFrom else { return plainCardText(r) }
        let mark = Data(NetworkService.maskedValue.utf8)
        var masked = r.body.map { $0.range(of: mark) != nil } ?? false
        if case .local(_, let hs, _) = r.action, hs.contains(where: { $0.value == NetworkService.maskedValue }) { masked = true }
        return String(plainCardText(r).prefix(200)) + tr("\ncopiada de \(from): leva respostas reais", "\ncopied from \(from): carries real responses")
            + (masked ? tr(" · segredos mascarados", " · secrets masked") : "")
    }

    static func plainCardText(_ r: MapRule) -> String {
        let m = r.match
        let query = m.query.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        let target = m.isEmpty ? tr("qualquer requisição", "any request")
            : (m.method.map { $0 + " " } ?? "") + (m.host ?? "*") + (m.path ?? "") + (query.isEmpty ? "" : "?" + query)
        let delay = r.delayMs > 0 ? tr(" · atraso \(r.delayMs) ms", " · delay \(r.delayMs) ms") : ""
        switch r.action {
        case .drop: return target + tr("\nqueda (corta a conexão)", "\ndrop (cuts the connection)") + delay
        case .remote(let scheme, let host, let port, let prefix):
            let head: String = scheme.map { $0 + "://" } ?? "", tail: String = port.map { ":\($0)" } ?? ""
            let dest: String = head + (host ?? "*") + tail + (prefix ?? "")
            return target + tr("\nredireciona para ", "\nsends to ") + dest + delay
        case .unknown(let k): return target + tr("\nação desconhecida (\(k)): inerte", "\nunknown action (\(k)): inert") + delay
        case .local(let status, _, _):
            let n = r.body?.count ?? 0
            return target + "\n\(status) · " + (n == 0 ? tr("sem corpo", "no body") : "\(max(1, Int((Double(n) / 1024).rounded()))) KB") + delay
        }
    }

    /// `--body-file`, read by the daemon at creation (the addon never reads a path). A terminal reads only inside its
    /// project and never what the sandbox never opens (Collie's data, secrets); the app anywhere. Both: at most 5 MiB.
    func ruleBodyFile(_ path: String, _ r: Request, caller: TerminalRecord?, flag: String = "--body-file",
                      limit: Int = MapRule.maxBody) async throws -> Data {
        let base = URL(fileURLWithPath: r.cwd ?? caller?.cwd ?? NSHomeDirectory(), isDirectory: true)
        let real = SignedAppCheck.realPath(URL(fileURLWithPath: path, relativeTo: base).absoluteURL)
        var check: (@Sendable (String) -> Bool)?
        if let me = caller {
            let root = try await projectRoot(of: me), home = sandboxHomeDir, collie = config.paths.root
            check = { p in ProjectRoot.contains(p, root: root) && SandboxGrantStore.readRefusal(p, home: home, collie: collie) == nil }
            guard check!(real) else {
                throw ProtocolError(code: .unauthorized, message: "\(flag) must be inside your project (\(root.path)): copy it there first")
            }
        }
        let allowed = check
        // off the actor: a slow disk must not hold every other command
        return try await Task.detached { () throws(ProtocolError) -> Data in try Self.readBodyFile(real, allowed: allowed, flag: flag, limit: limit) }.value
    }

    /// Reads a regular file of at most 5 MiB through one fd: no symlink followed (O_NOFOLLOW), never blocks on a FIFO
    /// (O_NONBLOCK + S_ISREG), and for a terminal (`allowed`) the opened file itself must still be inside its project
    /// (F_GETPATH: a swap after the path check is caught) and have one link (a hard link to a file outside is refused).
    static func readBodyFile(_ path: String, allowed: (@Sendable (String) -> Bool)?, flag: String = "--body-file",
                             limit: Int = MapRule.maxBody) throws(ProtocolError) -> Data {
        func tooLarge(_ n: Int) -> ProtocolError {
            ProtocolError(code: .invalidArgs, message: limit == MapRule.maxBody ? MapRuleError.bodyTooLarge(n).message : "\(flag) is \(n) bytes, at most \(limit)")
        }
        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            let e = errno
            throw e == ELOOP ? ProtocolError(code: .unauthorized, message: "\(flag) may not be a symlink")
                : ProtocolError(code: .notFound, message: "Cannot read \(path): \(String(cString: strerror(e)))")
        }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else {
            throw ProtocolError(code: .invalidArgs, message: "\(flag) must be a regular file")
        }
        if let allowed {
            var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard st.st_nlink == 1, fcntl(fd, F_GETPATH, &buf) == 0, allowed(String(cString: buf)) else {
                throw ProtocolError(code: .unauthorized, message: "\(flag) must be a file of your project (no hard links)")
            }
        }
        guard st.st_size <= limit else { throw tooLarge(Int(st.st_size)) }
        var data = Data(), chunk = [UInt8](repeating: 0, count: 64 << 10)
        while true {
            let n = read(fd, &chunk, chunk.count)
            guard n >= 0 else { throw ProtocolError(code: .notFound, message: "Cannot read \(path): \(String(cString: strerror(errno)))") }
            if n == 0 { return data }
            data.append(chunk, count: n)
            guard data.count <= limit else { throw tooLarge(data.count) }
        }
    }

    private func flowId(_ r: Request) throws(ProtocolError) -> String {
        guard let id = str(r, "id"), !id.isEmpty else { throw ProtocolError(code: .invalidArgs, message: "Missing argument 'id'") }
        return id
    }

    /// `--serial` or `--target` (a `NetTarget` id): the same id twice is fine, two different ones are refused. nil: neither.
    static func targetArg(serial: String?, target: String?) throws(ProtocolError) -> String? {
        let s = serial.flatMap { $0.isEmpty ? nil : $0 }, t = target.flatMap { $0.isEmpty ? nil : $0 }
        if let t, NetTarget(id: t) == nil {
            throw ProtocolError(code: .invalidArgs, message: "Unknown target '\(t)' (emulator-…, sim:<UDID>, sim:*, term:<id>, host; see network.targets)")
        }
        if let s, let t, s != t { throw ProtocolError(code: .invalidArgs, message: "--serial \(s) and --target \(t) differ; pass one") }
        return t ?? s
    }

    /// The live terminals `network.targets` lists: every one for the app, only itself for a terminal.
    private func networkTerminals(_ caller: TerminalRecord?) async -> [(id: UUID, name: String)] {
        var out: [(id: UUID, name: String)] = []
        for t in ws.terminals where caller == nil || caller?.id == t.id {
            if await registry.process(t.id)?.isRunning ?? false { out.append((t.id, t.name)) }
        }
        return out
    }

    /// `own`: the calling terminal's `term:` (nil: the app). n9: whatever is resolved, a terminal never lands on `host` nor
    /// on another terminal's `term:` (`notFound`: it does not exist for this caller).
    private func networkSerial(_ r: Request, own: String?) async throws(ProtocolError) -> String {
        let s = try await resolveSerial(r, own: own)
        if own != nil, s == NetTarget.host.id || (NetTarget(id: s)?.kind == "terminal" && s != own) {
            throw ProtocolError(code: .notFound, message: "No network session '\(s)'")
        }
        return s
    }

    private func resolveSerial(_ r: Request, own: String?) async throws(ProtocolError) -> String {
        let given = try Self.targetArg(serial: str(r, "serial"), target: str(r, "target"))
        if r.args["all-sims"] == .bool(true) {   // every booted simulator through the Mac's proxy: target sim:*
            if let given, given != "sim:*" { throw ProtocolError(code: .invalidArgs, message: "--all-sims is target sim:*, not \(given)") }
            return "sim:*"
        }
        if let s = given { return s }
        let candidates = r.command == "network.attach"
            ? try await devices.devices().filter { $0.state == "device" && $0.serial.hasPrefix("emulator-") }.map(\.serial)
            : Self.defaultable(await network.attached, own: own)
        switch candidates.count {
        case 1: return candidates[0]
        case 0: throw ProtocolError(code: .invalidArgs, message: r.command == "network.attach" ? "No emulator online" : "No emulator is being captured")
        default: throw ProtocolError(code: .ambiguous, message: "Several emulators (\(candidates.joined(separator: ", "))); pass --serial or --target")
        }
    }

    /// The sessions a command without `--target` may fall to: never `host` (named only, by the owner). n9: for a
    /// terminal (`own`, its `term:`), never another terminal's `term:` either.
    static func defaultable(_ attached: [String], own: String? = nil) -> [String] {
        attached.filter { $0 != NetTarget.host.id && (own == nil || NetTarget(id: $0)?.kind != "terminal" || $0 == own) }
    }

    /// A network event for `serial`, to every network panel (panels are not bound to a serial: the payload names it).
    func networkEmitted(serial: String, name: String, payload: JSONValue) async {
        for p in ws.panels where p.pluginId == "network" {
            // n5: a host flow goes to the app only, never into the panel's event ring a leashed agent reads (`events`).
            // n9: a `term:` flow too: its owner reads it through its own commands, no other agent through a panel
            if serial == NetTarget.host.id || NetTarget(id: serial)?.kind == "terminal" { await hub.emit(.pluginEvent(panel: p.id, name: name, payload: payload)); continue }
            await pluginEmitted(panel: p.id, name: name, payload: payload)
        }
    }

    /// The last network panel closed: every capture that lives by a panel (emulators, simulators) stops and its device
    /// is restored (in the background: closing a panel must not wait on adb). n9: a `term:` (`summon --net`) is skipped:
    /// its environment points at its proxy for the terminal's whole life; `host` too: it is the app's (its banner,
    /// `admin.network.detach-host`). n11: an attach still under way is cancelled too (it undoes itself when it ends).
    func networkPanelClosed(_ p: Panel) async {
        guard !ws.panels.contains(where: { $0.pluginId == "network" }) else { return }
        let network = network, serials = await network.attachedOrAttaching.filter(Self.panelBound)   // these, not whatever is attached when the task runs
        Task { for s in serials { _ = try? await network.detach(s) } }
    }

    /// A session that a network panel holds up (an emulator, a simulator): not `host`, not a `term:`.
    static func panelBound(_ id: String) -> Bool { id != NetTarget.host.id && NetTarget(id: id)?.kind != "terminal" }
}

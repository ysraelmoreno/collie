import Foundation
import CollieCore
import CollieProtocol

extension Herd {
    /// What applying it would create, for the confirmation: every terminal with its command and prompt, panels with state, leashes.
    var preview: JSONValue {
        var out: [String: JSONValue] = [
            "terminals": .array(terminals.map { t in
                var o: [String: JSONValue] = ["key": .string(t.key), "preset": .string(t.preset.rawValue), "isShepherd": .bool(t.isShepherd)]
                if let c = t.command { o["command"] = .string(c) }
                if let r = t.role { o["role"] = .string(r) }
                if let r = t.rules { o["rules"] = .string(r) }
                if let x = t.context { o["context"] = .string(x) }
                return .object(o)
            }),
            "panels": .array(panels.map { .object(["key": .string($0.key), "pluginId": .string($0.pluginId), "state": .object($0.state)]) }),
            "leashes": .array(leashes.map { .array($0.map { .string($0) }) }),
            "wantsPaddock": .bool(wantsPaddock),
        ]
        if let context { out["context"] = .string(context) }
        return .object(out)
    }
}

extension CommandRouter {
    /// `herd.*`: the admin token, or a Shepherd for list/get/save; remove/import/export are the app's.
    func herdCommand(_ r: Request, peer: pid_t) async throws -> JSONValue {
        let caller = try await principal(r, peer: peer)   // nil = admin (the app)
        func invalid(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }
        if let caller {
            if ["herd.remove", "herd.import", "herd.export", "herd.check"].contains(r.command) {
                throw ProtocolError(code: .unauthorized, message: tr("'\(r.command)' é só do app", "'\(r.command)' is app-only"))
            }
            guard caller.isShepherd else { throw ProtocolError(code: .notShepherd, message: tr("'\(r.command)' é só para Pastores", "'\(r.command)' is for Shepherds only")) }
        }
        switch r.command {
        case "herd.list":
            func item(_ p: Herd, _ source: String) -> JSONValue {
                .object(["id": .string(p.id), "name": .string(p.name), "summary": .string(p.summary), "wantsPaddock": .bool(p.wantsPaddock),
                         "builtIn": .bool(p.builtIn), "source": .string(source),
                         "terminals": .number(Double(p.terminals.count)), "panels": .number(Double(p.panels.count))])
            }
            // a Shepherd's project is its own, whatever it asks for
            let root: URL? = if let me = caller { try await projectRoot(of: me) } else { repoRoot(str(r, "cwd")) }   // as `apply` bounds it
            let found = await repoHerds(root)
            let repo = found.herds.map { HerdStore.outline($0.doc, id: $0.id) }.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
            let own = await herds.list().map { $0.following(ws.designFirst) }.map { item($0, $0.builtIn ? "factory" : "saved") }
            let items = JSONValue.array(own + repo.map { item($0, "repo") })
            guard flag(r, "warnings") else { return items }
            return .object(["items": items, "warnings": .array(found.warnings.map { .string($0) })])
        case "herd.check": return try await checkHerd(try need(r, "text"), cwd: try need(r, "cwd"))
        case "herd.get":
            let got = try await herdDelivered(try need(r, "id"), source: str(r, "source"), cwd: str(r, "cwd"), caller: caller)
            let p = got.herd
            // a Shepherd's warnings look at its own folder, and its document has no secret either
            let notes = await herdWarnings(p, text: got.text, cwd: caller?.cwd ?? str(r, "cwd") ?? "/")
            var doc = got.doc
            if caller != nil { doc = doc.scrubbed(await auth.secrets()) }
            guard case .object(var o) = try isoJSON(p) else { throw invalid(tr("rebanho: não foi possível codificar", "herd: could not encode")) }
            o["builtIn"] = .bool(p.builtIn)
            o["doc"] = try isoJSON(doc)
            o["warnings"] = .array(notes.map { .string($0) })
            return .object(o)
        case "herd.save": return try await saveHerd(r, caller: caller)
        case "herd.apply": return try await applyHerd(r, caller: caller)
        case "herd.remove":
            try await herds.setAside(try need(r, "id"))
            return .object([:])
        case "herd.import": return try await importHerd(try need(r, "text"), replace: flag(r, "replace"))
        case "herd.export":
            let id = try need(r, "id"), format = str(r, "format") ?? "yaml"
            guard ["yaml", "json"].contains(format) else { throw invalid(tr("format deve ser yaml ou json", "format must be yaml or json")) }
            let doc: HerdDoc
            switch await herds.saved(id) {
            case .herd(let p): doc = HerdDoc(p.following(ws.designFirst))
            case .doc(let d, _): doc = d   // `{file}` kept
            case nil: throw ProtocolError(code: .notFound, message: tr("rebanho '\(id)' não existe", "herd '\(id)' does not exist"))
            }
            let text = format == "json" ? doc.json() : doc.yaml()
            _ = try HerdYAML.parse(text)   // what leaves passes what comes in
            return .object(["text": .string(text)])
        default: throw ProtocolError(code: .internal, message: tr("'\(r.command)' ainda não existe", "'\(r.command)' does not exist yet"))
        }
    }

    /// A list given as an array of names or one comma-separated string.
    func names(_ r: Request, _ k: String) -> [String] {
        switch r.args[k] {
        case .array(let a)?: return a.compactMap { if case .string(let s) = $0 { s.trimmingCharacters(in: .whitespaces) } else { nil } }.filter { !$0.isEmpty }
        case .string(let s)?: return s.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        default: return []
        }
    }
    /// An object given as such or as a JSON string.
    private func object(_ r: Request, _ k: String) throws(ProtocolError) -> [String: JSONValue] {
        switch r.args[k] {
        case .object(let o)?: return o
        case .string(let s)?:
            guard case .object(let o)? = try? JSONDecoder().decode(JSONValue.self, from: Data(s.utf8)) else {
                throw ProtocolError(code: .invalidArgs, message: "'\(k)' deve ser um objeto JSON")
            }
            return o
        default: return [:]
        }
    }

    private func saveHerd(_ r: Request, caller: TerminalRecord?) async throws -> JSONValue {
        func invalid(_ m: String) -> ProtocolError { ProtocolError(code: .invalidArgs, message: m) }
        let name = try need(r, "name").trimmingCharacters(in: .whitespaces)
        let id = HerdFormat.slug(name)
        guard !id.isEmpty else { throw invalid(tr("rebanho: nome inválido", "herd: invalid name")) }
        let termNames = names(r, "terminals"), panelNames = names(r, "panels")
        guard !termNames.isEmpty else { throw invalid("faltou o argumento 'terminals'") }
        // a Shepherd: what it reaches by leash plus itself; the app: anything
        let reachT: [TerminalRecord] = caller.map { me in [me] + ConnectionGraph.reachable(from: me.id, in: ws) } ?? ws.terminals
        let reachP: [Panel] = caller.map { ConnectionGraph.reachablePanels(from: $0.id, in: ws) } ?? ws.panels
        func pick<T>(_ n: String, all: [T], reach: [T], name: (T) -> String, kind: String) throws(ProtocolError) -> T {
            let same = { (x: T) in name(x).caseInsensitiveCompare(n) == .orderedSame }
            guard all.contains(where: same) else { throw ProtocolError(code: .notFound, message: tr("\(kind) '\(n)' não encontrado", "\(kind) '\(n)' not found")) }
            let hits = reach.filter(same)
            guard hits.count == 1 else {
                throw ProtocolError(code: hits.isEmpty ? .notConnected : .ambiguous,
                                    message: hits.isEmpty ? tr("sem guia até '\(n)'; ligue antes", "no tab for '\(n)'; connect first") : tr("mais de um \(kind) chamado '\(n)'", "more than one \(kind) named '\(n)'"))
            }
            return hits[0]
        }
        var terms: [TerminalRecord] = [], panels: [Panel] = []
        for n in termNames { let t = try pick(n, all: ws.terminals, reach: reachT, name: \.name, kind: "terminal"); if !terms.contains(where: { $0.id == t.id }) { terms.append(t) } }
        for n in panelNames { let p = try pick(n, all: ws.panels, reach: reachP, name: \.name, kind: "painel"); if !panels.contains(where: { $0.id == p.id }) { panels.append(p) } }

        var warnings: [String] = []
        var kept: [(Panel, [String: JSONValue])] = []
        var designFiles: [DesignService.File]?
        for p in panels {
            guard let allowed = HerdFormat.allowedKeys(p.pluginId) else {
                warnings.append(tr("painel \(p.name) (\(p.pluginId)) não entra em rebanhos", "panel \(p.name) (\(p.pluginId)) cannot be part of herds")); continue
            }
            var state: [String: JSONValue] = [:]
            for (k, v) in p.state where allowed.contains(k) {
                if p.pluginId == "design", k == "file" {   // the registry's id becomes the file's name; never the id
                    if designFiles == nil { designFiles = try await design.list() }
                    guard case .string(let fid) = v, let f = designFiles?.first(where: { $0.id == fid }) else {
                        warnings.append(tr("painel \(p.name): arquivo de design não existe mais; salvo sem arquivo", "panel \(p.name): design file no longer exists; saved without a file")); continue
                    }
                    guard HerdFormat.isPlainFileName(f.name) else {
                        warnings.append(tr("painel \(p.name): o nome do arquivo de design não cabe num rebanho; salvo sem arquivo", "panel \(p.name): the design file name does not fit in a herd; saved without a file")); continue
                    }
                    state[k] = .string(f.name)
                } else if p.pluginId == "browser", k == "url" {   // only what a herd may carry: http(s) with a host
                    guard case .string(let s) = v, var u = URLComponents(string: s), ["http", "https"].contains(u.scheme?.lowercased() ?? ""),
                          !(u.host ?? "").isEmpty else {
                        warnings.append(tr("painel \(p.name): endereço não é http(s); salvo sem endereço", "panel \(p.name): address is not http(s); saved without an address")); continue
                    }
                    if u.user != nil || u.password != nil {   // never user:pass@ in a file
                        u.user = nil; u.password = nil
                        warnings.append(tr("painel \(p.name): usuário e senha tirados do endereço", "panel \(p.name): username and password removed from the address"))
                    }
                    guard let plain = u.string else { warnings.append(tr("painel \(p.name): endereço inválido; salvo sem endereço", "panel \(p.name): invalid address; saved without an address")); continue }
                    if u.query != nil { warnings.append(tr("painel \(p.name): o endereço tem parâmetros (?…); confira se não levam segredo", "panel \(p.name): the address has parameters (?…); check they carry no secret")) }
                    state[k] = .string(plain)
                } else { state[k] = v }
            }
            kept.append((p, state))
        }

        // keys: the names without their common "<x>-" prefix, as slugs, unique
        let all = terms.map(\.name) + kept.map(\.0.name)
        var cut = 0
        if let dash = all.first?.firstIndex(of: "-") {
            let pre = String(all[0][...dash])
            if all.allSatisfy({ $0.lowercased().hasPrefix(pre.lowercased()) && $0.count > pre.count }) { cut = pre.count }
        }
        var used = Set<String>()
        func key(_ n: String, _ fallback: String) -> String {
            var base = HerdFormat.slug(String(n.dropFirst(cut))); if base.isEmpty { base = fallback }
            var k = base, i = 2
            while !used.insert(k).inserted { let s = "-\(i)"; k = String(base.prefix(24 - s.count)) + s; i += 1 }
            return k
        }
        var keyOf: [UUID: String] = [:]
        for t in terms { keyOf[t.id] = key(t.name, "terminal") }
        for (p, _) in kept { keyOf[p.id] = key(p.name, "painel") }

        // frames: the app's, relative to the smallest x and y; a Shepherd's save carries none
        var frames: [String: HerdFrame] = [:]
        if caller == nil {
            for (n, v) in try object(r, "frames") {
                guard case .object(let o) = v, case .number(let x)? = o["x"], case .number(let y)? = o["y"],
                      case .number(let w)? = o["w"], case .number(let h)? = o["h"] else { throw invalid(tr("a posição de '\(n)' precisa de x, y, w, h", "the position of '\(n)' needs x, y, w, h")) }
                frames[n.lowercased()] = HerdFrame(x: x, y: y, w: w, h: h)
            }
        }
        let fx = frames.values.map(\.x).min() ?? 0, fy = frames.values.map(\.y).min() ?? 0
        func frame(_ n: String) -> HerdFrame? {
            frames[n.lowercased()].map { HerdFrame(x: $0.x - fx, y: $0.y - fy, w: $0.w, h: $0.h) }
        }
        let roles = try object(r, "roles").reduce(into: [String: String]()) { if case .string(let s) = $1.value { $0[$1.key.lowercased()] = s } }

        // each terminal's own Rules.md and context travel with it (the project's layers do not: they belong to the folder)
        func own(_ file: URL) -> String? {
            let text = rulesStore.read(file).trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : String(text.prefix(RulesComposer.limit))
        }
        var rulesOf: [UUID: String] = [:], contextOf: [UUID: String] = [:]
        for t in terms { rulesOf[t.id] = own(rulesStore.terminalFile(t.id)); contextOf[t.id] = own(rulesStore.contextFile(t.id)) }
        let rulesSecrets = await auth.secrets()
        var pt = Herd(id: id, name: name, summary: str(r, "summary") ?? "", wantsPaddock: flag(r, "wantsPaddock"),
                           terminals: try terms.map { t throws(ProtocolError) in
                               if t.preset == .custom, (t.command ?? "").isEmpty { throw invalid("terminal '\(t.name)': preset custom sem comando") }
                               return HerdTerminal(key: keyOf[t.id]!, preset: t.preset, command: t.preset == .custom ? t.command : nil,
                                                        role: roles[t.name.lowercased()], isShepherd: t.isShepherd, frame: frame(t.name)?.clamped(terminal: true),
                                                        rules: rulesOf[t.id].map { LotBoards.scrub($0, secrets: rulesSecrets) },
                                                        context: contextOf[t.id].map { LotBoards.scrub($0, secrets: rulesSecrets) })
                           },
                           panels: kept.map { p, state in
                               HerdPanel(key: keyOf[p.id]!, pluginId: p.pluginId, placement: .canvas, state: state, frame: frame(p.name)?.clamped(terminal: false))
                           })
        // leashes between the selected only; a panel-to-panel leash is not part of the format
        let panelIds = Set(kept.map(\.0.id))
        for c in ws.connections {
            guard let a = keyOf[c.a], let b = keyOf[c.b], !(panelIds.contains(c.a) && panelIds.contains(c.b)) else { continue }
            pt.leashes.append([a, b])
        }
        try HerdFormat.validate(pt)
        let notes = JSONValue.array(warnings.map { .string($0) })
        if flag(r, "draft") { return .object(["doc": try isoJSON(HerdDoc(pt)), "warnings": notes]) }   // the editor's start: nothing written
        if !flag(r, "replace"), let old = await herds.doc(id) { throw invalid(tr("já existe um rebanho \(old.name)", "a herd named \(old.name) already exists")) }
        let text = HerdDoc(pt).yaml()
        _ = try HerdYAML.parse(text)   // what is stored passes what comes in
        try await herds.put(id: id, text: text)
        return .object(["id": .string(id), "warnings": notes])
    }
}

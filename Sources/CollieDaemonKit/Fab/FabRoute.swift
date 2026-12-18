import Foundation
import CollieCore
import CollieProtocol

struct FabRoute: Sendable, Equatable {
    var lane: String?
    var add: [String]
    var remove: [String]
    var note: String?

    init(lane: String? = nil, add: [String] = [], remove: [String] = [], note: String? = nil) {
        self.lane = lane; self.add = add; self.remove = remove; self.note = note
    }

    enum Verdict: Sendable, Equatable {
        case apply(FabRoute)
        case malformed(String)
        case refused(String)
    }

    static let path = FabItemFile.folder + "/" + FabTriage.file

    private static func bad(_ pt: String, _ en: String) -> Verdict {
        .malformed(tr("\(FabTriage.file) malformado: ", "malformed \(FabTriage.file): ") + tr(pt, en))
    }

    static func parse(_ data: Data) -> Verdict {
        guard let any = try? JSONSerialization.jsonObject(with: data, options: []), let root = any as? [String: Any] else {
            return bad("esperava um objeto JSON", "expected a JSON object")
        }
        for key in root.keys where !["lane", "labels", "note"].contains(key) {
            return bad("chave desconhecida '\(FabIntake.clean(key, max: 40))'", "unknown key '\(FabIntake.clean(key, max: 40))'")
        }
        var route = FabRoute()
        switch root["lane"] {
        case nil, is NSNull: break
        case let s as String: route.lane = s
        default: return bad("'lane' precisa ser texto", "'lane' must be a string")
        }
        switch root["note"] {
        case nil, is NSNull: break
        case let s as String: route.note = s
        default: return bad("'note' precisa ser texto", "'note' must be a string")
        }
        switch root["labels"] {
        case nil, is NSNull: break
        case let m as [String: Any]:
            for key in m.keys where !["add", "remove"].contains(key) {
                return bad("chave desconhecida em labels '\(FabIntake.clean(key, max: 40))'", "unknown key in labels '\(FabIntake.clean(key, max: 40))'")
            }
            for (key, value) in m {
                guard let list = value as? [Any], list.allSatisfy({ $0 is String }), let names = list as? [String] else {
                    return bad("labels.\(key) precisa ser uma lista de textos", "labels.\(key) must be a list of strings")
                }
                if key == "add" { route.add = names } else { route.remove = names }
            }
        default: return bad("'labels' precisa ser { add, remove }", "'labels' must be { add, remove }")
        }
        guard route.add.count + route.remove.count <= FabLimits.labels else {
            return bad("rótulos demais (máximo \(FabLimits.labels))", "too many labels (max \(FabLimits.labels))")
        }
        return .apply(route)
    }

    static func judge(_ data: Data, may: FabMay) -> Verdict {
        guard case .apply(let route) = parse(data) else { return parse(data) }
        if route.lane == nil, !may.lanes.isEmpty {
            return bad("falta 'lane' (uma de: \(shown(may.lanes)))", "missing 'lane' (one of: \(shown(may.lanes)))")
        }
        let allowed = Set(may.labels)
        let stray = (route.add + route.remove).filter { !allowed.contains($0) }
        if let lane = route.lane, !may.lanes.contains(lane) {
            return .refused(tr("a triagem pediu a etapa '\(FabIntake.clean(lane, max: 60))', fora de may.lanes (\(shown(may.lanes)))",
                               "the triage asked for lane '\(FabIntake.clean(lane, max: 60))', outside may.lanes (\(shown(may.lanes)))"))
        }
        if !stray.isEmpty {
            return .refused(tr("a triagem pediu rótulos fora de may.labels: \(shown(stray))",
                               "the triage asked for labels outside may.labels: \(shown(stray))"))
        }
        if !Set(route.add).isDisjoint(with: route.remove) {
            return bad("o mesmo rótulo em add e remove", "the same label in add and remove")
        }
        return .apply(route)
    }

    private static func shown(_ list: [String]) -> String {
        let head = list.prefix(10).map { FabIntake.clean($0, max: 60) }.joined(separator: ", ")
        return list.count > 10 ? head + ", …" : (head.isEmpty ? "-" : head)
    }

    static func task(_ sid: String, _ triage: FabTriage) -> FabStep {
        FabStep(id: sid, kind: .task(agent: triage.agent, spec: triage.spec, scope: [], check: nil, produces: path, delegate: nil))
    }

    static func mayText(_ may: FabMay) -> String {
        let body: [String: [String]] = ["labels": may.labels, "lanes": may.lanes]
        guard let data = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .prettyPrinted]) else { return "{}" }
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}

extension FabRunner {
    func triaging(_ sid: String, _ doc: FabDoc, _ bay: BayRef, _ failure: inout String?, _ flow: String, _ id: String) async -> FabEventIn {
        guard let triage = doc.triage(sid) else {
            return .failed(sid, tr("o passo '\(sid)' não tem triagem", "step '\(sid)' has no triage"))
        }
        let dir = URL(fileURLWithPath: bay.path)
        let routeFile = FabItemFile.dir(dir).appendingPathComponent(FabTriage.file)
        try? FileManager.default.removeItem(at: routeFile)
        do { _ = try FabItemFile.write(FabRoute.mayText(triage.may), "may.json", in: dir) } catch {
            return .blocked(FabIntake.clean(error.message, max: 500))
        }
        await log(flow, id, "triage \(sid)")
        let step = FabRoute.task(sid, triage)
        let squad = await crew(for: sid, doc, flow)
        switch await host.runTask(squad?.applied(to: step) ?? step, bay: bay, spec: triage.spec, failure: failure, team: squad) {
        case .passed: break
        case .failed(let why, let cause):
            failure = String(why.suffix(Self.failureMax))
            await log(flow, id, "triage \(sid) failed")
            return .failed(sid, failure ?? "", cause)
        case .blocked(let why):
            await log(flow, id, "triage \(sid) blocked")
            return .blocked(String(why.suffix(Self.failureMax)))
        }
        var found: [(name: String, data: Data)] = []
        var unreadable: String?
        do { found = try FabExpand.files(FabRoute.path, in: dir) } catch { unreadable = error.message }
        guard let data = found.first?.data else {
            let why = tr("a triagem não deixou \(FabTriage.file) legível: ", "the triage left no readable \(FabTriage.file): ")
                + FabIntake.clean(unreadable ?? FabTriage.file, max: 300)
            failure = why
            await log(flow, id, "triage \(sid) malformed")
            return .failed(sid, why)
        }
        switch FabRoute.judge(data, may: triage.may) {
        case .malformed(let why):
            failure = why
            await log(flow, id, "triage \(sid) malformed")
            return .failed(sid, why)
        case .refused(let why):
            failure = why
            await log(flow, id, "triage \(sid) refused")
            return .blocked(why)
        case .apply(let route):
            failure = nil
            await relabel(flow, id, route.add, route.remove)
            let lane = route.lane.map { FabIntake.clean($0, max: 64) } ?? "-"
            await log(flow, id, "triage \(sid) lane " + lane)
            if let note = route.note.map({ FabIntake.clean($0, max: FabLimits.note) }), !note.isEmpty {
                await edit(flow, id) { $0.note = note }
                await log(flow, id, "triage note: " + note)
            }
            return .routed(sid, lane: route.lane)
        }
    }

    func relabel(_ flow: String, _ id: String, _ add: [String], _ remove: [String]) async {
        guard !(add.isEmpty && remove.isEmpty), let feed = feeds[flow],
              let item = await state.get(flow)?.items.first(where: { $0.id == id })?.item else { return }
        do { try await feed.source.relabel(item, add: add, remove: remove) } catch { await sourceFailed(flow, id, error) }
    }
}

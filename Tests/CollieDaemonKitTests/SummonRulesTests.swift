import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@Suite(.serialized) struct SummonRulesTests {
    @Test func summonWritesTheChildsRulesNotTheShepherds() async throws {
        let repo = try await makeRepo()
        try await withDaemon { d, p in
            let r = try await send(p, Request(id: "s", token: d.adminToken, command: "admin.spawn", args: [
                "name": "M", "preset": "shell", "cwd": .string(repo.path), "shepherd": true, "rules": "SHEPHERD ONLY"]))
            guard case .object(let o)? = r.result, case .string(let mid)? = o["id"] else { Issue.record("\(r)"); return }
            let store = RulesStore(collieRoot: p.root)
            #expect(store.read(store.terminalFile(UUID(uuidString: mid)!)) == "SHEPHERD ONLY")
            let tok = try await tokenOf(d, mid)
            let s = try await send(p, Request(id: "m", terminalId: mid, token: tok, command: "summon", args: [
                "name": "W", "preset": "shell", "rules": "CHILD RULES", "no-project-rules": true]), timeoutSeconds: 60)
            guard case .object(let so)? = s.result, case .string(let wid)? = so["id"] else { Issue.record("\(s)"); return }
            let child = UUID(uuidString: wid)!
            #expect(store.read(store.terminalFile(child)) == "CHILD RULES")
            #expect(await d.router.ws.terminals.first { $0.id == child }?.rulesInheritProject == false)
            // no --rules: no file at all, and the project's rules stay on
            let s2 = try await send(p, Request(id: "m2", terminalId: mid, token: tok, command: "summon", args: ["name": "W2", "preset": "shell"]), timeoutSeconds: 60)
            guard case .object(let so2)? = s2.result, case .string(let w2)? = so2["id"] else { Issue.record("\(s2)"); return }
            let c2 = UUID(uuidString: w2)!
            #expect(store.read(store.terminalFile(c2)) == "")
            #expect(await d.router.ws.terminals.first { $0.id == c2 }?.rulesInheritProject == nil)
        }
    }
    @Test func rulesCommandsAreAdminOnlyAndRoundTrip() async throws {
        try await withDaemon { d, p in
            let (id, _) = try await spawn(d, p, "T")
            let set = try await send(p, Request(id: "a", token: d.adminToken, command: "rules.set", args: ["scope": "terminal", "target": "T", "text": "hello"]))
            #expect(set.ok, "\(set)")
            let get = try await send(p, Request(id: "b", token: d.adminToken, command: "rules.get", args: ["scope": "terminal", "target": "T"]))
            guard case .object(let o)? = get.result, case .string(let t)? = o["text"] else { Issue.record("\(get)"); return }
            #expect(t == "hello")
            let tok = try await tokenOf(d, id)
            let denied = try await send(p, Request(id: "c", terminalId: id, token: tok, command: "rules.set", args: ["scope": "terminal", "target": "T", "text": "x"]))
            #expect(!denied.ok)
        }
    }
}

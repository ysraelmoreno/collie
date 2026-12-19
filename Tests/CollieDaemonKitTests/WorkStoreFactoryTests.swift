import Testing
import Foundation
import CollieCore
import CollieProtocol
@testable import CollieDaemonKit

@Suite struct WorkStoreFactoryTests {
    private func tmp() -> URL { URL(fileURLWithPath: "/tmp/collie-work-\(UUID().uuidString.prefix(8))") }

    @Test func doisItensMesmoPastor() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkStore(dir: dir), s = UUID(), a = UUID(), b = UUID()
        _ = try await store.start(title: "um", terminal: s, paddockId: nil, branch: nil, bayId: a, factory: true)
        _ = try await store.start(title: "dois", terminal: s, paddockId: nil, branch: nil, bayId: b, factory: true)
        #expect(try await store.openFactoryWork(bay: a)?.bayId == a)
        #expect(try await store.openFactoryWork(bay: b)?.bayId == b)
    }

    @Test func trabalhoDoPastorIntacto() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkStore(dir: dir), s = UUID(), p = UUID()
        _ = try await store.start(title: "meu", terminal: s, paddockId: p, branch: nil)
        _ = try await store.start(title: "fab", terminal: s, paddockId: p, branch: nil, bayId: UUID(), factory: true)
        #expect(try await store.active(terminal: s)?.title == "meu")
    }

    @Test func fabricaNaoViraAtivo() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkStore(dir: dir), s = UUID()
        _ = try await store.start(title: "fab", terminal: s, paddockId: nil, branch: nil, bayId: UUID(), factory: true)
        #expect(try await store.active(terminal: s) == nil)
    }

    @Test func fabricaRepetidaNaMesmaBaiaRecusa() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkStore(dir: dir), s = UUID(), a = UUID()
        _ = try await store.start(title: "um", terminal: s, paddockId: nil, branch: nil, bayId: a, factory: true)
        do {
            _ = try await store.start(title: "dois", terminal: s, paddockId: nil, branch: nil, bayId: a, factory: true)
            Issue.record("expected invalidArgs")
        } catch let e as ProtocolError { #expect(e.code == .invalidArgs && e.message == "work already open: um") }
    }

    @Test func trabalhoAntigoSemCampo() async throws {
        let dir = tmp(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = WorkStore(dir: dir), s = UUID()
        let w = try await store.start(title: "velho", terminal: s, paddockId: nil, branch: nil)
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(w)) as? [String: Any])
        json.removeValue(forKey: "factory")
        let dec = JSONDecoder()
        let old = try dec.decode(Work.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(old.factory == nil)
        #expect(try await store.active(terminal: s)?.id == w.id)
    }
}

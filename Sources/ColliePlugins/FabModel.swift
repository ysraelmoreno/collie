import Foundation
import CollieCore
import CollieProtocol

public struct FabItem: Decodable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let continuous: Bool
    public let steps: Int
    public let lanes: Int
    public let errors: Int
    public let warnings: Int
    public let running: Bool
}

public struct FabDetail: Decodable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let doc: FabDoc
    public let text: String
    public let issues: [FabIssue]
    public let worstCaseTerminals: Int?
}

@MainActor public final class FabModel: ObservableObject {
    @Published public private(set) var items: [FabItem] = []
    @Published public private(set) var listWarnings: [String] = []
    @Published public private(set) var selected: FabDetail?
    @Published public private(set) var error: String?
    @Published public private(set) var busy = false

    private let call: PanelHostContext.Call
    private var listed: String?
    private var opening: String?

    public init(call: @escaping PanelHostContext.Call) { self.call = call }

    private func send(_ command: String, _ args: [String: JSONValue]) async -> JSONValue? {
        do { return try await call(command, args) } catch { self.error = error.message; return nil }
    }

    private func decode<T: Decodable>(_: T.Type, _ v: JSONValue) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(v))
    }

    public func reload(cwd: String) async {
        listed = cwd
        guard let v = await send("fab.list", ["cwd": .string(cwd), "warnings": .bool(true)]), cwd == listed else { return }
        struct Listed: Decodable { let items: [FabItem]; let warnings: [String] }
        do {
            let l = if case .array = v { Listed(items: try decode([FabItem].self, v), warnings: []) } else { try decode(Listed.self, v) }
            items = l.items; listWarnings = l.warnings; error = nil
            if let current = selected, !l.items.contains(where: { $0.id == current.id }) { selected = nil }
        } catch { self.error = tr("lista inválida", "invalid list") }
    }

    public func open(_ id: String, cwd: String) async {
        opening = id
        busy = true
        defer { busy = false }
        guard let v = await send("fab.get", ["id": .string(id), "cwd": .string(cwd)]), opening == id else { return }
        do { selected = try decode(FabDetail.self, v); error = nil } catch { self.error = tr("fábrica inválida", "invalid factory") }
    }
}

import Foundation
import CollieCore

public struct FabPlace: Equatable, Identifiable, Sendable {
    public let paddock: String
    public let shepherd: String
    public var id: String { paddock }

    public init(paddock: String, shepherd: String) { self.paddock = paddock; self.shepherd = shepherd }

    public static func options(paddocks: [Paddock], terminals: [TerminalRecord], projectRoot: String) -> [FabPlace] {
        let want = URL(fileURLWithPath: projectRoot).standardizedFileURL.path
        return paddocks.compactMap { p in
            guard !p.isFolder, URL(fileURLWithPath: p.repoRoot).standardizedFileURL.path == want,
                  let t = terminals.first(where: { $0.isShepherd && $0.bayId == nil && $0.paddockId == p.id }) else { return nil }
            return FabPlace(paddock: p.name, shepherd: t.name)
        }
    }
}

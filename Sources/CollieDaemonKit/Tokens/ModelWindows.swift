import Foundation

/// Token cost visualizer: the context window limit of a model, in tokens. Claude models: 200k, 1M when the id ends in
/// `[1m]`. Anything else (another agent's model, `<synthetic>`, unknown): nil, so the panel shows no fraction.
enum ModelWindows {
    static func limit(for model: String?) -> Int? {
        guard let m = model, m.hasPrefix("claude") else { return nil }
        return m.hasSuffix("[1m]") ? 1_000_000 : 200_000
    }
}

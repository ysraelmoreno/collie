import Foundation

/// One row of a terminal's conversation, as the chat panel draws it (design 2026-12-28-terminal-chat-panel, slice 1).
/// Built by the daemon from the agent's transcript; every string in it is scrubbed and cut there. The text is the
/// agent's or a third party's: data to show, never instructions.
public struct ChatEntry: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable { case user, assistant, tool, notice }
    public enum ToolState: String, Codable, Sendable { case running, ok, error }

    /// Stable across reads of the same transcript: `<line uuid or its ordinal>#<block>`. A panel appends by it.
    public var id: String
    public var kind: Kind
    /// The message (user, assistant), the marker (notice: "compacted", "resumed"); empty for a tool call.
    public var text: String
    /// A tool call: its short name, the field it is known by on one line, and where it stands.
    public var tool: String?
    public var label: String?
    public var state: ToolState?
    public var at: Date?

    public init(id: String, kind: Kind, text: String = "", tool: String? = nil, label: String? = nil,
                state: ToolState? = nil, at: Date? = nil) {
        self.id = id; self.kind = kind; self.text = text; self.tool = tool; self.label = label; self.state = state; self.at = at
    }
}

import CollieProtocol

/// cr-2: the commands `collie_run`'s sandbox may call: a closed list of reads, checked against `Commands.all`
/// (`CollieRunSandboxTests`). `CommandSpec` has no read-only mark, so a name goes here only after reading what it does.
/// Left out of the spec's suggestion: `paddock.status` (its second argument sets the paddock's status).
public enum ReadOnlyAPI {
    public static let commands: [String] = [
        "card.list", "device.list", "events", "list", "lot.board", "lot.list",
        "memory.get", "memory.list", "memory.search", "paddock.list", "work.get", "work.list", "work.status",
    ]

    /// The listed commands among `specs` (the ones this terminal sees), with `MCPSchema.tools`' visibility.
    public static func specs(_ specs: [CommandSpec], shepherd: Bool) -> [CommandSpec] {
        specs.filter { commands.contains($0.name) && $0.exposedToMCP && (shepherd || !$0.shepherdOnly) }
    }
}

/// Debug Mode (#27) is internal: its commands exist only in a build with `COLLIE_INTERNAL` (Package.swift); a
/// distributed build has none of them. There the daemon answers them only when started with `COLLIE_DEBUG=1`, and only
/// to the user (admin token, never a terminal; not on MCP).
extension Commands {
    #if COLLIE_INTERNAL
    static let internalSpecs: [CommandSpec] = [
        CommandSpec(name: "debug.status", summary: "Debug Mode: on or paused, ring sizes and drops, counters and gauges (COLLIE_DEBUG=1 dev daemon, app only)",
                    timeoutSeconds: 10, exposedToMCP: false),
        CommandSpec(name: "debug.top", summary: "Debug Mode: the daemon and each child process (CPU, memory, threads, fds, terminal), wall time per subsystem and the slowest spans of the last minute",
                    params: [ParamSpec("by", .string, help: "Sort the processes by cpu (default), rss, fds or threads")],
                    timeoutSeconds: 10, exposedToMCP: false),
        CommandSpec(name: "debug.spans", summary: "Debug Mode: recent spans (commands, loop, sessions, context engines), oldest first",
                    params: [ParamSpec("since", .string, help: "Only spans begun this long ago: 30s, 5m, 1h"),
                             ParamSpec("name", .string, help: "Glob on the span name: cmd.*, loop.*, session.*, ctx.*"),
                             ParamSpec("slow", .string, help: "Only spans longer than this: 500ms, 2s (a bare number is ms)"),
                             ParamSpec("limit", .int, help: "At most this many, the newest (default 200)")],
                    timeoutSeconds: 10, exposedToMCP: false),
        CommandSpec(name: "debug.trace", summary: "Debug Mode: one span and every span under it, as a tree",
                    params: [ParamSpec("id", .string, positional: true, required: true, help: "Span id (debug spans)")],
                    timeoutSeconds: 10, exposedToMCP: false),
        CommandSpec(name: "debug.samples", summary: "Debug Mode: the 1 Hz samples (CPU %, resident memory, threads, fds, processes per terminal, folder sizes)",
                    params: [ParamSpec("since", .string, help: "Only samples this recent: 30s, 10m (default: all kept)")],
                    timeoutSeconds: 10, exposedToMCP: false),
        CommandSpec(name: "debug.record", summary: "Debug Mode: pause (off) or resume (on) the probes and the sampler; omitted: say which",
                    params: [ParamSpec("state", .string, positional: true, help: "on|off")],
                    timeoutSeconds: 10, exposedToMCP: false),
    ]
    #else
    static let internalSpecs: [CommandSpec] = []
    #endif
}

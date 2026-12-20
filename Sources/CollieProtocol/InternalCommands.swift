/// Debug Mode (#27) is internal: its commands exist only in a build with `COLLIE_INTERNAL` (Package.swift); a
/// distributed build has none of them. There the daemon answers them only when started with `COLLIE_DEBUG=1`, to the
/// user and to any terminal (agents measure Collie themselves); a terminal's files stay in the daemon's debug folder.
/// They are MCP tools too (`debug_why` first: each summary says when to use it), listed by `MCPSchema` only here.
extension Commands {
    #if COLLIE_INTERNAL
    static let internalSpecs: [CommandSpec] = [
        CommandSpec(name: "debug.why", summary: "Debug Mode, start here: what is slow right now in at most 12 lines (bottleneck, agent wait, slowest spans, odd waits, queues, growing memory), each with a span id for debug_trace",
                    params: [ParamSpec("since", .string, help: "Look back this long: 1m, 5m (default), 1h"),
                             ParamSpec("json", .flag, help: "The versioned schema (collie.debug.why, version 1) instead of the summary")],
                    timeoutSeconds: 10, exposedToMCP: true),
        CommandSpec(name: "debug.baseline", summary: "Debug Mode: save a named summary now (p95 per command, memory, fds, slowest spans), then diff it after a change: did it make Collie slower (debug_why is for right now)",
                    params: [ParamSpec("action", .string, positional: true, required: true, help: "save|diff"),
                             ParamSpec("name", .string, positional: true, required: true, help: "Baseline name: letters, digits, . _ -"),
                             ParamSpec("since", .string, help: "Summarize this long back: 5m, 10m (default), 1h"),
                             ParamSpec("json", .flag, help: "With diff: the schema (collie.debug.baseline.diff, version 1) instead of the summary")],
                    timeoutSeconds: 10, exposedToMCP: true),
        CommandSpec(name: "debug.status", summary: "Debug Mode: on or paused, ring fill and drops, counters and gauges; check it when the other debug_* tools return nothing",
                    timeoutSeconds: 10, exposedToMCP: true),
        CommandSpec(name: "debug.top", summary: "Debug Mode: CPU, memory, threads and fds per process now, wall time per subsystem; use it when debug_why says a resource grows",
                    params: [ParamSpec("by", .string, help: "Sort the processes by cpu (default), rss, fds or threads")],
                    timeoutSeconds: 10, exposedToMCP: true),
        CommandSpec(name: "debug.spans", summary: "Debug Mode: recent spans filtered by name, age or length; use it when debug_why's three slowest are not enough",
                    params: [ParamSpec("since", .string, help: "Only spans begun this long ago: 30s, 5m, 1h"),
                             ParamSpec("name", .string, help: "Glob on the span name: cmd.*, loop.*, session.*, ctx.*"),
                             ParamSpec("slow", .string, help: "Only spans longer than this: 500ms, 2s (a bare number is ms)"),
                             ParamSpec("limit", .int, help: "At most this many, the newest (default 200)")],
                    timeoutSeconds: 10, exposedToMCP: true),
        CommandSpec(name: "debug.trace", summary: "Debug Mode: one span id (from debug_why or debug_spans) and every span under it, as a tree: where its time went",
                    params: [ParamSpec("id", .string, positional: true, required: true, help: "Span id (debug spans)")],
                    timeoutSeconds: 10, exposedToMCP: true),
        CommandSpec(name: "debug.samples", summary: "Debug Mode: the 1 Hz series (CPU %, memory, threads, fds, folder sizes); use it for a trend over minutes after debug_why",
                    params: [ParamSpec("since", .string, help: "Only samples this recent: 30s, 10m (default: all kept)")],
                    timeoutSeconds: 10, exposedToMCP: true),
        CommandSpec(name: "debug.record", summary: "Debug Mode: start or stop a redacted record file (one at a time, capped) to measure a run, or pause (off) and resume (on) the probes; see debug_why first",
                    params: [ParamSpec("state", .string, positional: true, help: "start|stop|status|on|off"),
                             ParamSpec("out", .string, help: "With start: write here instead: a new file name in the daemon's debug/ (a terminal), or an absolute path that does not exist (the user)"),
                             ParamSpec("max-mb", .int, help: "With start: stop at this many MB (default 64, at most 1024)"),
                             ParamSpec("ttl", .string, help: "With start: stop after this long (default 1h, at most 24h)")],
                    timeoutSeconds: 10, exposedToMCP: true),
        CommandSpec(name: "debug.export", summary: "Debug Mode: write what the rings hold now to one redacted file (debug/ of the daemon) to attach to a bug",
                    params: [ParamSpec("out", .string, help: "Write here instead: a new file name in the daemon's debug/ (a terminal), or an absolute path that does not exist (the user)")],
                    timeoutSeconds: 30, exposedToMCP: true),
    ]
    #else
    static let internalSpecs: [CommandSpec] = []
    #endif
}

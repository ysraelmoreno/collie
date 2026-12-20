/// Debug Mode (#27) is internal: its commands exist only in a build with `COLLIE_INTERNAL` (Package.swift); a
/// distributed build has none of them. There the daemon answers them only when started with `COLLIE_DEBUG=1`, to the
/// user and to any terminal (agents measure Collie themselves); a terminal's files stay in the daemon's debug folder.
extension Commands {
    #if COLLIE_INTERNAL
    static let internalSpecs: [CommandSpec] = [
        CommandSpec(name: "debug.why", summary: "Debug Mode: what is slow right now, in at most 12 lines: the daemon's bottleneck, the agent's turn wait (apart), the 3 slowest spans, abnormal waits, deep queues, growing memory or fds, each with a span id for debug trace",
                    params: [ParamSpec("since", .string, help: "Look back this long: 1m, 5m (default), 1h"),
                             ParamSpec("json", .flag, help: "The versioned schema (collie.debug.why, version 1) instead of the summary")],
                    timeoutSeconds: 10, exposedToMCP: false),
        CommandSpec(name: "debug.status", summary: "Debug Mode: on or paused, ring sizes and drops, counters and gauges (COLLIE_DEBUG=1 dev daemon)",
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
        CommandSpec(name: "debug.record", summary: "Debug Mode: start or stop a record file (spans, samples, counters as redacted JSON lines, 0600, under the support folder's debug/), or pause (off) and resume (on) the probes; omitted or status: say which",
                    params: [ParamSpec("state", .string, positional: true, help: "start|stop|status|on|off"),
                             ParamSpec("out", .string, help: "With start: write here instead: a new file name in the daemon's debug/ (a terminal), or an absolute path that does not exist (the user)"),
                             ParamSpec("max-mb", .int, help: "With start: stop at this many MB (default 64, at most 1024)"),
                             ParamSpec("ttl", .string, help: "With start: stop after this long (default 1h, at most 24h)")],
                    timeoutSeconds: 10, exposedToMCP: false),
        CommandSpec(name: "debug.export", summary: "Debug Mode: write what the rings hold now (build info, COLLIE_* switch names, spans, samples, counters) to one redacted file to attach to a bug, 0600, under the support folder's debug/",
                    params: [ParamSpec("out", .string, help: "Write here instead: a new file name in the daemon's debug/ (a terminal), or an absolute path that does not exist (the user)")],
                    timeoutSeconds: 30, exposedToMCP: false),
    ]
    #else
    static let internalSpecs: [CommandSpec] = []
    #endif
}

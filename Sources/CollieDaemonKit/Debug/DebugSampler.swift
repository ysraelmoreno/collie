#if COLLIE_INTERNAL
import Foundation
import CollieCore

/// Debug Mode's 1 Hz sampler: where its readings come from. `live` reads this process with the kernel's own calls
/// (`getrusage`, `proc_pidinfo`, `proc_listchildpids`), never by running `ps`; tests inject their own.
struct DebugSources: Sendable {
    var now: @Sendable () -> UInt64
    /// User + system CPU time of this process so far, nanoseconds.
    var cpuNs: @Sendable () -> UInt64
    var resident: @Sendable () -> Int
    var threads: @Sendable () -> Int
    var fds: @Sendable () -> Int
    /// Descendant process count per terminal id.
    var children: @Sendable () async -> [String: Int]
    var dirBytes: @Sendable () -> [String: Int]

    static let dirs = ["results", "state", "attempts", "metrics", "memory"]

    /// `terminals`: each running terminal's PTY pid by terminal id.
    static func live(root: URL, terminals: @escaping @Sendable () async -> [String: pid_t]) -> DebugSources {
        DebugSources(
            now: { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) },
            cpuNs: {
                var u = rusage()
                guard getrusage(RUSAGE_SELF, &u) == 0 else { return 0 }
                func ns(_ t: timeval) -> UInt64 { UInt64(t.tv_sec) * 1_000_000_000 + UInt64(t.tv_usec) * 1_000 }
                return ns(u.ru_utime) + ns(u.ru_stime)
            },
            resident: { taskInfo()?.pti_resident_size.clamped ?? 0 },
            threads: { Int(taskInfo()?.pti_threadnum ?? 0) },
            fds: {
                let pid = getpid(), size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
                guard size > 0 else { return 0 }
                var buf = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride + 16)
                let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &buf, Int32(buf.count * MemoryLayout<proc_fdinfo>.stride))
                return max(Int(got), 0) / MemoryLayout<proc_fdinfo>.stride
            },
            children: {
                var out: [String: Int] = [:]
                for (id, pid) in await terminals() { out[id] = WorkLoop.descendants(of: [pid]).count + 1 }   // + the PTY's own process
                return out
            },
            dirBytes: {
                var out: [String: Int] = [:]
                for d in dirs { out[d] = treeBytes(root.appendingPathComponent(d)) }
                return out
            })
    }

    private static func taskInfo() -> proc_taskinfo? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        return proc_pidinfo(getpid(), PROC_PIDTASKINFO, 0, &info, size) == size ? info : nil
    }

    /// Total size of the regular files under `dir` (0 when it does not exist).
    static func treeBytes(_ dir: URL) -> Int {
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
        var total = 0
        for case let url as URL in e {
            guard let v = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), v.isRegularFile == true else { continue }
            total += v.fileSize ?? 0
        }
        return total
    }
}

private extension UInt64 {
    var clamped: Int { Int(clamping: self) }
}

/// Reads one `DebugSample` per call; CPU % is the CPU time since the last call over the wall time since it. Directory
/// sizes walk the disk, so they are read every `dirEvery` calls and reused in between (the sampler's budget is 1% of
/// one core).
actor DebugSampler {
    let sources: DebugSources
    let dirEvery: Int
    private var last: (cpu: UInt64, wall: UInt64)?
    private var dirs: [String: Int] = [:]
    private var tick = 0

    init(sources: DebugSources, dirEvery: Int = 10) { self.sources = sources; self.dirEvery = max(dirEvery, 1) }

    func sample() async -> DebugSample {
        let wall = sources.now(), cpu = sources.cpuNs()
        let pct = last.map { DebugSample.cpuPercent(cpu: cpu >= $0.cpu ? cpu - $0.cpu : 0, wall: wall >= $0.wall ? wall - $0.wall : 0) } ?? 0
        last = (cpu, wall)
        if tick % dirEvery == 0 { dirs = sources.dirBytes() }
        tick += 1
        return DebugSample(at: wall, cpuPercent: pct, residentBytes: sources.resident(), threads: sources.threads(), fds: sources.fds(),
                           children: await sources.children(), dirBytes: dirs)
    }

    /// Once a second until `alive` says no: a sample into `recorder` while it is on (paused: nothing read).
    func run(into recorder: DebugRecorder, alive: @escaping @Sendable () async -> Bool) async {
        while !Task.isCancelled, await alive() {
            if recorder.isOn {
                let s = await sample()
                recorder.add(s)
                recorder.gauge("terminals", s.children.count)
            }
            await WorkLoop.nap(.seconds(1))
        }
    }
}
#endif

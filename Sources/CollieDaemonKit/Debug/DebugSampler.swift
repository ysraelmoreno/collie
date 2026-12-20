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
    /// Every descendant of this process, read raw (CPU time so far; the sampler turns it into %).
    var processes: @Sendable () async -> [DebugProcReading] = { [] }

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
            resident: { taskInfo(getpid())?.pti_resident_size.clamped ?? 0 },
            threads: { Int(taskInfo(getpid())?.pti_threadnum ?? 0) },
            fds: { fdCount(getpid()) },
            children: {
                var out: [String: Int] = [:]
                for (id, pid) in await terminals() { out[id] = WorkLoop.descendants(of: [pid]).count + 1 }   // + the PTY's own process
                return out
            },
            dirBytes: {
                var out: [String: Int] = [:]
                for d in dirs { out[d] = treeBytes(root.appendingPathComponent(d)) }
                return out
            },
            processes: {
                var owner: [pid_t: String] = [:]
                for (id, pty) in await terminals() { owner[pty] = id; for c in WorkLoop.descendants(of: [pty]) { owner[c] = id } }
                return WorkLoop.descendants(of: [getpid()]).compactMap { pid in
                    guard let t = taskInfo(pid) else { return nil }   // gone since the walk
                    var name = [CChar](repeating: 0, count: 256)
                    let n = proc_name(pid, &name, UInt32(name.count))
                    return DebugProcReading(pid: pid, name: n > 0 ? String(cString: name) : "?", terminal: owner[pid],
                                            cpuNs: machToNs(t.pti_total_user &+ t.pti_total_system),
                                            resident: t.pti_resident_size.clamped, threads: Int(t.pti_threadnum), fds: fdCount(pid))
                }
            })
    }

    private static func taskInfo(_ pid: pid_t) -> proc_taskinfo? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        return proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size ? info : nil
    }

    private static func fdCount(_ pid: pid_t) -> Int {
        let size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
        guard size > 0 else { return 0 }
        var buf = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(size) / MemoryLayout<proc_fdinfo>.stride + 16)
        let got = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &buf, Int32(buf.count * MemoryLayout<proc_fdinfo>.stride))
        return max(Int(got), 0) / MemoryLayout<proc_fdinfo>.stride
    }

    /// `proc_taskinfo`'s CPU times are Mach ticks (nanoseconds only on Intel).
    private static let timebase: (numer: UInt64, denom: UInt64) = {
        var t = mach_timebase_info_data_t()
        mach_timebase_info(&t)
        return (UInt64(t.numer), UInt64(max(t.denom, 1)))
    }()
    private static func machToNs(_ ticks: UInt64) -> UInt64 { ticks / timebase.denom * timebase.numer + ticks % timebase.denom * timebase.numer / timebase.denom }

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

/// One descendant process as the kernel reports it; `cpuNs`: its CPU time so far.
struct DebugProcReading: Sendable {
    var pid: pid_t, name: String, terminal: String?
    var cpuNs: UInt64, resident: Int, threads: Int, fds: Int
}

private extension UInt64 {
    var clamped: Int { Int(clamping: self) }
}

/// Reads one `DebugSample` per call; CPU % is the CPU time since the last call over the wall time since it. Directory
/// sizes walk the disk, so they are read every `dirEvery` calls and reused in between (the sampler's budget is 1% of
/// one core).
actor DebugSampler {
    /// Child processes kept per sample (the biggest by resident memory): the ring's bytes stay bounded.
    static let maxProcs = 64
    let sources: DebugSources
    let dirEvery: Int
    private var last: (cpu: UInt64, wall: UInt64)?
    /// Each child's CPU time at the last sample; only the pids of that sample (pids that left are forgotten).
    private var lastProcCpu: [pid_t: UInt64] = [:]
    private var dirs: [String: Int] = [:]
    private var tick = 0

    init(sources: DebugSources, dirEvery: Int = 10) { self.sources = sources; self.dirEvery = max(dirEvery, 1) }

    func sample() async -> DebugSample {
        let wall = sources.now(), cpu = sources.cpuNs()
        let elapsed = last.map { wall >= $0.wall ? wall - $0.wall : 0 }
        let pct = last.map { DebugSample.cpuPercent(cpu: cpu >= $0.cpu ? cpu - $0.cpu : 0, wall: elapsed ?? 0) } ?? 0
        last = (cpu, wall)
        if tick % dirEvery == 0 { dirs = sources.dirBytes() }
        tick += 1
        let readings = await sources.processes()
        let procs = readings.map { r in
            let before = elapsed == nil ? nil : lastProcCpu[r.pid]
            return DebugProc(pid: Int(r.pid), name: r.name, terminal: r.terminal,
                             cpuPercent: before.map { DebugSample.cpuPercent(cpu: r.cpuNs >= $0 ? r.cpuNs - $0 : 0, wall: elapsed ?? 0) } ?? 0,
                             residentBytes: r.resident, threads: r.threads, fds: r.fds)
        }
        lastProcCpu = Dictionary(readings.map { ($0.pid, $0.cpuNs) }, uniquingKeysWith: { a, _ in a })
        return DebugSample(at: wall, cpuPercent: pct, residentBytes: sources.resident(), threads: sources.threads(), fds: sources.fds(),
                           children: await sources.children(), dirBytes: dirs,
                           procs: procs.count > Self.maxProcs ? Array(procs.sorted { $0.residentBytes > $1.residentBytes }.prefix(Self.maxProcs)) : procs)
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

import Foundation

/// Process-table helpers for owning and cleaning up what tabs launch.
enum ProcessTree {
    struct Info {
        var parent: pid_t
        var terminal: dev_t
        /// The executable's short name (`p_comm`, at most 16 characters).
        var name: String = ""
    }

    /// Every process with its parent and controlling terminal, from one `sysctl(KERN_PROC_ALL)` snapshot.
    static func snapshot() -> [pid_t: Info] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [:] }
        var procs = [kinfo_proc](repeating: kinfo_proc(), count: size / MemoryLayout<kinfo_proc>.stride + 16)
        size = procs.count * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &procs, &size, nil, 0) == 0 else { return [:] }
        var map: [pid_t: Info] = [:]
        for p in procs.prefix(size / MemoryLayout<kinfo_proc>.stride) {
            var comm = p.kp_proc.p_comm
            let name = withUnsafeBytes(of: &comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            map[p.kp_proc.p_pid] = Info(parent: p.kp_eproc.e_ppid, terminal: p.kp_eproc.e_tdev, name: name)
        }
        return map
    }

    static func parents() -> [pid_t: pid_t] { snapshot().mapValues(\.parent) }

    /// The tab whose shell `pid` runs under: `pid` itself or one of its ancestors (at most 12 up) is a tab's shell.
    static func owner(of pid: pid_t, shells: [pid_t: UUID], parent: (pid_t) -> pid_t? = ProcessTree.parent) -> UUID? {
        var current = pid
        for _ in 0..<12 {
            if let tab = shells[current] { return tab }
            guard let up = parent(current), up > 1 else { return nil }
            current = up
        }
        return nil
    }

    /// A process's arguments (`KERN_PROCARGS2`), the executable's name first; nil when they can't be read.
    static func arguments(of pid: pid_t) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        return parseProcArgs(Array(buffer.prefix(size)))
    }

    /// `KERN_PROCARGS2`'s layout: argc, the executable's path, padding NULs, then argc NUL-terminated arguments.
    static func parseProcArgs(_ bytes: [UInt8]) -> [String]? {
        guard bytes.count > 4 else { return nil }
        let argc = Int(bytes.withUnsafeBytes { $0.load(as: Int32.self) })
        var i = 4
        while i < bytes.count, bytes[i] != 0 { i += 1 }   // the executable's path
        while i < bytes.count, bytes[i] == 0 { i += 1 }
        var args: [String] = []
        while args.count < argc, i < bytes.count {
            let start = i
            while i < bytes.count, bytes[i] != 0 { i += 1 }
            args.append(String(decoding: bytes[start..<i], as: UTF8.self))
            i += 1
        }
        return args
    }

    static func parent(_ pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    /// Descendants of `root` that share its controlling terminal, deepest first: what closing a terminal
    /// window ends. Detached daemons started from the tab, such as Claude's background-session daemon, and
    /// everything under them, are left alone.
    static func terminalDescendants(of root: pid_t) -> [pid_t] {
        descendants(of: root, in: snapshot())
    }

    static func descendants(of root: pid_t, in processes: [pid_t: Info]) -> [pid_t] {
        guard let terminal = processes[root]?.terminal else { return [] }
        var children: [pid_t: [pid_t]] = [:]
        for (pid, info) in processes { children[info.parent, default: []].append(pid) }
        var result: [pid_t] = []
        func walk(_ pid: pid_t) {
            for child in children[pid] ?? [] where processes[child]?.terminal == terminal {
                walk(child); result.append(child)
            }
        }
        walk(root)
        return result
    }

    /// Exited but not yet reaped by its parent.
    static func isZombie(_ pid: pid_t) -> Bool {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return false }
        return info.kp_proc.p_stat == SZOMB
    }

    /// When a process started.
    static func startTime(_ pid: pid_t) -> Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
    }

    /// Whether `pid` started at `recorded` (Claude's `procStart`, "Sun Nov 15 23:26:45 2026" in UTC), within 2 s.
    /// No record, or one in another format, counts as a match: only a clear mismatch rejects.
    static func started(_ pid: pid_t, at recorded: String?) -> Bool {
        guard let recorded, let expected = parseProcStart(recorded), let actual = startTime(pid) else { return true }
        return abs(actual.timeIntervalSince(expected)) <= 2
    }

    static func parseProcStart(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter.date(from: text.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }

    /// Direct children of this app: the shells it started for tabs.
    static func ownChildren() -> [pid_t] {
        let me = getpid()
        return parents().compactMap { $0.value == me ? $0.key : nil }
    }
}

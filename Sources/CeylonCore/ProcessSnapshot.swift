import Foundation
import Darwin

enum ProcessSnapshot {
    static func startTime(for pid: Int32) -> TimeInterval? {
        var info = proc_bsdinfo()
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info))) > 0,
              info.pbi_uid == getuid(), info.pbi_status != SZOMB else { return nil }
        return Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000
    }
    static func capture() throws -> [RunningProcessInfo] {
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { throw snapshotError() }
        var pids = [pid_t](repeating: 0, count: Int(count) + 128)
        let used = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        guard used > 0 else { throw snapshotError() }
        // The short form is also readable for other users' processes, such as a command run with sudo.
        var owners: [pid_t: (parent: pid_t, user: uid_t)] = [:]
        for pid in pids.prefix(Int(used)) where pid > 0 {
            var info = proc_bsdshortinfo()
            guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info))) > 0,
                  info.pbsi_status != SZOMB else { continue }
            owners[pid] = (pid_t(info.pbsi_ppid), info.pbsi_uid)
        }
        let user = getuid()
        /// Whether this user runs the process or started it, which leaves out system services.
        func isOurs(_ pid: pid_t) -> Bool {
            var current = pid
            var seen = Set<pid_t>()
            while current > 1, seen.insert(current).inserted, let owner = owners[current] {
                if owner.user == user { return true }
                current = owner.parent
            }
            return false
        }
        var processes: [RunningProcessInfo] = []

        for (pid, owner) in owners.sorted(by: { $0.key > $1.key }) where isOurs(pid) {
            var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            let bytes = path.withUnsafeMutableBytes { proc_pidpath(pid, $0.baseAddress, UInt32($0.count)) }
            // An update can delete a running agent's file, which leaves only the path it was started with.
            guard let executable = bytes > 0 ? String(cString: path)
                    : owner.user == user ? argumentData(for: pid).flatMap(decodeLaunchPath) : nil else { continue }
            let name = (executable as NSString).lastPathComponent
            let arguments = owner.user == user && RunningProcessInfo.needsArguments(executableName: name) ? arguments(for: pid) : []
            var process = RunningProcessInfo(id: pid, parentID: owner.parent,
                                             executablePath: executable, arguments: arguments)
            if let script = process.scriptPath, !script.hasPrefix("/") {
                process.workingDirectory = workingDirectory(for: pid)
            }
            processes.append(process)
        }
        return processes
    }

    static func workingDirectory(for pid: Int32) -> String? {
        var info = proc_vnodepathinfo()
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info))) > 0 else { return nil }
        let path = withUnsafePointer(to: &info.pvi_cdir.vip_path) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        return path.hasPrefix("/") ? path : nil
    }

    private static func arguments(for pid: pid_t) -> [String] {
        argumentData(for: pid).map(decodeArguments) ?? []
    }

    private static func argumentData(for pid: pid_t) -> Data? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size,
              size <= 4 * 1_024 * 1_024 else { return nil }
        var data = [UInt8](repeating: 0, count: size)
        let result = data.withUnsafeMutableBytes { sysctl(&mib, 3, $0.baseAddress, &size, nil, 0) }
        guard result == 0 else { return nil }
        return Data(data.prefix(size))
    }

    /// The executable path in KERN_PROCARGS2, which comes before the arguments.
    static func decodeLaunchPath(_ data: Data) -> String? {
        let path = data.dropFirst(MemoryLayout<Int32>.size).prefix { $0 != 0 }
        return path.isEmpty ? nil : String(decoding: path, as: UTF8.self)
    }

    /// KERN_PROCARGS2 contains argc, executable path, padding, argv, then environment.
    /// Stop at argc: environment variables are never decoded or retained.
    static func decodeArguments(_ data: Data) -> [String] {
        guard data.count >= MemoryLayout<Int32>.size else { return [] }
        let count = data.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard count > 0, count <= 32_768 else { return [] }
        let bytes = [UInt8](data)
        var cursor = MemoryLayout<Int32>.size
        while cursor < bytes.count && bytes[cursor] != 0 { cursor += 1 }
        while cursor < bytes.count && bytes[cursor] == 0 { cursor += 1 }
        var arguments: [String] = []
        for _ in 0..<count {
            let start = cursor
            while cursor < bytes.count && bytes[cursor] != 0 { cursor += 1 }
            guard cursor < bytes.count else { return [] }
            arguments.append(String(decoding: bytes[start..<cursor], as: UTF8.self))
            cursor += 1
        }
        return arguments
    }

    private static func snapshotError() -> Error {
        NSError(domain: "Ceylon.Automation", code: 1, userInfo: [
            NSLocalizedDescriptionKey: String(localized: "macOS couldn’t read running processes. Ceylon will retry automatically.")
        ])
    }
}

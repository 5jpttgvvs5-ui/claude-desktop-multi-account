import Darwin
import Foundation

struct ClaudeProcess {
    let pid: Int
    let executablePath: String
    let arguments: [String]
}

enum ClaudeProfileArgument: Equatable {
    case missing
    case value(String)
    case invalid
}

enum ClaudeLaunchArguments {
    /// Parse argv, not a shell-rendered command string. This preserves spaces and quoting exactly.
    static func profileDirectory(in arguments: [String]) -> ClaudeProfileArgument {
        var values: [String] = []
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--user-data-dir" {
                guard index + 1 < arguments.count, !arguments[index + 1].isEmpty else { return .invalid }
                values.append(arguments[index + 1])
                index += 2
                continue
            }
            if argument.hasPrefix("--user-data-dir=") {
                let value = String(argument.dropFirst("--user-data-dir=".count))
                guard !value.isEmpty else { return .invalid }
                values.append(value)
            }
            index += 1
        }
        guard !values.isEmpty else { return .missing }
        guard values.count == 1 else { return .invalid }
        return .value(values[0])
    }
}

enum ProcessInspector {
    /// Use ps only to enumerate PIDs. Executable paths and argv are read from kernel process APIs,
    /// avoiding lossy parsing of ps's human-readable command column.
    static func claudeProcesses() -> [ClaudeProcess] {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid="]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        guard (try? task.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { return [] }

        let pids = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isWhitespace)
            .compactMap { Int32($0) }

        return pids.compactMap { pid in
            guard let path = executablePath(for: pid),
                  path.hasSuffix("/Contents/MacOS/Claude"),
                  let arguments = processArguments(for: pid) else { return nil }
            return ClaudeProcess(pid: Int(pid), executablePath: path, arguments: arguments)
        }
    }

    private static func executablePath(for pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(PROC_PIDPATHINFO_MAXSIZE))
        let length = buffer.withUnsafeMutableBufferPointer { storage in
            proc_pidpath(pid, storage.baseAddress, UInt32(storage.count))
        }
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

    /// KERN_PROCARGS2 gives argv as NUL-separated byte strings, preserving spaces in arguments.
    private static func processArguments(for pid: Int32) -> [String]? {
        var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        let sizeStatus = mib.withUnsafeMutableBufferPointer { pointer in
            sysctl(pointer.baseAddress, u_int(pointer.count), nil, &size, nil, 0)
        }
        guard sizeStatus == 0, size >= MemoryLayout<Int32>.size else { return nil }

        var bytes = [UInt8](repeating: 0, count: size)
        var received = size
        let readStatus = bytes.withUnsafeMutableBytes { storage in
            mib.withUnsafeMutableBufferPointer { pointer in
                sysctl(pointer.baseAddress, u_int(pointer.count), storage.baseAddress, &received, nil, 0)
            }
        }
        guard readStatus == 0, received >= MemoryLayout<Int32>.size else { return nil }
        bytes = Array(bytes.prefix(received))

        let argc = bytes.withUnsafeBytes {
            Int($0.loadUnaligned(fromByteOffset: 0, as: Int32.self))
        }
        guard argc > 0, argc < 4096 else { return nil }

        var cursor = MemoryLayout<Int32>.size
        // Skip the executable path and zero padding before argv.
        while cursor < bytes.count, bytes[cursor] != 0 { cursor += 1 }
        while cursor < bytes.count, bytes[cursor] == 0 { cursor += 1 }

        var result: [String] = []
        for _ in 0..<argc {
            guard cursor < bytes.count else { return nil }
            let start = cursor
            while cursor < bytes.count, bytes[cursor] != 0 { cursor += 1 }
            guard cursor < bytes.count else { return nil }
            result.append(String(decoding: bytes[start..<cursor], as: UTF8.self))
            cursor += 1
        }
        return result
    }
}

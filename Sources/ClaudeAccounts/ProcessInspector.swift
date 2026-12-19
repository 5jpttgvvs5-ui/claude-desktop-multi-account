import Darwin
import Foundation

struct ClaudeProcess {
    let pid: Int
    let executablePath: String
    let arguments: [String]?
}

struct ProcessListing {
    let pid: Int32
    let command: String
}

enum ClaudeProfileArgument: Equatable {
    case missing
    case value(String)
    case invalid
}

enum ProcessInspectionError: LocalizedError {
    case enumerationFailed
    case malformedProcessList
    case identityUnavailable(Int32)
    case argumentsUnavailable(Int32)

    var errorDescription: String? {
        switch self {
        case .enumerationFailed:
            return "macOS could not enumerate running processes. Claude actions are disabled until process inspection works again."
        case .malformedProcessList:
            return "macOS returned an unreadable process list. Claude actions are disabled until process inspection works again."
        case .identityUnavailable(let pid):
            return "Claude may be running (PID \(pid)), but macOS would not reveal its executable path. Close Claude or retry after permissions are restored."
        case .argumentsUnavailable(let pid):
            return "Claude is running (PID \(pid)), but its launch arguments cannot be verified. Quit that process before changing or launching profiles."
        }
    }
}

enum ClaudeLaunchArguments {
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
    /// A failed process query is an error, never an empty process list.
    static func claudeProcesses() throws -> [ClaudeProcess] {
        let task = Process()
        let pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-axo", "pid=,comm="]
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do { try task.run() } catch { throw ProcessInspectionError.enumerationFailed }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw ProcessInspectionError.enumerationFailed }

        let listings = try parseProcessList(String(decoding: data, as: UTF8.self))
        var result: [ClaudeProcess] = []
        for item in listings where isClaudeCandidate(item.command) {
            guard let path = executablePath(for: item.pid) else {
                if processHasExited(item.pid) { continue }
                throw ProcessInspectionError.identityUnavailable(item.pid)
            }
            guard path.hasSuffix("/Contents/MacOS/Claude") else { continue }
            guard let args = processArguments(for: item.pid) else {
                if processHasExited(item.pid) { continue }
                throw ProcessInspectionError.argumentsUnavailable(item.pid)
            }
            result.append(ClaudeProcess(pid: Int(item.pid), executablePath: path, arguments: args))
        }
        return result
    }

    static func parseProcessList(_ text: String) throws -> [ProcessListing] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw ProcessInspectionError.malformedProcessList }
        var result: [ProcessListing] = []
        for rawLine in trimmed.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            guard let boundary = line.firstIndex(where: \.isWhitespace),
                  let pid = Int32(line[..<boundary]), pid > 0 else {
                throw ProcessInspectionError.malformedProcessList
            }
            let command = line[boundary...].trimmingCharacters(in: .whitespaces)
            guard !command.isEmpty else { throw ProcessInspectionError.malformedProcessList }
            result.append(ProcessListing(pid: pid, command: command))
        }
        guard !result.isEmpty else { throw ProcessInspectionError.malformedProcessList }
        return result
    }

    /// Ignore only a process that disappeared during inspection; other failures stay fail-closed.
    private static func processHasExited(_ pid: Int32) -> Bool {
        if kill(pid, 0) == 0 { return false }
        return errno == ESRCH
    }

    private static func isClaudeCandidate(_ command: String) -> Bool {
        command == "Claude" || command.hasSuffix("/Contents/MacOS/Claude") ||
        URL(fileURLWithPath: command).lastPathComponent == "Claude"
    }

    static func matchesProfile(
        _ process: ClaudeProcess,
        pid: Int,
        executablePath: String,
        dataDirectory: String
    ) -> Bool {
        guard process.pid == pid,
              process.executablePath == URL(fileURLWithPath: executablePath).standardizedFileURL.path,
              let arguments = process.arguments,
              !arguments.contains(where: { $0 == "--type" || $0.hasPrefix("--type=") }) else { return false }
        switch ClaudeLaunchArguments.profileDirectory(in: arguments) {
        case .missing:
            let defaultDirectory = Paths.appSupport + "/Claude"
            return URL(fileURLWithPath: dataDirectory).standardizedFileURL.path ==
                   URL(fileURLWithPath: defaultDirectory).standardizedFileURL.path
        case .value(let actual):
            return URL(fileURLWithPath: actual).standardizedFileURL.path ==
                   URL(fileURLWithPath: dataDirectory).standardizedFileURL.path
        case .invalid:
            return false
        }
    }

    static func hasMisconfiguredProfileArgument(
        _ process: ClaudeProcess,
        executablePath: String,
        dataDirectory: String
    ) -> Bool {
        let expectedExecutable = URL(fileURLWithPath: executablePath).standardizedFileURL.path
        guard process.executablePath == expectedExecutable,
              let arguments = process.arguments,
              !arguments.contains(where: { $0 == "--type" || $0.hasPrefix("--type=") }) else { return false }
        switch ClaudeLaunchArguments.profileDirectory(in: arguments) {
        case .missing:
            let defaultDirectory = Paths.appSupport + "/Claude"
            return URL(fileURLWithPath: dataDirectory).standardizedFileURL.path !=
                   URL(fileURLWithPath: defaultDirectory).standardizedFileURL.path
        case .value(let actual):
            return URL(fileURLWithPath: actual).standardizedFileURL.path !=
                   URL(fileURLWithPath: dataDirectory).standardizedFileURL.path
        case .invalid:
            return true
        }
    }

    static func mayBeUsingProfile(_ process: ClaudeProcess, dataDirectory: String) -> Bool {
        guard process.executablePath.hasSuffix("/Contents/MacOS/Claude") else { return false }
        guard let arguments = process.arguments else { return true }
        guard !arguments.contains(where: { $0 == "--type" || $0.hasPrefix("--type=") }) else { return false }
        switch ClaudeLaunchArguments.profileDirectory(in: arguments) {
        case .missing:
            let defaultDirectory = Paths.appSupport + "/Claude"
            return URL(fileURLWithPath: dataDirectory).standardizedFileURL.path ==
                   URL(fileURLWithPath: defaultDirectory).standardizedFileURL.path
        case .value(let actual):
            return URL(fileURLWithPath: actual).standardizedFileURL.path ==
                   URL(fileURLWithPath: dataDirectory).standardizedFileURL.path
        case .invalid:
            return true
        }
    }

    private static func executablePath(for pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = buffer.withUnsafeMutableBufferPointer { storage in
            proc_pidpath(pid, storage.baseAddress, UInt32(storage.count))
        }
        guard length > 0 else { return nil }
        return String(cString: buffer)
    }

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

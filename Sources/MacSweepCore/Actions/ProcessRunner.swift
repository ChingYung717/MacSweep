import Darwin
import Foundation

public struct ProcessResult: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }

    public var wasCancelled: Bool { exitCode == -2 }
    var completionUnconfirmed: Bool { exitCode == -4 }

    public var succeeded: Bool {
        exitCode == 0
    }
}

public enum ProcessRunner {
    /// Runs an owned process group and captures its output without blocking on inherited pipes.
    public static func run(
        executable: String,
        arguments: [String],
        environment: [String: String]? = nil,
        stdinData: Data? = nil,
        timeout: TimeInterval = 60
    ) -> ProcessResult {
        run(executable: executable, arguments: arguments, environment: environment, stdinData: stdinData,
            deadlineAfter: timeout.isFinite ? max(0, timeout) : 60)
    }

    /// Finder and Authorization Services can execute work outside the caller's process group.
    /// Once dispatched, wait for the launcher to report completion instead of killing the waiter.
    static func runDelegated(executable: String, arguments: [String], stdinData: Data? = nil) -> ProcessResult {
        run(executable: executable, arguments: arguments, environment: nil, stdinData: stdinData,
            deadlineAfter: nil)
    }

    private static func run(
        executable: String,
        arguments: [String],
        environment: [String: String]?,
        stdinData: Data?,
        deadlineAfter: TimeInterval?
    ) -> ProcessResult {
        if executable.isEmpty || executable.contains("\0")
            || arguments.contains(where: { $0.contains("\0") })
            || (environment?.contains(where: { $0.key.contains("\0") || $0.value.contains("\0") }) ?? false) {
            return ProcessResult(exitCode: -1, stdout: "", stderr: "Invalid NUL byte in process invocation")
        }

        guard !Task.isCancelled else {
            return ProcessResult(exitCode: -2, stdout: "", stderr: "Process cancelled")
        }
        let outPipe = Pipe()
        let errPipe = Pipe()
        let inPipe = stdinData.map { _ in Pipe() }
        let output = outPipe.fileHandleForReading
        let errors = errPipe.fileHandleForReading
        var input = inPipe?.fileHandleForWriting
        defer {
            try? output.close()
            try? errors.close()
            try? input?.close()
        }

        let handles = [output, errors] + (input.map { [$0] } ?? [])
        for handle in handles {
            if fcntl(handle.fileDescriptor, F_SETFL, O_NONBLOCK) == -1 {
                return ProcessResult(exitCode: -1, stdout: "", stderr: "Could not configure process pipes")
            }
        }
        if let input, fcntl(input.fileDescriptor, F_SETNOSIGPIPE, 1) == -1 {
            return ProcessResult(exitCode: -1, stdout: "", stderr: "Could not configure process stdin")
        }

        var pid: pid_t = 0
        let spawnStatus = spawn(
            pid: &pid, executable: executable, arguments: arguments, environment: environment,
            stdin: inPipe?.fileHandleForReading.fileDescriptor,
            stdout: outPipe.fileHandleForWriting.fileDescriptor, stderr: errPipe.fileHandleForWriting.fileDescriptor
        )
        guard spawnStatus == 0 else {
            return ProcessResult(exitCode: -1, stdout: "", stderr: String(cString: strerror(spawnStatus)))
        }
        try? outPipe.fileHandleForWriting.close()
        try? errPipe.fileHandleForWriting.close()
        try? inPipe?.fileHandleForReading.close()

        let maxOutputBytes = 32 * 1024 * 1024
        let clock = ProcessInfo.processInfo
        let deadline = deadlineAfter.map { clock.systemUptime + $0 }
        var child = siginfo_t()
        var shouldReap = true
        defer {
            if shouldReap {
                while waitpid(pid, nil, 0) < 0 && errno == EINTR {}
            }
        }
        var drainDeadline: TimeInterval?
        var stdout = Data()
        var stderr = Data()
        var inputOffset = 0
        var outputOpen = true
        var errorOpen = true
        var outputLimitExceeded = false
        var buffer = [UInt8](repeating: 0, count: 32_768)

        func drain(_ fd: Int32, into data: inout Data) -> Bool {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count > 0 {
                let available = maxOutputBytes - data.count
                data.append(contentsOf: buffer.prefix(min(count, available)))
                if count > available { outputLimitExceeded = true }
                return true
            }
            return count < 0 && (errno == EINTR || errno == EAGAIN)
        }

        while true {
            let now = clock.systemUptime
            if child.si_pid == 0, waitid(P_PID, id_t(pid), &child, WEXITED | WNOHANG | WNOWAIT) < 0, errno != EINTR {
                // The wait status is unavailable. Avoid signalling a PID whose ownership is now uncertain.
                shouldReap = false
                return ProcessResult(exitCode: -4, stdout: "", stderr: "Process completion could not be confirmed")
            }
            let running = child.si_pid == 0
            if let deadline, Task.isCancelled || now >= deadline || outputLimitExceeded {
                // Keep the group leader waitable until signalling so its PID cannot be reused.
                _ = kill(-pid, SIGKILL)
                let cancelled = Task.isCancelled
                let reason = cancelled ? "Process cancelled"
                    : (now >= deadline ? "Process timed out" : "Process output limit exceeded")
                // A process stuck in kernel I/O can take time to exit even after SIGKILL.
                // Reap it separately so the caller's timeout remains bounded.
                let stoppedPID = pid
                shouldReap = false
                DispatchQueue.global(qos: .utility).async {
                    while waitpid(stoppedPID, nil, 0) < 0 && errno == EINTR {}
                }
                return ProcessResult(
                    exitCode: cancelled ? -2 : -3,
                    stdout: String(decoding: stdout, as: UTF8.self),
                    stderr: String(decoding: stderr, as: UTF8.self) + "\n" + reason
                )
            }

            if !running {
                if drainDeadline == nil { drainDeadline = now + 0.25 }
                if !outputOpen && !errorOpen { break }
                // A surviving descendant can inherit both pipe writers from the child.
                if let drainDeadline, now >= drainDeadline { break }
            }

            if outputOpen { outputOpen = drain(output.fileDescriptor, into: &stdout) }
            if errorOpen { errorOpen = drain(errors.fileDescriptor, into: &stderr) }

            if let writer = input, let stdinData {
                let count = stdinData.withUnsafeBytes { bytes -> Int in
                    guard let base = bytes.baseAddress, inputOffset < bytes.count else { return 0 }
                    return Darwin.write(writer.fileDescriptor, base.advanced(by: inputOffset), bytes.count - inputOffset)
                }
                if count > 0 { inputOffset += count }
                if inputOffset == stdinData.count || !running || (count < 0 && errno != EINTR && errno != EAGAIN) {
                    try? writer.close()
                    input = nil
                }
            }

            var fds = [
                pollfd(fd: outputOpen ? output.fileDescriptor : -1, events: Int16(POLLIN), revents: 0),
                pollfd(fd: errorOpen ? errors.fileDescriptor : -1, events: Int16(POLLIN), revents: 0),
                pollfd(fd: input?.fileDescriptor ?? -1, events: Int16(POLLOUT), revents: 0)
            ]
            _ = poll(&fds, nfds_t(fds.count), 20)
        }

        return ProcessResult(
            exitCode: child.si_code == CLD_EXITED ? child.si_status : -4,
            stdout: String(decoding: stdout, as: UTF8.self),
            stderr: String(decoding: stderr, as: UTF8.self)
        )
    }

    private static func spawn(
        pid: inout pid_t, executable: String, arguments: [String], environment: [String: String]?,
        stdin: Int32?, stdout: Int32, stderr: Int32
    ) -> Int32 {
        var actions: posix_spawn_file_actions_t?
        var attributes: posix_spawnattr_t?
        let actionsStatus = posix_spawn_file_actions_init(&actions)
        guard actionsStatus == 0 else { return actionsStatus }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let attributesStatus = posix_spawnattr_init(&attributes)
        guard attributesStatus == 0 else { return attributesStatus }
        defer { posix_spawnattr_destroy(&attributes) }

        let setup = [
            posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)),
            posix_spawnattr_setpgroup(&attributes, 0),
            stdin.map { posix_spawn_file_actions_adddup2(&actions, $0, STDIN_FILENO) }
                ?? posix_spawn_file_actions_addinherit_np(&actions, STDIN_FILENO),
            posix_spawn_file_actions_adddup2(&actions, stdout, STDOUT_FILENO),
            posix_spawn_file_actions_adddup2(&actions, stderr, STDERR_FILENO),
        ]
        if let error = setup.first(where: { $0 != 0 }) { return error }

        let inherited = ProcessInfo.processInfo.environment.merging(environment ?? [:]) { _, override in override }
        var argv = ([executable] + arguments).map { strdup($0) }
        var envp = inherited.map { strdup("\($0.key)=\($0.value)") }
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        guard !argv.contains(nil), !envp.contains(nil) else { return ENOMEM }
        argv.append(nil)
        envp.append(nil)
        return posix_spawn(&pid, executable, &actions, &attributes, &argv, &envp)
    }

    /// POSIX single-quote escaping: `'foo'bar'` -> `'foo'\''bar'`.
    public static func posixQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Escapes a string literal for embedding inside an AppleScript double-quoted string.
    /// Note: For strings that may contain CR/LF (e.g. `Icon\r`), prefer `appleScriptExpression(_:)`.
    public static func appleScriptEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Produces a complete AppleScript string expression preserving literal `\r` and `\n`
    /// (AppleScript compiler otherwise silently normalizes raw `\r` inside quotes into `\n`).
    public static func appleScriptExpression(_ value: String) -> String {
        var parts: [String] = []
        var buffer = ""

        func flushBuffer() {
            if !buffer.isEmpty || parts.isEmpty {
                parts.append("\"\(appleScriptEscape(buffer))\"")
                buffer = ""
            }
        }

        for scalar in value.unicodeScalars {
            if scalar == "\r" {
                if !buffer.isEmpty { flushBuffer() }
                parts.append("return")
            } else if scalar == "\n" {
                if !buffer.isEmpty { flushBuffer() }
                parts.append("linefeed")
            } else {
                buffer.unicodeScalars.append(scalar)
            }
        }
        if !buffer.isEmpty || parts.isEmpty {
            flushBuffer()
        }
        return parts.joined(separator: " & ")
    }
}

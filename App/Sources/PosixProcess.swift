import Darwin
import Foundation

/// Minimal `posix_spawn` wrapper (Foundation.Process is unavailable on iOS). stdout and stderr are
/// merged into one pipe; stdin is /dev/null.
final class PosixProcess: @unchecked Sendable {
    let pid: pid_t
    let output: AsyncStream<Data>

    private let lock = NSLock()
    private var status: Int32?
    private var waiters: [CheckedContinuation<Int32, Never>] = []

    struct SpawnError: LocalizedError {
        let code: Int32
        let path: String
        var errorDescription: String? {
            "posix_spawn(\(path)) failed: \(String(cString: strerror(code))) (\(code))"
        }
    }

    init(executable: String, arguments: [String], environment: [String: String], directory: String?) throws {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { throw SpawnError(code: errno, path: "pipe") }
        let readFD = fds[0], writeFD = fds[1]

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, writeFD, 1)
        posix_spawn_file_actions_adddup2(&actions, writeFD, 2)
        posix_spawn_file_actions_addclose(&actions, readFD)
        posix_spawn_file_actions_addclose(&actions, writeFD)
        // The SDK marks `posix_spawn_file_actions_addchdir_np` unavailable on iOS, but libSystem exports it.
        var previousDirectory: String?
        if let directory {
            typealias AddChdir = @convention(c) (UnsafeMutablePointer<posix_spawn_file_actions_t?>, UnsafePointer<CChar>) -> Int32
            if let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "posix_spawn_file_actions_addchdir_np") {
                _ = unsafeBitCast(symbol, to: AddChdir.self)(&actions, directory)
            } else {
                previousDirectory = FileManager.default.currentDirectoryPath
                FileManager.default.changeCurrentDirectoryPath(directory)
            }
        }
        defer {
            if let previousDirectory { FileManager.default.changeCurrentDirectoryPath(previousDirectory) }
        }

        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = environment.sorted { $0.key < $1.key }.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }

        var pid: pid_t = 0
        let rc = posix_spawn(&pid, executable, &actions, nil, argv, envp)
        close(writeFD)
        guard rc == 0 else {
            close(readFD)
            throw SpawnError(code: rc, path: executable)
        }
        self.pid = pid

        output = AsyncStream { continuation in
            DispatchQueue.global(qos: .utility).async {
                var buffer = [UInt8](repeating: 0, count: 16 * 1024)
                while true {
                    let count = read(readFD, &buffer, buffer.count)
                    if count > 0 {
                        continuation.yield(Data(buffer[0 ..< count]))
                    } else if count < 0, errno == EINTR {
                        continue
                    } else {
                        break
                    }
                }
                close(readFD)
                continuation.finish()
            }
        }

        DispatchQueue.global(qos: .utility).async { [self] in
            var raw: Int32 = 0
            while waitpid(pid, &raw, 0) < 0, errno == EINTR {}
            let waiting = lock.withLock { () -> [CheckedContinuation<Int32, Never>] in
                status = raw
                defer { waiters.removeAll() }
                return waiters
            }
            waiting.forEach { $0.resume(returning: raw) }
        }
    }

    /// Raw `wait` status; use `exitDescription` for display.
    func waitStatus() async -> Int32 {
        await withCheckedContinuation { continuation in
            let done = lock.withLock { () -> Int32? in
                if let status { return status }
                waiters.append(continuation)
                return nil
            }
            if let done { continuation.resume(returning: done) }
        }
    }

    static func describe(_ status: Int32) -> String {
        let signal = status & 0x7F
        return signal == 0 ? "exit \((status >> 8) & 0xFF)" : "signal \(signal)"
    }

    static func exitCode(_ status: Int32) -> Int32? {
        status & 0x7F == 0 ? (status >> 8) & 0xFF : nil
    }

    func terminate(graceSeconds: Double = 2) {
        kill(pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + graceSeconds) { [self] in
            if lock.withLock({ status }) == nil {
                kill(pid, SIGKILL)
            }
        }
    }

    /// Runs to completion, returning the merged output and exit code.
    static func run(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String],
        directory: String? = nil,
        timeout: TimeInterval = 120,
        onOutput: (@Sendable (String) -> Void)? = nil
    ) async throws -> (code: Int32?, output: String) {
        let process = try PosixProcess(executable: executable, arguments: arguments, environment: environment, directory: directory)
        let watchdog = DispatchWorkItem { process.terminate(graceSeconds: 1) }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        var collected = ""
        for await chunk in process.output {
            let text = String(decoding: chunk, as: UTF8.self)
            collected += text
            onOutput?(text)
        }
        let status = await process.waitStatus()
        watchdog.cancel()
        return (exitCode(status), collected)
    }
}

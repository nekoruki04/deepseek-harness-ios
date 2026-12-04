import Foundation
import SwiftUI
import SwiptermKernel
import SwiptermKit

/// Owns the Linux VM lifecycle: first-launch image download → root disk build → boot →
/// start `dsh web` inside the guest → hand the tokenized URL to the WebView.
@MainActor
final class AppModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case downloading(received: Int64, total: Int64?)
        case extracting(Double)
        case booting
        case preparingFiles
        case preparingNative
        case startingServer
        case ready(URL)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var log = ""
    @Published var showTerminal = false
    @Published var showLog = false
    @Published var showSettings = false
    @Published private(set) var workspaceStatus: WorkspaceFiles.Status = .pending
    /// Runtime currently in use (may differ from the setting when native mode fell back to the VM).
    @Published private(set) var activeMode: RuntimeMode = .vm
    /// Why native mode was skipped on the last start, if it was.
    @Published private(set) var nativeFallbackReason: String?
    private var nativeProcess: PosixProcess?

    let startup = StartupClock()

    @Published private(set) var runtime: LinuxRuntime?
    private var serverProcess: LinuxProcess?
    private var serverTerminal: LinuxTerminal?
    private var serverGeneration = 0
    private var started = false
    private var running = false

    private static let maxLogLength = 200_000

    // MARK: Lifecycle

    func start() async {
        guard !started else { return }
        started = true
        await run()
    }

    func retry() {
        Task { await run() }
    }

    private func run() async {
        guard !running else { return }
        running = true
        defer { running = false }
        startup.begin()
        do {
            if RuntimeSettings.shared.effectiveMode == .native {
                do {
                    try await startNative()
                    return
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    nativeFallbackReason = error.localizedDescription
                    appendLog("\n[dsh-ios] Native mode unavailable: \(error.localizedDescription)\n[dsh-ios] Falling back to the Linux VM.\n")
                }
            } else {
                nativeFallbackReason = nil
            }
            activeMode = .vm
            try await ensureImage()
            try await bootIfNeeded()
            try await startServer()
        } catch is CancellationError {
            startup.complete()
            phase = .failed(L10n.text("Cancelled"))
        } catch {
            startup.complete()
            appendLog("\n[dsh-ios] ERROR: \(error.localizedDescription)\n")
            phase = .failed(error.localizedDescription)
        }
    }

    func scenePhaseChanged(_ scenePhase: ScenePhase) {
        BackgroundKeepAlive.shared.scenePhaseChanged(scenePhase, runtime: runtime)
    }

    // MARK: Root image

    var isImageInstalled: Bool {
        LinuxRootImage.isInstalled(at: Paths.rootImage)
    }

    private func ensureImage() async throws {
        let root = Paths.rootImage
        if LinuxRootImage.isInstalled(at: root) {
            return
        }
        startup.enter(L10n.text("Downloading Linux image…"))
        let fm = FileManager.default
        try? fm.removeItem(at: root)
        try fm.createDirectory(at: Paths.downloads, withIntermediateDirectories: true)
        let archive = Paths.downloads.appendingPathComponent("rootfs.tar.gz")
        if !fm.fileExists(atPath: archive.path) {
            let partial = archive.appendingPathExtension("partial")
            try? fm.removeItem(at: partial)
            let url = Config.rootfsURL
            phase = .downloading(received: 0, total: nil)
            appendLog("[dsh-ios] Downloading Linux image: \(url.absoluteString)\n")
            let response = try await HTTPClient.download(from: url, to: partial) { [weak self] written, total in
                Task { @MainActor in
                    self?.phase = .downloading(received: written, total: total)
                }
            }
            guard (200 ..< 300).contains(response.statusCode) else {
                try? fm.removeItem(at: partial)
                throw AppError.http(response.statusCode)
            }
            try fm.moveItem(at: partial, to: archive)
        }
        startup.enter(L10n.text("Installing Linux image…"))
        phase = .extracting(0)
        appendLog("[dsh-ios] Building root disk…\n")
        do {
            let builder = try LinuxRootImageBuilder(root: root)
            try await builder.add(.archive(at: archive)) { [weak self] fraction in
                Task { @MainActor in
                    self?.phase = .extracting(fraction)
                }
            }
            try await builder.finish()
        } catch {
            try? fm.removeItem(at: root)
            throw error
        }
        try? fm.removeItem(at: archive)
        appendLog("[dsh-ios] Root disk ready.\n")
    }

    /// Deletes the installed Linux image (and any partial download) so it is fetched again.
    func resetImage() {
        shutdown()
        try? FileManager.default.removeItem(at: Paths.rootImage)
        try? FileManager.default.removeItem(at: Paths.downloads)
        phase = .idle
        log = ""
        retry()
    }

    // MARK: VM

    private func bootIfNeeded() async throws {
        if runtime != nil {
            return
        }
        startup.enter(L10n.text("Booting Linux…"))
        phase = .booting
        appendLog("[dsh-ios] Booting Linux (JIT: \(LinuxRuntime.isJITPrepared ? "on" : "off"))…\n")
        let configuration = LinuxRuntime.Configuration(
            root: Paths.rootImage,
            kernel: .native(.swipterm),
            hostname: Config.hostname,
            forwarding: [LinuxPort(.tcp, Config.webPort): true],
            consoleOutput: { [weak self] data in
                let text = String(decoding: data, as: UTF8.self)
                Task { @MainActor in
                    self?.appendLog(text)
                }
            },
            haltHandler: { [weak self] reason in
                Task { @MainActor in
                    self?.runtimeHalted(reason)
                }
            }
        )
        let booted = try await LinuxRuntime.boot(configuration) { runtime in
            try await runtime.fileSystem.writeFile(
                "/etc/hostname",
                contents: Data("\(Config.hostname)\n".utf8),
                permissions: 0o644
            )
        }
        runtime = booted
        BackgroundKeepAlive.shared.attach(runtime: booted)
        startup.enter(L10n.text("Waiting for Linux…"))
        try await booted.waitReady(timeout: 15 * 60)
        appendLog("[dsh-ios] Linux is ready.\n")
        startup.enter(L10n.text("Mounting workspace…"))
        let status = await WorkspaceFiles.attach(
            to: booted,
            log: { [weak self] text in Task { @MainActor in self?.appendLog(text) } },
            progress: { [weak self] status in
                Task { @MainActor in
                    self?.workspaceStatus = status
                    if status == .migrating { self?.phase = .preparingFiles }
                }
            }
        )
        workspaceStatus = status
    }

    private func runtimeHalted(_ reason: LinuxRuntime.HaltReason) {
        appendLog("\n[dsh-ios] Linux halted: \(reason)\n")
        runtime = nil
        BackgroundKeepAlive.shared.attach(runtime: nil)
        serverProcess = nil
        serverTerminal = nil
        if case .ready = phase {
            phase = .failed(L10n.text("Linux halted"))
        }
    }

    func shutdown() {
        stopNative()
        serverTerminal?.close()
        serverTerminal = nil
        serverProcess = nil
        if let runtime {
            self.runtime = nil
            BackgroundKeepAlive.shared.attach(runtime: nil)
            Task.detached {
                runtime.shutdown()
            }
        }
    }

    // MARK: dsh server

    private func startServer() async throws {
        guard let runtime else {
            throw AppError.notRunning
        }
        startup.enter(L10n.text("Starting DeepSeek Harness…"))
        phase = .startingServer
        serverGeneration += 1
        let generation = serverGeneration
        appendLog("[dsh-ios] Starting dsh web…\n")
        let terminal = try runtime.makeTerminal(size: LinuxTerminal.Size(columns: 200, rows: 50))
        let process: LinuxProcess
        do {
            process = try await runtime.spawn(LinuxProcess.Configuration(
                executablePath: Config.serverCommand,
                arguments: [],
                environment: [
                    "PATH": Config.guestPath,
                    "HOME": "/root",
                    "LANG": "C.UTF-8",
                    "TERM": "dumb",
                    "NO_COLOR": "1",
                    "NODE_ENV": "production",
                    "NODE_COMPILE_CACHE": Config.compileCachePath,
                    "TZ": TimeZone.current.identifier,
                    "DSH_IOS_PORT": String(Config.webPort),
                    "DSH_IOS_JIT": LinuxRuntime.isJITPrepared ? "on" : "off",
                ],
                workingDirectory: "/root",
                standardInput: .terminal(terminal),
                standardOutput: .terminal(terminal),
                standardError: .terminal(terminal)
            ))
        } catch {
            terminal.close()
            throw error
        }
        serverTerminal = terminal
        serverProcess = process

        Task.detached { [weak self] in
            var buffer = ""
            var announced = false
            for await chunk in terminal.output {
                let text = String(decoding: chunk, as: UTF8.self)
                await self?.appendLog(text)
                guard !announced else { continue }
                buffer += text
                if let url = ServerOutput.launchURL(in: buffer) {
                    announced = true
                    await self?.serverReady(url, generation: generation)
                } else if buffer.count > 64_000 {
                    buffer = String(buffer.suffix(4_000))
                }
            }
        }
        Task.detached { [weak self] in
            let termination = await process.termination
            await self?.serverExited(termination, generation: generation)
        }
    }

    private func serverReady(_ url: URL, generation: Int) {
        guard generation == serverGeneration else { return }
        appendLog("[dsh-ios] dsh web is listening: \(url.host ?? ""):\(url.port ?? 0)\n")
        startup.complete()
        appendLog("[dsh-ios] startup timings:\n\(startup.summary)\n")
        phase = .ready(url)
    }

    private func serverExited(_ termination: LinuxProcess.Termination, generation: Int) {
        guard generation == serverGeneration else { return }
        appendLog("\n[dsh-ios] dsh exited: \(termination)\n")
        serverProcess = nil
        serverTerminal?.close()
        serverTerminal = nil
        phase = .failed(AppError.serverExited("\(termination)").localizedDescription)
    }

    // MARK: Native (jailbreak) mode

    var canControlServer: Bool { runtime != nil || nativeProcess != nil }

    private func stopNative() {
        serverGeneration += 1
        nativeProcess?.terminate()
        nativeProcess = nil
    }

    private func startNative() async throws {
        startup.enter(L10n.text("Preparing native runtime…"))
        phase = .preparingNative
        nativeFallbackReason = nil
        appendLog("[dsh-ios] Native mode: \(JailbreakEnvironment.current.detail)\n")
        let node: NativeRuntime.Node
        switch await NativeRuntime.probeNode(override: RuntimeSettings.shared.nodePath) {
        case let .success(found): node = found
        case let .failure(failure): throw failure
        }
        appendLog("[dsh-ios] Native: node \(node.version) at \(node.path)\n")
        let sink: @Sendable (String) -> Void = { [weak self] text in
            Task { @MainActor in self?.appendLog(text) }
        }
        try await NativeRuntime.installIfNeeded(node: node, version: Config.dshVersion, log: sink)
        serverGeneration += 1
        let generation = serverGeneration
        startup.enter(L10n.text("Starting DeepSeek Harness…"))
        appendLog("[dsh-ios] Native: starting dsh web…\n")
        phase = .startingServer
        let process = try NativeRuntime.startServer(node: node, port: Config.webPort)
        nativeProcess = process
        activeMode = .native
        Task.detached { [weak self] in
            var buffer = ""
            var announced = false
            for await chunk in process.output {
                let text = String(decoding: chunk, as: UTF8.self)
                await self?.appendLog(text)
                guard !announced else { continue }
                buffer += text
                if let url = ServerOutput.launchURL(in: buffer) {
                    announced = true
                    await self?.serverReady(url, generation: generation)
                } else if buffer.count > 64_000 {
                    buffer = String(buffer.suffix(4_000))
                }
            }
        }
        Task.detached { [weak self] in
            let status = await process.waitStatus()
            await self?.nativeExited(PosixProcess.describe(status), generation: generation)
        }
    }

    private func nativeExited(_ description: String, generation: Int) {
        guard generation == serverGeneration else { return }
        appendLog("\n[dsh-ios] dsh exited: \(description)\n")
        nativeProcess = nil
        phase = .failed(AppError.serverExited(description).localizedDescription)
    }

    /// Applies a changed runtime mode / node path: stops whatever is running and starts again.
    func restartRuntime() {
        stopNative()
        shutdown()
        started = true
        phase = .idle
        retry()
    }

    func restartServer() {
        if activeMode == .native, nativeProcess != nil || runtime == nil {
            restartRuntime()
            return
        }
        startup.begin()
        serverGeneration += 1
        if let process = serverProcess {
            try? process.send(.kill)
        }
        serverProcess = nil
        serverTerminal?.close()
        serverTerminal = nil
        Task {
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
                if runtime == nil {
                    await run()
                } else {
                    try await startServer()
                }
            } catch {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: Shell sessions

    func openShell(columns: UInt16, rows: UInt16) async throws -> (LinuxTerminal, LinuxProcess) {
        guard let runtime else {
            throw AppError.notRunning
        }
        let terminal = try runtime.makeTerminal(size: LinuxTerminal.Size(columns: columns, rows: rows))
        do {
            let process = try await runtime.login(user: "root", on: terminal, environment: [
                "TERM": "xterm-256color",
                "COLORTERM": "truecolor",
                "LANG": "C.UTF-8",
                "TZ": TimeZone.current.identifier,
            ])
            return (terminal, process)
        } catch {
            terminal.close()
            throw error
        }
    }

    // MARK: Log

    func appendLog(_ text: String) {
        log += text
        if log.count > Self.maxLogLength {
            log = String(log.suffix(Self.maxLogLength / 2))
        }
        if text.contains("phase:") {
            noteGuestPhases(in: text)
        }
    }

    private func noteGuestPhases(in text: String) {
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = String(raw)
            guard let range = line.range(of: "phase: ") else { continue }
            let token = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if token.hasPrefix("prepare") {
                startup.enter(L10n.text("Preparing Node…"))
            } else if token.hasPrefix("node") {
                startup.enter(L10n.text("Starting Node (dsh web)…"))
            }
        }
    }
}

enum ServerOutput {
    /// `dsh web` prints `dsh web: http://127.0.0.1:3080/?token=…` once it listens.
    static func launchURL(in text: String) -> URL? {
        let cleaned = stripANSI(text)
        guard let range = cleaned.range(of: #"dsh web: (https?://[^\s]+)"#, options: .regularExpression) else {
            return nil
        }
        let match = cleaned[range].dropFirst("dsh web: ".count)
        return URL(string: String(match))
    }

    static func stripANSI(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
    }
}

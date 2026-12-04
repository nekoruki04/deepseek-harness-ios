import Foundation

/// "Native" mode (jailbreak only): run `dsh web` directly on iOS with a jailbreak Node.js, no VM.
///
/// There is no Landlock/bubblewrap sandbox in this mode: tools and the terminal run as the
/// device user on the real device. dsh is installed with npm into a prefix under the jailbreak
/// root the first time native mode starts.
enum NativeRuntime {
    /// dsh's `engines.node`: `^24.22.3 || >=26.13.1`.
    static let minimumNodeDescription = "24.22.3"

    enum Failure: LocalizedError {
        case nodeMissing
        case nodeTooOld(String)
        case npmMissing
        case installFailed(Int32?, String)
        case entryMissing
        case spawn(String)

        var errorDescription: String? {
            switch self {
            case .nodeMissing:
                L10n.format("Node.js was not found. Install a Node.js %@+ build for your jailbreak (the Procursus nodejs package is too old or missing) or set its path in Settings.", NativeRuntime.minimumNodeDescription)
            case let .nodeTooOld(version):
                L10n.format("Node.js %@ is too old: dsh needs 24.22.3 or newer (24.x), or 26.13.1+.", version)
            case .npmMissing:
                L10n.text("npm was not found next to Node.js, so dsh cannot be installed.")
            case let .installFailed(code, tail):
                L10n.format("Installing dsh with npm failed (exit %@). %@", code.map(String.init) ?? "?", tail)
            case .entryMissing:
                L10n.text("The installed dsh package has no launcher script.")
            case let .spawn(message):
                message
            }
        }
    }

    struct Node: Equatable {
        let path: String
        let version: String

        /// Flags the repos1tory node-ios build needs (W^X JIT patch + VA-limited wasm).
        var extraArguments: [String] {
            path.contains("node-ios") ? ["--predictable", "--single-threaded", "--disable-wasm-trap-handler"] : []
        }
    }

    // MARK: Paths

    static var environment: JailbreakEnvironment { .current }

    /// npm prefix where `@deepseek-ai/dsh` is installed.
    static var installPrefix: URL {
        URL(fileURLWithPath: environment.path("var/mobile/Library/DSH-native"), isDirectory: true)
    }

    static var homeDirectory: URL { installPrefix.appendingPathComponent("home", isDirectory: true) }
    static var tempDirectory: URL { installPrefix.appendingPathComponent("tmp", isDirectory: true) }

    static var packageDirectory: URL {
        installPrefix.appendingPathComponent("lib/node_modules/@deepseek-ai/dsh", isDirectory: true)
    }

    static func searchPath() -> String {
        let env = environment
        var entries = [
            installPrefix.appendingPathComponent("bin").path,
            env.path("usr/local/bin"), env.path("usr/bin"), env.path("bin"),
            env.path("usr/local/sbin"), env.path("usr/sbin"), env.path("sbin"),
        ]
        entries += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        return entries.joined(separator: ":")
    }

    // MARK: Node discovery

    static func nodeCandidates(override: String) -> [String] {
        let env = environment
        var list: [String] = []
        let trimmed = override.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { list.append(trimmed) }
        list += [
            env.path("usr/bin/node"),
            env.path("usr/local/bin/node"),
            env.path("usr/lib/node-ios/node"),
            env.path("opt/nodejs/bin/node"),
            "/usr/local/bin/node",
        ]
        var seen = Set<String>()
        return list.filter { FileManager.default.isExecutableFile(atPath: $0) && seen.insert($0).inserted }
    }

    static func probeNode(override: String) async -> Result<Node, Failure> {
        var tooOld: String?
        for path in nodeCandidates(override: override) {
            guard let result = try? await PosixProcess.run(
                path, ["--version"],
                environment: ["PATH": searchPath(), "HOME": homeDirectory.path],
                timeout: 20
            ), result.code == 0 else { continue }
            let version = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let clean = version.hasPrefix("v") ? String(version.dropFirst()) : version
            if satisfiesEngines(clean) {
                return .success(Node(path: path, version: clean))
            }
            tooOld = tooOld ?? clean
        }
        if let tooOld { return .failure(.nodeTooOld(tooOld)) }
        return .failure(.nodeMissing)
    }

    /// `^24.22.3 || >=26.13.1`
    static func satisfiesEngines(_ version: String) -> Bool {
        let parts = version.split(whereSeparator: { !$0.isNumber }).prefix(3).compactMap { Int($0) }
        guard parts.count == 3 else { return false }
        let v = (parts[0], parts[1], parts[2])
        func ge(_ a: (Int, Int, Int), _ b: (Int, Int, Int)) -> Bool {
            if a.0 != b.0 { return a.0 > b.0 }
            if a.1 != b.1 { return a.1 > b.1 }
            return a.2 >= b.2
        }
        if v.0 == 24 { return ge(v, (24, 22, 3)) }
        return ge(v, (26, 13, 1))
    }

    // MARK: npm / install

    static func npmCLI(for node: Node) -> String? {
        let env = environment
        let nodeDir = (node.path as NSString).deletingLastPathComponent
        let candidates = [
            "\(nodeDir)/../lib/node_modules/npm/bin/npm-cli.js",
            env.path("usr/lib/node_modules/npm/lib/cli.js"),
            env.path("usr/lib/node_modules/npm/bin/npm-cli.js"),
            env.path("usr/local/lib/node_modules/npm/bin/npm-cli.js"),
            "\(nodeDir)/npm",
            env.path("usr/bin/npm"),
        ]
        for candidate in candidates {
            let resolved = URL(fileURLWithPath: candidate).standardizedFileURL.resolvingSymlinksInPath().path
            if FileManager.default.fileExists(atPath: resolved) { return resolved }
        }
        return nil
    }

    static func installedVersion() -> String? {
        let url = packageDirectory.appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: url),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return json["version"] as? String
    }

    static func installIfNeeded(node: Node, version: String, log: @escaping @Sendable (String) -> Void) async throws {
        if installedVersion() == version { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: homeDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: tempDirectory, withIntermediateDirectories: true)
        guard let npm = npmCLI(for: node) else { throw Failure.npmMissing }
        log("[dsh-ios] Native: installing @deepseek-ai/dsh@\(version) into \(installPrefix.path)…\n")
        // --ignore-scripts: node-gyp cannot compile on device; prebuilt addons are used if present.
        let result = try await PosixProcess.run(
            node.path,
            node.extraArguments + [npm, "install", "--prefix", installPrefix.path, "--no-audit", "--no-fund",
                                   "--no-engine-strict", "--ignore-scripts", "--loglevel=error",
                                   "@deepseek-ai/dsh@\(version)"],
            environment: baseEnvironment(node: node),
            directory: installPrefix.path,
            timeout: 30 * 60,
            onOutput: log
        )
        guard result.code == 0, installedVersion() != nil else {
            throw Failure.installFailed(result.code, String(result.output.suffix(300)))
        }
        log("[dsh-ios] Native: dsh installed.\n")
    }

    static func entryScript() throws -> String {
        let manifest = packageDirectory.appendingPathComponent("package.json")
        guard let data = try? Data(contentsOf: manifest),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw Failure.entryMissing }
        var relative: String?
        if let bin = json["bin"] as? String {
            relative = bin
        } else if let bin = json["bin"] as? [String: String] {
            relative = bin["dsh"] ?? bin.values.first
        }
        guard let relative else { throw Failure.entryMissing }
        let path = packageDirectory.appendingPathComponent(relative).path
        guard FileManager.default.fileExists(atPath: path) else { throw Failure.entryMissing }
        return path
    }

    static func baseEnvironment(node: Node) -> [String: String] {
        [
            "PATH": searchPath(),
            "HOME": homeDirectory.path,
            "TMPDIR": tempDirectory.path,
            "LANG": "C.UTF-8",
            "TZ": TimeZone.current.identifier,
            "NO_COLOR": "1",
            "TERM": "dumb",
            "npm_config_cache": installPrefix.appendingPathComponent("npm-cache").path,
        ]
    }

    // MARK: Server

    static func startServer(node: Node, port: UInt16) throws -> PosixProcess {
        let entry = try entryScript()
        try WorkspaceFiles.prepareHostDirectory()
        var env = baseEnvironment(node: node)
        env["DSH_IOS_PORT"] = String(port)
        do {
            return try PosixProcess(
                executable: node.path,
                arguments: node.extraArguments + [entry, "web", "--no-open", "--host", "127.0.0.1", "--port", String(port)],
                environment: env,
                directory: WorkspaceFiles.hostURL.path
            )
        } catch {
            throw Failure.spawn(error.localizedDescription)
        }
    }
}

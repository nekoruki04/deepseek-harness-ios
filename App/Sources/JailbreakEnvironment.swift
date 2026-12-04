import Foundation

/// Which jailbreak (if any) the app is running under. Detected at runtime because the same
/// binary is shipped as IPA, TrollStore .tipa and rootless / roothide .deb.
struct JailbreakEnvironment: Equatable {
    enum Kind: String {
        case none
        case rootless
        case roothide
        case rootful
    }

    let kind: Kind
    /// Directory that plays the role of `/` for jailbreak packages (`/var/jb`, the roothide `jbroot`, or `/`).
    let root: URL?

    /// Native (non-VM) mode is only offered when a jailbreak root exists.
    var supportsNative: Bool { kind != .none && root != nil }

    var title: String {
        switch kind {
        case .none: L10n.text("Not jailbroken")
        case .rootless: "Rootless (Dopamine / palera1n)"
        case .roothide: "roothide"
        case .rootful: "Rootful"
        }
    }

    var detail: String {
        guard let root else { return title }
        return "\(title) — \(root.path)"
    }

    func path(_ relative: String) -> String {
        guard let root else { return "/" + relative }
        return root.appendingPathComponent(relative).path
    }

    static let current: JailbreakEnvironment = detect()

    private static func detect() -> JailbreakEnvironment {
        let fm = FileManager.default
        // roothide installs the app inside `.../.jbroot-XXXXXXXXXXXXXXXX/Applications/…`.
        for candidate in [Bundle.main.bundlePath, Bundle.main.bundleURL.resolvingSymlinksInPath().path] {
            if let range = candidate.range(of: #"^.*/\.jbroot-[0-9A-Fa-f]+"#, options: .regularExpression) {
                return JailbreakEnvironment(kind: .roothide, root: URL(fileURLWithPath: String(candidate[range])))
            }
        }
        let bases = "/var/containers/Bundle/Application"
        if let entries = try? fm.contentsOfDirectory(atPath: bases) {
            for entry in entries where entry.hasPrefix(".jbroot-") {
                let url = URL(fileURLWithPath: bases).appendingPathComponent(entry)
                if fm.fileExists(atPath: url.appendingPathComponent("usr/bin").path) {
                    return JailbreakEnvironment(kind: .roothide, root: url)
                }
            }
        }
        if fm.fileExists(atPath: "/var/jb/usr/bin") {
            return JailbreakEnvironment(kind: .rootless, root: URL(fileURLWithPath: "/var/jb"))
        }
        if fm.fileExists(atPath: "/usr/bin/dpkg") || fm.fileExists(atPath: "/Applications/Cydia.app") {
            return JailbreakEnvironment(kind: .rootful, root: URL(fileURLWithPath: "/"))
        }
        return JailbreakEnvironment(kind: .none, root: nil)
    }
}

/// How the dsh server runs. Linux VM (SwiptermKit, full sandbox) is the default and the only
/// option on non-jailbroken devices.
enum RuntimeMode: String, CaseIterable, Identifiable {
    case vm
    case native

    var id: String { rawValue }

    var titleKey: String {
        switch self {
        case .vm: "Linux VM (sandboxed)"
        case .native: "Native (direct)"
        }
    }
}

@MainActor
final class RuntimeSettings: ObservableObject {
    static let shared = RuntimeSettings()
    private static let modeKey = "runtimeMode"
    private static let nodeKey = "nativeNodePath"

    @Published var mode: RuntimeMode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeKey) }
    }

    /// Optional absolute path to a `node` binary (for builds not installed from a package).
    @Published var nodePath: String {
        didSet { UserDefaults.standard.set(nodePath, forKey: Self.nodeKey) }
    }

    private init() {
        mode = RuntimeMode(rawValue: UserDefaults.standard.string(forKey: Self.modeKey) ?? "") ?? .vm
        nodePath = UserDefaults.standard.string(forKey: Self.nodeKey) ?? ""
    }

    /// Native is honoured only on a jailbreak; everywhere else this is always `.vm`.
    var effectiveMode: RuntimeMode {
        mode == .native && JailbreakEnvironment.current.supportsNative ? .native : .vm
    }
}

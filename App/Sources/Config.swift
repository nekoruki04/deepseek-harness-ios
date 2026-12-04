import Foundation

enum Config {
    /// URL of the prebuilt Linux root filesystem (Debian arm64 + Node.js + dsh).
    /// Overridable from Settings; the default comes from Info.plist (`DSHRootfsURL`).
    static var defaultRootfsURL: URL {
        if let string = Bundle.main.object(forInfoDictionaryKey: "DSHRootfsURL") as? String,
           let url = URL(string: string) {
            return url
        }
        return URL(string: "https://github.com/nekoruki04/deepseek-harness-ios/releases/download/rootfs-latest/dsh-rootfs-arm64.tar.gz")!
    }

    static var rootfsURL: URL {
        if let override = UserDefaults.standard.string(forKey: "rootfsURL"),
           !override.isEmpty, let url = URL(string: override) {
            return url
        }
        return defaultRootfsURL
    }

    /// dsh npm version installed in native (jailbreak) mode; keep in sync with rootfs/build.sh.
    static let dshVersion = "0.2.2-rc.5"
    static let webPort: UInt16 = 3080
    static let hostname = "dsh"
    static let serverCommand = "/usr/local/bin/dsh-ios-start"
    static let guestPath = "/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
    /// On the ext4 root disk (not the virtio-fs workspace). Node 22+ bytecode cache.
    static let compileCachePath = "/var/cache/dsh-compile"
}

enum Paths {
    static var support: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("DSH", isDirectory: true)
    }

    /// Directory holding SwiptermKit's root image (`root.ext4` + `swipterm.json`).
    static var rootImage: URL { support.appendingPathComponent("root", isDirectory: true) }

    static var downloads: URL { support.appendingPathComponent("downloads", isDirectory: true) }
}

enum AppError: LocalizedError {
    case http(Int)
    case notRunning
    case serverExited(String)

    var errorDescription: String? {
        switch self {
        case let .http(code):
            L10n.format("Download failed (HTTP %d).", code)
        case .notRunning:
            L10n.text("Linux is not running.")
        case let .serverExited(reason):
            L10n.format("dsh exited: %@", reason)
        }
    }
}

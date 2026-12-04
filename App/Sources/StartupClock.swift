import Foundation
import SwiftUI

/// Per-phase launch timings, shown on the splash screen and in Settings → Startup.
@MainActor
final class StartupClock: ObservableObject {
    struct Mark: Identifiable, Equatable {
        let name: String
        let seconds: Double
        var id: String { name }
    }

    @Published private(set) var marks: [Mark] = []
    @Published private(set) var currentName = ""
    @Published private(set) var began: Date?
    @Published private(set) var isRunning = false

    private var currentStarted: Date?

    var total: Double { marks.reduce(0) { $0 + $1.seconds } }

    var summary: String {
        var lines: [String] = []
        if let began {
            let fmt = DateFormatter()
            fmt.dateStyle = .short
            fmt.timeStyle = .medium
            lines.append("Started: \(fmt.string(from: began))")
        }
        for mark in marks {
            lines.append("\(mark.name): \(Self.format(mark.seconds))")
        }
        if isRunning, !currentName.isEmpty {
            lines.append("\(currentName): in progress")
        }
        if !marks.isEmpty {
            lines.append("Total: \(Self.format(total))")
        }
        return lines.joined(separator: "\n")
    }

    func begin() {
        marks = []
        began = Date()
        currentStarted = began
        currentName = L10n.text("Preparing…")
        isRunning = true
    }

    /// Closes the current phase (if any) and starts a new one. No-ops on a repeated name.
    func enter(_ name: String) {
        if !isRunning { begin() }
        guard name != currentName else { return }
        closeCurrent()
        currentName = name
        currentStarted = Date()
    }

    func complete() {
        closeCurrent()
        isRunning = false
        currentName = ""
        currentStarted = nil
    }

    static func format(_ seconds: Double) -> String {
        if seconds < 10 { return String(format: "%.1fs", seconds) }
        if seconds < 60 { return String(format: "%.0fs", seconds) }
        let minutes = Int(seconds) / 60
        let rest = Int(seconds) % 60
        return String(format: "%d:%02d", minutes, rest)
    }

    private func closeCurrent() {
        guard isRunning, let start = currentStarted, !currentName.isEmpty else { return }
        let elapsed = Date().timeIntervalSince(start)
        marks.append(Mark(name: currentName, seconds: elapsed))
    }
}

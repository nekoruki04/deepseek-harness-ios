import SwiftUI
import SwiptermKit
import UIKit

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var language: LanguageSettings
    @State private var showAppMenu = false

    private var sheetVisible: Bool {
        model.showTerminal || model.showLog || model.showSettings
    }

    var body: some View {
        ZStack {
            switch model.phase {
            case let .ready(url):
                WebAppView(
                    url: url,
                    onAppMenu: { showAppMenu = true },
                    localeBootstrap: language.language.webBootstrap
                )
                .ignoresSafeArea()
            default:
                SetupView()
            }

            if language.showOverflowButton && !sheetVisible {
                DraggableMenuButton()
                    .padding(.trailing, 12)
                    .padding(.bottom, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            }
        }
        .background(MenuGestureCatcher(enabled: !sheetVisible) { showAppMenu = true })
        .confirmationDialog("DSH menu", isPresented: $showAppMenu, titleVisibility: .visible) {
            Button("Terminal") { model.showTerminal = true }
                .disabled(model.runtime == nil)
            Button("Linux / dsh log") { model.showLog = true }
            Button("Open in Files") { WorkspaceFiles.openInFiles() }
            Button("Import files…") { importFiles() }
            Button("Restart dsh") { model.restartServer() }
                .disabled(!model.canControlServer)
            Button("Settings") { model.showSettings = true }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $model.showTerminal) {
            TerminalScreen()
                .environmentObject(model)
                .environment(\.locale, language.language.resolved)
        }
        .sheet(isPresented: $model.showLog) {
            LogScreen()
                .environmentObject(model)
                .environment(\.locale, language.language.resolved)
        }
        .sheet(isPresented: $model.showSettings) {
            SettingsScreen()
                .environmentObject(model)
                .environmentObject(language)
                .environment(\.locale, language.language.resolved)
        }
        .alert("How to open the menu", isPresented: hintBinding) {
            Button("Got it", role: .cancel) {
                language.didShowGestureHint = true
            }
        } message: {
            Text("Swipe down with three fingers, or press and hold with two fingers, to open Terminal, logs, and Settings.")
        }
    }

    private func importFiles() {
        // Let the confirmation dialog finish dismissing before presenting the picker.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            WorkspaceImportPicker.shared.present { urls in
                Task { _ = await WorkspaceFiles.importItems(urls) }
            }
        }
    }

    private var hintBinding: Binding<Bool> {
        Binding(
            get: { !language.didShowGestureHint },
            set: { if !$0 { language.didShowGestureHint = true } }
        )
    }
}

/// Adds a three-finger swipe down and a two-finger long-press on the window,
/// recognized simultaneously with the WKWebView's own gestures.
struct MenuGestureCatcher: UIViewControllerRepresentable {
    var enabled: Bool
    var onMenu: () -> Void

    func makeUIViewController(context: Context) -> MenuGestureController {
        let controller = MenuGestureController()
        controller.onMenu = onMenu
        controller.enabled = enabled
        return controller
    }

    func updateUIViewController(_ controller: MenuGestureController, context: Context) {
        controller.onMenu = onMenu
        controller.enabled = enabled
    }
}

final class MenuGestureController: UIViewController, UIGestureRecognizerDelegate {
    var onMenu: () -> Void = {}
    var enabled = true
    private var attached = false

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        attach(to: view.window ?? view)
    }

    private func attach(to host: UIView) {
        guard !attached else { return }
        attached = true
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear

        let swipe = UISwipeGestureRecognizer(target: self, action: #selector(fire))
        swipe.numberOfTouchesRequired = 3
        swipe.direction = .down
        swipe.delegate = self
        swipe.cancelsTouchesInView = false
        host.addGestureRecognizer(swipe)

        let press = UILongPressGestureRecognizer(target: self, action: #selector(firePress(_:)))
        press.numberOfTouchesRequired = 2
        press.minimumPressDuration = 0.5
        press.allowableMovement = 16
        press.delegate = self
        press.cancelsTouchesInView = false
        host.addGestureRecognizer(press)
    }

    @objc private func fire() {
        guard enabled else { return }
        onMenu()
    }

    @objc private func firePress(_ recognizer: UILongPressGestureRecognizer) {
        guard enabled, recognizer.state == .began else { return }
        onMenu()
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        true
    }
}

/// Optional overflow button (off by default). Lives in the bottom-right, above the home indicator.
struct DraggableMenuButton: View {
    @AppStorage("overflowOffsetX") private var storedX: Double = 0
    @AppStorage("overflowOffsetY") private var storedY: Double = 0
    @GestureState private var drag: CGSize = .zero

    var body: some View {
        ControlMenu()
            .opacity(0.9)
            .offset(x: storedX + drag.width, y: storedY + drag.height)
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .updating($drag) { value, state, _ in
                        state = value.translation
                    }
                    .onEnded { value in
                        storedX += value.translation.width
                        storedY += value.translation.height
                    }
            )
    }
}

struct ControlMenu: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        Menu {
            Button {
                model.showTerminal = true
            } label: {
                Label("Terminal", systemImage: "terminal")
            }
            .disabled(model.runtime == nil)
            Button {
                model.showLog = true
            } label: {
                Label("Linux / dsh log", systemImage: "doc.plaintext")
            }
            Button {
                model.restartServer()
            } label: {
                Label("Restart dsh", systemImage: "arrow.clockwise")
            }
            .disabled(model.runtime == nil)
            Button {
                model.showSettings = true
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
        } label: {
            Image(systemName: "ellipsis.circle.fill")
                .font(.system(size: 28))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
                .padding(10)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("DSH menu")
    }
}

struct SetupView: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            Image("LaunchLogo")
                .resizable()
                .scaledToFit()
                .frame(width: 96, height: 96)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            Text("DeepSeek Harness")
                .font(.title2.weight(.semibold))
            status
                .frame(maxWidth: 360)
            Spacer()
            Text(lastLogLine)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .padding(.horizontal)
            Button("Show log") { model.showLog = true }
                .font(.footnote)
                .padding(.bottom)
        }
        .padding()
    }

    private var lastLogLine: String {
        let lines = ServerOutput.stripANSI(model.log).split(whereSeparator: \.isNewline)
        return lines.last.map(String.init) ?? ""
    }

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case let .downloading(received, total):
            VStack(spacing: 8) {
                if let total, total > 0 {
                    ProgressView(value: Double(received), total: Double(total))
                    Text(L10n.format("Downloading Linux image %@ / %@", format(received), format(total)))
                } else {
                    ProgressView()
                    Text(L10n.format("Downloading Linux image %@", format(received)))
                }
                Text("First launch only. Keep the app open.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        case let .extracting(fraction):
            VStack(spacing: 8) {
                ProgressView(value: fraction)
                Text(L10n.format("Installing Linux image %d%%", Int(fraction * 100)))
            }
        case .booting, .preparingFiles, .preparingNative, .startingServer, .idle:
            timedProgress(title: currentPhaseTitle)
        case .ready:
            ProgressView()
        case let .failed(message):
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.orange)
                Text(message)
                    .multilineTextAlignment(.center)
                Button("Retry") { model.retry() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private var currentPhaseTitle: String {
        if !model.startup.currentName.isEmpty { return model.startup.currentName }
        switch model.phase {
        case .idle: return L10n.text("Preparing…")
        case .booting: return L10n.text("Booting Linux…")
        case .preparingFiles: return L10n.text("Mounting workspace…")
        case .preparingNative: return L10n.text("Preparing native runtime…")
        case .startingServer: return L10n.text("Starting DeepSeek Harness…")
        default: return L10n.text("Preparing…")
        }
    }

    @ViewBuilder
    private func timedProgress(title: String) -> some View {
        TimelineView(.periodic(from: model.startup.began ?? Date(), by: 0.25)) { context in
            VStack(spacing: 10) {
                ProgressView()
                Text(title)
                    .multilineTextAlignment(.center)
                if let began = model.startup.began {
                    Text(StartupClock.format(context.date.timeIntervalSince(began)))
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                if !model.startup.marks.isEmpty {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(model.startup.marks) { mark in
                            Text("\(mark.name)  \(StartupClock.format(mark.seconds))")
                        }
                    }
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: 280, alignment: .leading)
                }
                if model.phase == .startingServer || model.phase == .booting {
                    Text(startupHint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
            }
        }
    }

    private var startupHint: String {
        if LinuxRuntime.isJITPrepared {
            return L10n.text("The first start after install compiles Node; later starts reuse a cache.")
        }
        return L10n.text("This sideload build has no VM JIT, so Node is slower than on TrollStore or a jailbreak. The first start compiles Node; later starts reuse a cache.")
    }

    private func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct LogScreen: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    Text(ServerOutput.stripANSI(model.log))
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    Color.clear.frame(height: 1).id("bottom")
                }
                .onAppear { proxy.scrollTo("bottom") }
            }
            .navigationTitle("Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        UIPasteboard.general.string = model.log
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .accessibilityLabel("Copy")
                }
            }
        }
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(false)
    }
}

struct SettingsScreen: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var language: LanguageSettings
    @EnvironmentObject private var keepAlive: BackgroundKeepAlive
    @Environment(\.dismiss) private var dismiss
    @AppStorage("rootfsURL") private var rootfsURL = ""
    @State private var confirmReset = false
    @State private var importMessage: String?
    @ObservedObject private var runtimeSettings = RuntimeSettings.shared
    @State private var confirmNative = false
    @State private var nodeStatus = ""
    private let jailbreak = JailbreakEnvironment.current

    private var filesStatusText: String {
        switch model.workspaceStatus {
        case .shared:
            L10n.text("The Linux workspace (/root/workspace) is shared with the Files app: On My iPhone › DeepSeek Harness › workspace. You can view, copy, and edit files there. Files stay when you reinstall the Linux image.")
        case .pending, .migrating:
            L10n.text("The workspace folder is being prepared.")
        case let .unavailable(reason):
            L10n.format("The workspace could not be shared with Files (%@). It stays inside the Linux image.", reason)
        }
    }

    private var modeBinding: Binding<RuntimeMode> {
        Binding(
            get: { runtimeSettings.mode },
            set: { newValue in
                if newValue == .native {
                    confirmNative = true
                } else if runtimeSettings.mode != .vm {
                    runtimeSettings.mode = .vm
                    dismiss()
                    model.restartRuntime()
                }
            }
        )
    }

    private func probeNode() async {
        switch await NativeRuntime.probeNode(override: runtimeSettings.nodePath) {
        case let .success(node):
            nodeStatus = L10n.format("Node.js %@ at %@", node.version, node.path)
        case let .failure(failure):
            nodeStatus = failure.localizedDescription
        }
    }

    private func importFiles() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            WorkspaceImportPicker.shared.present { urls in
                Task {
                    let result = await WorkspaceFiles.importItems(urls)
                    importMessage = result.failed == 0
                        ? L10n.format("Imported %d item(s) into the workspace.", result.copied)
                        : L10n.format("Imported %d item(s); %d failed.", result.copied, result.failed)
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Language") {
                    Picker("Language", selection: $language.language) {
                        ForEach(AppLanguage.allCases) { option in
                            Text(LocalizedStringKey(option.titleKey)).tag(option)
                        }
                    }
                    Text("The web UI follows this language. A Vietnamese pack is bundled; strings not yet translated stay in English.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Background") {
                    Toggle("Run in background", isOn: $keepAlive.isEnabled)
                    Text("Keeps the Linux VM running when you leave the app. This can use more battery. iOS may still suspend the app under memory pressure; the VM will resume when you return.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if jailbreak.supportsNative {
                    Section("Runtime mode") {
                        Picker("Runtime", selection: modeBinding) {
                            ForEach(RuntimeMode.allCases) { option in
                                Text(LocalizedStringKey(option.titleKey)).tag(option)
                            }
                        }
                        LabeledContent("Jailbreak", value: jailbreak.title)
                        LabeledContent("Active") { Text(LocalizedStringKey(model.activeMode.titleKey)) }
                        if let reason = model.nativeFallbackReason {
                            Text(L10n.format("Native mode was unavailable (%@). The Linux VM is used instead.", reason))
                                .font(.footnote)
                                .foregroundStyle(.orange)
                        }
                        if runtimeSettings.mode == .native {
                            Text("Native mode runs dsh directly on this device with the jailbreak's Node.js. There is no Landlock sandbox: commands run on the real device as the app user and can read or change its files. The Linux VM keeps the full sandbox. The terminal button needs the VM.")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                            TextField("Node path (optional)", text: $runtimeSettings.nodePath)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .font(.footnote.monospaced())
                            if !nodeStatus.isEmpty {
                                Text(nodeStatus).font(.footnote).foregroundStyle(.secondary)
                            }
                            Button("Apply and restart") {
                                dismiss()
                                model.restartRuntime()
                            }
                        } else {
                            Text("The default. dsh runs inside a Linux VM with its sandbox.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section("Files") {
                    Button {
                        WorkspaceFiles.openInFiles()
                    } label: {
                        Label("Open in Files", systemImage: "folder")
                    }
                    Button {
                        importFiles()
                    } label: {
                        Label("Import files…", systemImage: "square.and.arrow.down")
                    }
                    if let importMessage {
                        Text(importMessage).font(.footnote)
                    }
                    Text(filesStatusText)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Menu") {
                    Toggle("Show ⋯ button", isOn: $language.showOverflowButton)
                    Text("The button is hidden by default. Swipe down with three fingers, or press and hold with two fingers, to open the menu.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("Linux image") {
                    TextField(Config.defaultRootfsURL.absoluteString, text: $rootfsURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                    Text("Leave empty to use the default image built by this project's CI.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Re-download and reinstall image", role: .destructive) {
                        confirmReset = true
                    }
                }
                Section("Runtime") {
                    LabeledContent("JIT", value: JITSupport.statusDescription)
                    LabeledContent("Image installed", value: model.isImageInstalled ? L10n.text("Yes") : L10n.text("No"))
                    LabeledContent("Web port", value: String(Config.webPort))
                }
                Section("Startup") {
                    if model.startup.marks.isEmpty && !model.startup.isRunning {
                        Text("No startup timings yet. They appear after the app finishes launching.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        if !model.startup.currentName.isEmpty, model.startup.isRunning {
                            LabeledContent(model.startup.currentName, value: L10n.text("in progress"))
                        }
                        ForEach(model.startup.marks) { mark in
                            LabeledContent(mark.name, value: StartupClock.format(mark.seconds))
                        }
                        if !model.startup.marks.isEmpty {
                            LabeledContent("Total", value: StartupClock.format(model.startup.total))
                        }
                    }
                    Button("Copy startup timings") {
                        UIPasteboard.general.string = model.startup.summary + "\n\n" + model.log
                    }
                    Text("Sideload builds have no VM JIT, so Node is much slower than TrollStore or a jailbreak, and slower than AGY (which starts a native binary, not Node). A compile cache on the Linux disk makes the second launch faster.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Section("About") {
                    Text("Unofficial iOS port of DeepSeek Harness (MIT, © DeepSeek). Linux engine: SwiptermKit (GPLv3, © nekohasekai). This app is free software under GPLv3.")
                        .font(.footnote)
                    Link("Source code", destination: URL(string: "https://github.com/nekoruki04/deepseek-harness-ios")!)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .task(id: runtimeSettings.mode == .native) {
                if runtimeSettings.mode == .native { await probeNode() }
            }
            .confirmationDialog("Switch to native mode?", isPresented: $confirmNative, titleVisibility: .visible) {
                Button("Use native mode", role: .destructive) {
                    runtimeSettings.mode = .native
                    dismiss()
                    model.restartRuntime()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("There is no Landlock sandbox in native mode: commands run directly on this device. Your workspace stays the same. If Node.js is missing, the Linux VM is used instead.")
            }
            .confirmationDialog("Delete the Linux image and all files inside it?", isPresented: $confirmReset, titleVisibility: .visible) {
                Button("Delete and reinstall", role: .destructive) {
                    dismiss()
                    model.resetImage()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(false)
    }
}

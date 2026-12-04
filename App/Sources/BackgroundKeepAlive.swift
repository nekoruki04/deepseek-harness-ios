import AVFoundation
import CoreLocation
import Foundation
import SwiftUI
import SwiptermKit
import UIKit

/// Keeps the Linux VM alive after the app leaves the foreground.
///
/// Non-jailbreak / sideload: Swipterm-style `beginBackgroundTask` plus a silent
/// playback session (and coarse location updates if Always/When-In-Use is already
/// granted). TrollStore / jailbreak builds also start the location keep-alive
/// more readily because those entitlements allow a longer-lived process.
///
/// If iOS still suspends us, `LinuxRuntime.resume()` runs when the app becomes
/// active again, or when a keep-alive is re-asserted after an audio interruption.
@MainActor
final class BackgroundKeepAlive: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let enabledKey = "backgroundRunningEnabled"
    static let shared = BackgroundKeepAlive()

    /// Default on, as approved by Tom.
    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.enabledKey)
            applyPolicy()
        }
    }

    private var runtime: LinuxRuntime?
    private var isRuntimeSuspended = false
    private var isInBackground = false
    private var backgroundTaskID = UIBackgroundTaskIdentifier.invalid

    private var player: AVAudioPlayer?
    private var audioInterrupted = false
    private var didConfigureAudioSession = false

    private let locationManager = CLLocationManager()
    private var isUpdatingLocation = false

    /// TrollStore / jailbreak (no-sandbox / platform-application) vs a sideloaded IPA.
    private let isPrivilegedInstall: Bool = {
        if FileManager.default.fileExists(atPath: "/var/jb") { return true }
        if FileManager.default.fileExists(atPath: "/var/containers/Bundle/Application/.TrollStoreMark") { return true }
        if FileManager.default.fileExists(atPath: "/Applications/TrollStore.app") { return true }
        if FileManager.default.isWritableFile(atPath: "/var/mobile/Library") { return true }
        return false
    }()

    private override init() {
        if UserDefaults.standard.object(forKey: Self.enabledKey) == nil {
            isEnabled = true
        } else {
            isEnabled = UserDefaults.standard.bool(forKey: Self.enabledKey)
        }
        super.init()
        locationManager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        locationManager.distanceFilter = CLLocationDistanceMax
        locationManager.pausesLocationUpdatesAutomatically = false
        locationManager.delegate = self

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(handleAudioInterruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        center.addObserver(self, selector: #selector(handleRouteChange(_:)), name: AVAudioSession.routeChangeNotification, object: nil)
        center.addObserver(self, selector: #selector(handleMediaReset), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)
    }

    func attach(runtime: LinuxRuntime?) {
        self.runtime = runtime
        applyPolicy()
    }

    func scenePhaseChanged(_ scenePhase: ScenePhase, runtime: LinuxRuntime?) {
        self.runtime = runtime
        switch scenePhase {
        case .background:
            handleDidEnterBackground()
        case .active:
            handleWillEnterForeground()
        default:
            break
        }
    }

    // MARK: Lifecycle

    private func handleDidEnterBackground() {
        isInBackground = true
        beginBackgroundTaskIfNeeded()
        if isEnabled {
            startKeepAlives()
        } else {
            suspendRuntimeIfNeeded()
        }
        if backgroundTaskID == .invalid, !isKeepingAlive {
            suspendRuntimeIfNeeded()
        }
    }

    private func handleWillEnterForeground() {
        isInBackground = false
        endBackgroundTaskIfNeeded()
        stopLocationUpdates()
        stopSilentAudio()
        resumeRuntimeIfNeeded(force: true)
    }

    private func applyPolicy() {
        if isEnabled, isInBackground {
            beginBackgroundTaskIfNeeded()
            startKeepAlives()
            resumeRuntimeIfNeeded(force: true)
        } else if isInBackground, !isEnabled {
            stopSilentAudio()
            stopLocationUpdates()
            suspendRuntimeIfNeeded()
            endBackgroundTaskIfNeeded()
        } else if !isInBackground {
            stopSilentAudio()
            stopLocationUpdates()
        }
    }

    private var isKeepingAlive: Bool {
        isEnabled && (player?.isPlaying == true || isUpdatingLocation)
    }

    // MARK: Background task

    private func beginBackgroundTaskIfNeeded() {
        guard backgroundTaskID == .invalid else { return }
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "DSH.LinuxRuntime") { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if !self.isKeepingAlive {
                    self.suspendRuntimeIfNeeded()
                }
                self.endBackgroundTaskIfNeeded()
            }
        }
    }

    private func endBackgroundTaskIfNeeded() {
        guard backgroundTaskID != .invalid else { return }
        let id = backgroundTaskID
        backgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    // MARK: Silent audio

    private func startKeepAlives() {
        startSilentAudio()
        if isPrivilegedInstall || hasLocationAuthorization {
            startLocationUpdatesIfPossible()
        }
    }

    private func startSilentAudio() {
        guard isEnabled else { return }
        do {
            let session = AVAudioSession.sharedInstance()
            if !didConfigureAudioSession {
                try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                didConfigureAudioSession = true
            }
            try session.setActive(true, options: [])
            if player == nil {
                guard let url = Bundle.main.url(forResource: "silence", withExtension: "wav") else {
                    NSLog("[dsh-ios] silent audio resource missing")
                    return
                }
                let player = try AVAudioPlayer(contentsOf: url)
                player.numberOfLoops = -1
                player.volume = 0
                player.prepareToPlay()
                self.player = player
            }
            if player?.isPlaying != true {
                player?.play()
            }
            audioInterrupted = false
        } catch {
            NSLog("[dsh-ios] silent audio failed: \(error.localizedDescription)")
        }
    }

    private func stopSilentAudio() {
        player?.stop()
        audioInterrupted = false
        do {
            try AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        } catch {
            // Leaving the session active is harmless in the foreground.
        }
    }

    @objc private func handleAudioInterruption(_ notification: Notification) {
        let info = notification.userInfo
        let typeValue = info?[AVAudioSessionInterruptionTypeKey] as? UInt
        let type = typeValue.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
        switch type {
        case .began:
            audioInterrupted = true
            // The short background task covers the gap; location keep-alive
            // (if running) continues. Do not suspend yet.
            beginBackgroundTaskIfNeeded()
        case .ended:
            let optionsValue = info?[AVAudioSessionInterruptionOptionKey] as? UInt
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue ?? 0)
            audioInterrupted = false
            guard isEnabled, isInBackground else { return }
            if options.contains(.shouldResume) || true {
                startSilentAudio()
                resumeRuntimeIfNeeded(force: true)
            }
        default:
            break
        }
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        guard isEnabled, isInBackground else { return }
        if player?.isPlaying != true {
            startSilentAudio()
        }
    }

    @objc private func handleMediaReset() {
        didConfigureAudioSession = false
        player = nil
        guard isEnabled, isInBackground else { return }
        startSilentAudio()
        resumeRuntimeIfNeeded(force: true)
    }

    // MARK: Location keep-alive (Swipterm caffeinate)

    private var hasLocationAuthorization: Bool {
        let status = locationManager.authorizationStatus
        return status == .authorizedAlways || status == .authorizedWhenInUse
    }

    private func startLocationUpdatesIfPossible() {
        guard isEnabled, isInBackground else { return }
        let status = locationManager.authorizationStatus
        if status == .notDetermined, isPrivilegedInstall {
            // TrollStore / JB: request When-In-Use; Always can be upgraded later.
            locationManager.requestWhenInUseAuthorization()
            return
        }
        guard hasLocationAuthorization else { return }
        if status == .authorizedWhenInUse {
            locationManager.requestAlwaysAuthorization()
        }
        if !locationManager.allowsBackgroundLocationUpdates {
            locationManager.allowsBackgroundLocationUpdates = true
        }
        if !isUpdatingLocation {
            locationManager.startUpdatingLocation()
            isUpdatingLocation = true
        }
    }

    private func stopLocationUpdates() {
        guard isUpdatingLocation || locationManager.allowsBackgroundLocationUpdates else { return }
        locationManager.stopUpdatingLocation()
        locationManager.allowsBackgroundLocationUpdates = false
        isUpdatingLocation = false
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if self.isEnabled, self.isInBackground {
                self.startLocationUpdatesIfPossible()
            }
        }
    }

    // MARK: VM suspend / resume

    private func suspendRuntimeIfNeeded() {
        guard !isRuntimeSuspended, let runtime else { return }
        isRuntimeSuspended = true
        runtime.suspend()
    }

    private func resumeRuntimeIfNeeded(force: Bool = false) {
        guard let runtime else { return }
        // Always resume on foreground, and when a keep-alive comes back after
        // an interruption, even if we were not the ones who suspended the VM
        // (iOS may have frozen the process).
        guard force || isRuntimeSuspended || !isInBackground else { return }
        runtime.resume()
        isRuntimeSuspended = false
    }
}


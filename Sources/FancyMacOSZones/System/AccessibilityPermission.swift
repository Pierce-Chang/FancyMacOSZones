import AppKit
import ApplicationServices
import Combine

/// Tracks whether this app is trusted for Accessibility and helps the user grant it.
@MainActor
final class AccessibilityPermission: ObservableObject {
    static let shared = AccessibilityPermission()

    @Published private(set) var isTrusted: Bool = false

    /// System Settings, Privacy & Security, Accessibility.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")

    /// Poll interval while the permission is missing: a grant shows up quickly (the onboarding waits for it).
    private static let untrustedPollInterval: TimeInterval = 1
    /// Poll interval while trusted: only a revocation has to be noticed, so the CPU may sleep longer.
    private static let trustedPollInterval: TimeInterval = 5

    private var pollTimer: Timer?
    private var activationObserver: NSObjectProtocol?

    /// Checks the current state (never prompts) and keeps polling it (every second while untrusted, every
    /// 5 s while trusted), so granting or revoking the permission in System Settings is picked up without
    /// a relaunch. Coming back to the app re-checks at once.
    init() {
        isTrusted = AXIsProcessTrusted()
        Log.ax.info("Accessibility trusted at launch: \(self.isTrusted, privacy: .public)")
        schedulePolling()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            // Delivered on the main queue.
            MainActor.assumeIsolated {
                self?.refresh()
            }
        }
    }

    /// Re-checks `AXIsProcessTrusted()`; publishes only on change.
    func refresh() {
        let trusted = AXIsProcessTrusted()
        guard trusted != isTrusted else { return }
        Log.ax.info("Accessibility trusted changed to \(trusted, privacy: .public)")
        isTrusted = trusted
        schedulePolling()
    }

    /// Shows the system prompt and opens System Settings if still untrusted.
    func request() {
        // Value of `kAXTrustedCheckOptionPrompt` (a mutable C global, not concurrency safe to reference).
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if trusted != isTrusted {
            isTrusted = trusted
            schedulePolling()
        }
        guard !trusted else { return }
        // The prompt is asynchronous and only shown once per app; open the pane in any case.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.refresh()
                if !self.isTrusted {
                    self.openSystemSettings()
                }
            }
        }
    }

    func openSystemSettings() {
        guard let url = Self.settingsURL else { return }
        if !NSWorkspace.shared.open(url) {
            Log.ax.error("Could not open the Accessibility settings")
        }
    }

    /// (Re)starts the poll timer with the interval that fits the current state.
    private func schedulePolling() {
        let interval = isTrusted ? Self.trustedPollInterval : Self.untrustedPollInterval
        if let pollTimer, pollTimer.isValid, pollTimer.timeInterval == interval { return }
        pollTimer?.invalidate()
        // Main run loop timer: the block runs on the main thread.
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated {
                self.refresh()
            }
        }
        timer.tolerance = interval / 5
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }
}

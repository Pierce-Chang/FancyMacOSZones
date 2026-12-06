import AppKit
import SwiftUI
import ZonesCore

/// First-launch window that explains and requests the Accessibility permission.
@MainActor
final class OnboardingWindowController {
    /// Time the granted state stays visible before the window closes itself.
    static let closeDelay: TimeInterval = 1.5
    /// Interval of the permission poll while the window is visible.
    static let pollInterval: TimeInterval = 1.0

    private let permission: AccessibilityPermission
    private var window: NSWindow?
    private var hostingController: NSHostingController<OnboardingContentView>?
    private var pollTimer: Timer?
    private var pendingClose: DispatchWorkItem?

    init(permission: AccessibilityPermission) {
        self.permission = permission
    }

    func show() {
        permission.refresh()

        let window = self.window ?? makeWindow()
        self.window = window
        // The activation key may have changed since the window was created.
        hostingController?.rootView = makeContentView()

        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        if !window.isVisible {
            window.center()
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()

        startPolling()
        if permission.isTrusted {
            closeAfterPermissionGranted()
        }
    }

    func close() {
        cancelPendingClose()
        stopPolling()
        window?.close()
    }

    /// Keeps the window open for `closeDelay` so the granted state is visible, then closes it.
    /// Does nothing when the window is not shown; repeated calls keep the first deadline.
    func closeAfterPermissionGranted() {
        guard pendingClose == nil, let window, window.isVisible else { return }
        let item = DispatchWorkItem { [weak self] in
            self?.finishClosingAfterGrant()
        }
        pendingClose = item
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.closeDelay, execute: item)
    }

    // MARK: - Private

    private func finishClosingAfterGrant() {
        pendingClose = nil
        // The permission could have been revoked again within the delay.
        guard permission.isTrusted else { return }
        close()
    }

    private func cancelPendingClose() {
        pendingClose?.cancel()
        pendingClose = nil
    }

    private func startPolling() {
        guard pollTimer == nil else { return }
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            // Scheduled on the main run loop.
            MainActor.assumeIsolated {
                self?.pollPermission()
            }
        }
        timer.tolerance = 0.2
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func pollPermission() {
        guard let window, window.isVisible else {
            // Closed through the title bar button or ⌘W.
            stopPolling()
            cancelPendingClose()
            return
        }
        permission.refresh()
        if permission.isTrusted {
            closeAfterPermissionGranted()
        }
    }

    private func makeWindow() -> NSWindow {
        let hosting = NSHostingController(rootView: makeContentView())
        hosting.sizingOptions = .standardBounds
        hostingController = hosting

        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.title = "Willkommen bei FancyMacOSZones"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.center()
        return window
    }

    private func makeContentView() -> OnboardingContentView {
        let settings = AppModel.shared.settings
        return OnboardingContentView(
            permission: permission,
            usageHint: Self.usageHint(for: settings),
            usageDetail: Self.usageDetail(for: settings),
            onGrant: { [weak self] in
                self?.permission.request()
            },
            onClose: { [weak self] in
                self?.close()
            }
        )
    }

    /// "Fenster ziehen, ⇧ halten, über einer Zone loslassen" for the configured activation key.
    static func usageHint(for settings: AppSettings) -> String {
        let key = settings.activationModifier.symbol
        switch settings.activationMode {
        case .holdModifier:
            return "Fenster ziehen, \(key) halten, über einer Zone loslassen"
        case .always:
            return "Fenster ziehen und über einer Zone loslassen (\(key) blendet die Zonen aus)"
        }
    }

    /// Second line of the usage hint, matching the drag settings.
    static func usageDetail(for settings: AppSettings) -> String {
        var sentences = ["Das Fenster übernimmt Position und Größe der Zone."]
        if settings.secondaryButtonToggles {
            sentences.append("Ein Rechtsklick während des Ziehens schaltet die Zonen ebenfalls um.")
        }
        sentences.append("Layouts und Einstellungen findest du über das Symbol in der Menüleiste.")
        return sentences.joined(separator: " ")
    }
}

// MARK: - Content

struct OnboardingContentView: View {
    @ObservedObject var permission: AccessibilityPermission
    let usageHint: String
    let usageDetail: String
    let onGrant: () -> Void
    let onClose: () -> Void

    var body: some View {
        let trusted = permission.isTrusted
        VStack(spacing: 20) {
            header
            VStack(alignment: .leading, spacing: 14) {
                OnboardingInfoRow(symbol: "hand.draw", title: usageHint, text: usageDetail)
                OnboardingInfoRow(
                    symbol: "lock.shield",
                    title: "Warum Bedienungshilfen?",
                    text: "macOS erlaubt nur Apps mit Bedienungshilfen-Zugriff, Fenster anderer Apps zu verschieben und ihre Größe zu ändern. FancyMacOSZones nutzt den Zugriff ausschließlich dafür."
                )
                OnboardingInfoRow(
                    symbol: "gearshape.2",
                    title: "Zugriff erteilen",
                    text: "Klicke auf „Zugriff erteilen…“ und aktiviere FancyMacOSZones unter Systemeinstellungen > Datenschutz & Sicherheit > Bedienungshilfen. Die Freigabe wird automatisch erkannt."
                )
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )

            statusBadge(trusted: trusted)
            buttons(trusted: trusted)
        }
        .padding(.horizontal, 32)
        .padding(.top, 36)
        .padding(.bottom, 24)
        .frame(width: 520)
        .animation(.easeInOut(duration: 0.25), value: trusted)
    }

    private var header: some View {
        VStack(spacing: 10) {
            appIcon
                .frame(width: 72, height: 72)
                .accessibilityHidden(true)
            Text("Willkommen bei FancyMacOSZones")
                .font(.title2.weight(.semibold))
            Text("Ordne Fenster per Ziehen in Zonen an, wie mit FancyZones unter Windows. Lege für jeden Bildschirm ein Layout fest, ziehe ein Fenster und lass es über einer Zone los.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var appIcon: some View {
        // Outside an .app bundle (swift run) AppKit only has a generic folder icon.
        if Bundle.main.bundleURL.pathExtension == "app", let icon = NSApplication.shared.applicationIconImage {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: "rectangle.split.2x2")
                .resizable()
                .aspectRatio(contentMode: .fit)
                .foregroundStyle(Color.accentColor)
                .padding(8)
        }
    }

    private func statusBadge(trusted: Bool) -> some View {
        let tint: Color = trusted ? .green : .orange
        return HStack(spacing: 8) {
            Image(systemName: trusted ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(tint)
                .font(.title3)
            Text(trusted ? "Zugriff erteilt, alles bereit." : "Bedienungshilfen-Zugriff fehlt noch.")
                .font(.callout.weight(.medium))
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 14)
        .background(Capsule().fill(tint.opacity(0.15)))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func buttons(trusted: Bool) -> some View {
        HStack {
            if trusted {
                Spacer()
                Button("Fertig", action: onClose)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            } else {
                Button("Später", action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.large)
                Spacer()
                Button("Zugriff erteilen…", action: onGrant)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
        }
    }
}

private struct OnboardingInfoRow: View {
    let symbol: String
    let title: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(Color.accentColor)
                .frame(width: 26)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                Text(text)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

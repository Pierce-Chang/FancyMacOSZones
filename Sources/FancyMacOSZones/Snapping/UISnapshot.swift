import AppKit
import ZonesCore

/// `--snapshot-ui`: opens every settings tab, the onboarding and the zone editor, renders each window
/// of this process to a PNG file and writes the status menu structure into the report. The app renders
/// its own views, so no screen recording permission is needed. Configuration is never written.
extension SelfTest {
    static func runUISnapshot(app: AppDelegate, report: SelfTestReport, directory: URL) async {
        report.info("UI-Snapshot nach \(directory.path)")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let statusMenu = StatusMenuController(model: app.model, permission: app.permission)
        statusMenu.menuNeedsUpdate(statusMenu.menu)
        report.info("Statusmenü:")
        dumpMenu(statusMenu.menu, indent: "  ", report: report)

        let settings = SettingsWindowController(model: app.model, permission: app.permission)
        for tab in SettingsTab.allCases {
            settings.show(tab: tab)
            try? await Task.sleep(for: .milliseconds(700))
            captureVisibleWindows(named: "settings-\(tab.rawValue)", directory: directory, report: report)
        }
        for window in NSApp.windows where window.isVisible {
            window.orderOut(nil)
        }

        let onboarding = OnboardingWindowController(permission: app.permission)
        onboarding.show()
        try? await Task.sleep(for: .milliseconds(700))
        captureVisibleWindows(named: "onboarding", directory: directory, report: report)
        onboarding.close()

        if let screen = Screens.all().first {
            let editor = ZoneEditorController(model: app.model)
            editor.open(screenID: screen.id)
            try? await Task.sleep(for: .milliseconds(900))
            captureVisibleWindows(named: "editor", directory: directory, report: report)
            editor.close()
        } else {
            report.fail("Kein Bildschirm für den Editor")
        }
    }

    private static func dumpMenu(_ menu: NSMenu, indent: String, report: SelfTestReport) {
        for item in menu.items {
            if item.isSeparatorItem {
                report.info("\(indent)----")
                continue
            }
            var flags: [String] = []
            if item.state == .on { flags.append("✓") }
            if !item.isEnabled { flags.append("aus") }
            if !item.keyEquivalent.isEmpty { flags.append("Kürzel \(item.keyEquivalent)") }
            let suffix = flags.isEmpty ? "" : "  [\(flags.joined(separator: ", "))]"
            report.info("\(indent)\(item.title)\(suffix)")
            if let submenu = item.submenu {
                // Submenus may also be filled lazily by their delegate.
                submenu.delegate?.menuNeedsUpdate?(submenu)
                dumpMenu(submenu, indent: indent + "    ", report: report)
            }
        }
    }

    /// Renders every visible window of this process (content view including subviews) to PNG.
    private static func captureVisibleWindows(named name: String, directory: URL, report: SelfTestReport) {
        let windows = NSApp.windows.filter { $0.isVisible && $0.contentView != nil }
        if windows.isEmpty {
            report.fail("\(name): kein sichtbares Fenster")
        }
        for (index, window) in windows.enumerated() {
            guard let view = window.contentView?.superview ?? window.contentView,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let url = directory.appendingPathComponent("\(name)-\(index + 1).png")
            if let data = bitmap.representation(using: .png, properties: [:]), (try? data.write(to: url)) != nil {
                report.pass("\(name): \"\(window.title)\" \(Int(view.bounds.width)) × \(Int(view.bounds.height)) gespeichert")
            } else {
                report.fail("\(name): Speichern fehlgeschlagen")
            }
        }
    }
}

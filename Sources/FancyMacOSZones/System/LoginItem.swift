import AppKit
import ServiceManagement

/// Launch at login via `SMAppService.mainApp`.
@MainActor
enum LoginItem {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Registered, but the user still has to allow it in System Settings, General, Login Items.
    static var requiresApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }

    /// Registers or unregisters the app as login item. Errors carry a German description for the UI.
    /// A failure is ignored when the service already ended up in the requested state.
    static func setEnabled(_ enabled: Bool) throws {
        let service = SMAppService.mainApp
        let statusBefore = service.status
        do {
            if enabled {
                guard statusBefore != .enabled else { return }
                try service.register()
            } else {
                guard statusBefore == .enabled || statusBefore == .requiresApproval else { return }
                try service.unregister()
            }
            Log.app.info("Login item \(enabled ? "registered" : "unregistered", privacy: .public), status \(service.status.logName, privacy: .public)")
        } catch {
            let statusAfter = service.status
            if enabled, statusAfter == .enabled || statusAfter == .requiresApproval { return }
            if !enabled, statusAfter == .notRegistered { return }
            Log.app.error("Login item change failed (status \(statusAfter.logName, privacy: .public)): \(error.localizedDescription, privacy: .public)")
            throw LoginItemError(enabling: enabled, status: statusAfter, underlying: error)
        }
    }

    /// Opens System Settings at General, Login Items (to approve the item).
    static func openSystemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}

/// User presentable (German) error of `LoginItem.setEnabled(_:)`.
struct LoginItemError: LocalizedError {
    let enabling: Bool
    let status: SMAppService.Status
    let underlying: Error

    var errorDescription: String? {
        let verb = enabling ? "aktiviert" : "deaktiviert"
        let headline = "„Beim Anmelden starten“ konnte nicht \(verb) werden."
        if status == .notFound {
            return headline + " macOS findet die App nicht als Anmeldeobjekt. FancyMacOSZones muss als signiertes App-Bundle laufen, zum Beispiel aus dem Ordner „Programme“."
        }
        return headline + " (\(underlying.localizedDescription))"
    }
}

private extension SMAppService.Status {
    var logName: String {
        switch self {
        case .notRegistered: return "notRegistered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown(\(rawValue))"
        }
    }
}

/// Command line control of the login item: `--login-item on|off|status [--output <path>]`.
/// Lets scripts move the login item between copies of the app (each copy registers itself).
@MainActor
enum LoginItemCommand {
    enum Action: String {
        case on, off, status
    }

    static func action(from arguments: [String]) -> Action? {
        guard let index = arguments.firstIndex(of: "--login-item"), index + 1 < arguments.count else { return nil }
        return Action(rawValue: arguments[index + 1])
    }

    /// Applies the action, writes one status line to stdout and `--output`, then terminates the app.
    static func run(_ action: Action, arguments: [String]) {
        var line: String
        do {
            switch action {
            case .on: try LoginItem.setEnabled(true)
            case .off: try LoginItem.setEnabled(false)
            case .status: break
            }
            line = "Anmeldestart: \(LoginItem.isEnabled ? "an" : (LoginItem.requiresApproval ? "wartet auf Freigabe" : "aus")) (\(Bundle.main.bundlePath))"
        } catch {
            line = "Fehler: \(error.localizedDescription)"
        }
        print(line)
        if let index = arguments.firstIndex(of: "--output"), index + 1 < arguments.count {
            try? (line + "\n").write(toFile: arguments[index + 1], atomically: true, encoding: .utf8)
        }
        NSApp.terminate(nil)
    }
}

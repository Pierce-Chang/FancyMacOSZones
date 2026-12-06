import AppKit
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, screens, displays, appearance, keyboard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "Allgemein"
        case .screens: return "Bildschirme"
        case .displays: return "Monitore"
        case .appearance: return "Darstellung"
        case .keyboard: return "Tastatur"
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .screens: return "display.2"
        case .displays: return "rectangle.2.swap"
        case .appearance: return "paintpalette"
        case .keyboard: return "keyboard"
        }
    }
}

/// Selected settings tab, shared between the window controller and the SwiftUI content.
@MainActor
final class SettingsRouter: ObservableObject {
    @Published var selectedTab: SettingsTab = .general
}

/// Actions the settings views trigger outside of the model.
@MainActor
struct SettingsActions {
    /// Opens the zone editor on the screen with the given id.
    var openEditor: (_ screenID: String) -> Void
}

/// Hosts the SwiftUI settings in an NSWindow.
@MainActor
final class SettingsWindowController {
    static let autosaveName = "FancyMacOSZones.SettingsWindow"
    static let defaultContentSize = NSSize(width: 680, height: 600)
    static let minimumContentSize = NSSize(width: 600, height: 460)

    private let model: AppModel
    private let permission: AccessibilityPermission
    private let router = SettingsRouter()
    private var window: NSWindow?

    init(model: AppModel, permission: AccessibilityPermission) {
        self.model = model
        self.permission = permission
    }

    func show(tab: SettingsTab = .general) {
        router.selectedTab = tab
        permission.refresh()

        let window = self.window ?? makeWindow()
        self.window = window

        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        moveOnScreenIfNeeded(window)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }

    private func makeWindow() -> NSWindow {
        let rootView = SettingsView(
            model: model,
            permission: permission,
            router: router,
            actions: SettingsActions(openEditor: { screenID in
                (NSApp.delegate as? AppDelegate)?.openEditor(screenID: screenID)
            })
        )
        let hosting = NSHostingController(rootView: rootView)
        // The window owns its size; SwiftUI only contributes the minimum.
        hosting.sizingOptions = [.minSize]

        let window = NSWindow(contentViewController: hosting)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.title = "FancyMacOSZones"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior.insert(.moveToActiveSpace)
        window.contentMinSize = Self.minimumContentSize
        window.setContentSize(Self.defaultContentSize)
        window.center()
        window.setFrameAutosaveName(Self.autosaveName)
        window.setFrameUsingName(Self.autosaveName)
        return window
    }

    /// A frame restored for a display that is no longer connected would leave the window invisible.
    private func moveOnScreenIfNeeded(_ window: NSWindow) {
        let frameCocoa = window.frame
        let isVisibleSomewhere = NSScreen.screens.contains { screen in
            screen.visibleFrame.intersection(frameCocoa).width >= 80
                && screen.visibleFrame.intersection(frameCocoa).height >= 40
        }
        if !isVisibleSomewhere {
            window.center()
        }
    }
}

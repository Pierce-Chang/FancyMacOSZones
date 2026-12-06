import SwiftUI
import ZonesCore

/// Root of the settings window: five tabs, every change applies immediately to `AppModel.config`.
struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var permission: AccessibilityPermission
    @ObservedObject var router: SettingsRouter
    let actions: SettingsActions

    var body: some View {
        TabView(selection: $router.selectedTab) {
            GeneralSettingsView(model: model, permission: permission)
                .settingsTabItem(.general)
            ScreensSettingsView(model: model, actions: actions)
                .settingsTabItem(.screens)
            DisplayProfilesSettingsView(model: model, profiles: .shared)
                .settingsTabItem(.displays)
            AppearanceSettingsView(model: model)
                .settingsTabItem(.appearance)
            KeyboardSettingsView(model: model)
                .settingsTabItem(.keyboard)
        }
        .padding(12)
        .frame(
            minWidth: SettingsWindowController.minimumContentSize.width,
            idealWidth: SettingsWindowController.defaultContentSize.width,
            maxWidth: .infinity,
            minHeight: SettingsWindowController.minimumContentSize.height,
            idealHeight: SettingsWindowController.defaultContentSize.height,
            maxHeight: .infinity
        )
    }
}

private extension View {
    func settingsTabItem(_ tab: SettingsTab) -> some View {
        tabItem {
            Label(tab.title, systemImage: tab.symbolName)
        }
        .tag(tab)
    }
}

import AppKit
import Combine
import ZonesCore

/// Menu bar item and its menu.
@MainActor
final class StatusMenuController: NSObject {
    private let model: AppModel
    private let permission: AccessibilityPermission
    /// Internal (not private) so the UI snapshot can dump the menu structure.
    let menu = NSMenu(title: "FancyMacOSZones")
    private var statusItem: NSStatusItem?
    private var cancellables = Set<AnyCancellable>()

    init(model: AppModel, permission: AccessibilityPermission) {
        self.model = model
        self.permission = permission
        super.init()
        menu.autoenablesItems = false
        menu.delegate = self
    }

    func install() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "FancyMacOSZones.StatusItem"
        item.menu = menu
        statusItem = item

        // Both publishers emit their current value on subscription, which sets the initial icon.
        model.$config
            .map(\.settings.paused)
            .removeDuplicates()
            .combineLatest(permission.$isTrusted.removeDuplicates())
            .sink { [weak self] paused, trusted in
                self?.updateButton(for: Status(paused: paused, trusted: trusted))
            }
            .store(in: &cancellables)
    }

    // MARK: - Status

    private enum Status {
        case active, paused, untrusted

        init(paused: Bool, trusted: Bool) {
            if !trusted {
                self = .untrusted
            } else {
                self = paused ? .paused : .active
            }
        }

        var title: String {
            switch self {
            case .active: return "Aktiv"
            case .paused: return "Pausiert"
            case .untrusted: return "Bedienungshilfen-Zugriff fehlt"
            }
        }

        var symbolName: String {
            switch self {
            case .active: return "rectangle.split.2x2"
            case .paused: return "rectangle.dashed"
            case .untrusted: return "exclamationmark.triangle"
            }
        }

        var indicatorColor: NSColor {
            switch self {
            case .active: return .systemGreen
            case .paused: return .systemOrange
            case .untrusted: return .systemRed
            }
        }
    }

    private func updateButton(for status: Status) {
        guard let button = statusItem?.button else { return }
        let description = "FancyMacOSZones: \(status.title)"
        let configuration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        if let image = NSImage(systemSymbolName: status.symbolName, accessibilityDescription: description)?
            .withSymbolConfiguration(configuration) {
            image.isTemplate = true
            button.image = image
            button.title = ""
        } else {
            button.image = nil
            button.title = "Zonen"
        }
        button.toolTip = description
        button.setAccessibilityLabel(description)
    }

    // MARK: - Menu content

    /// Payload of a layout menu item.
    private final class LayoutChoice {
        let screenID: String
        let layout: LayoutRef?

        init(screenID: String, layout: LayoutRef?) {
            self.screenID = screenID
            self.layout = layout
        }
    }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()

        let trusted = permission.isTrusted
        let paused = model.settings.paused
        let status = Status(paused: paused, trusted: trusted)
        let screens = model.screens
        let names = ScreenDisplayNames(screens: screens)

        menu.addItem(headerItem())
        menu.addItem(statusLineItem(status))

        if !trusted {
            menu.addItem(.separator())
            menu.addItem(actionItem("Bedienungshilfen-Zugriff erteilen…", action: #selector(grantAccessibility(_:)), symbol: "lock.shield"))
        }

        menu.addItem(.separator())
        menu.addItem(editorItem(screens: screens, names: names))
        for screen in screens {
            let title = screens.count == 1 ? "Layout" : "Layout: \(names.name(for: screen))"
            menu.addItem(layoutItem(for: screen, title: title))
        }
        menu.addItem(displayProfilesItem())

        menu.addItem(.separator())
        let pauseItem = actionItem("Pausieren", action: #selector(togglePause(_:)), symbol: "pause.circle")
        pauseItem.state = paused ? .on : .off
        menu.addItem(pauseItem)
        menu.addItem(actionItem("Einstellungen…", action: #selector(openSettings(_:)), keyEquivalent: ",", symbol: "gearshape"))

        menu.addItem(.separator())
        menu.addItem(actionItem("Über FancyMacOSZones", action: #selector(showAbout(_:)), symbol: "info.circle"))
        menu.addItem(actionItem("Beenden", action: #selector(quit(_:)), keyEquivalent: "q", symbol: "power"))
    }

    /// "Monitor-Profil" submenu: every profile (active one checked, shortcut shown) and the settings.
    private func displayProfilesItem() -> NSMenuItem {
        let item = NSMenuItem(title: "Monitor-Profil", action: nil, keyEquivalent: "")
        item.image = Self.symbol("rectangle.2.swap")
        let submenu = makeSubmenu(title: "Monitor-Profil")
        let manager = DisplayProfileManager.shared
        manager.refresh()
        let profiles = model.config.displayProfiles
        let activeID = manager.activeProfile?.id
        let settings = model.settings
        let modifierMask = NSEvent.ModifierFlags(rawValue: settings.profileHotkeyModifiers.keys.reduce(0) { $0 | $1.flagMask })
        if profiles.isEmpty {
            let empty = NSMenuItem(title: "Noch keine Profile", action: nil, keyEquivalent: "")
            empty.isEnabled = false
            submenu.addItem(empty)
        }
        for profile in profiles {
            let profileItem = NSMenuItem(title: profile.name, action: #selector(applyDisplayProfile(_:)), keyEquivalent: "")
            profileItem.target = self
            profileItem.representedObject = profile.id
            profileItem.state = profile.id == activeID ? .on : .off
            profileItem.isEnabled = !manager.isSwitching
            if settings.profileHotkeysEnabled, let number = profile.hotkeyNumber {
                profileItem.keyEquivalent = String(number)
                profileItem.keyEquivalentModifierMask = modifierMask
            }
            submenu.addItem(profileItem)
        }
        submenu.addItem(.separator())
        submenu.addItem(actionItem("Profile bearbeiten…", action: #selector(openDisplaySettings(_:)), symbol: "slider.horizontal.3"))
        item.submenu = submenu
        return item
    }

    private func headerItem() -> NSMenuItem {
        let item = NSMenuItem(title: "FancyMacOSZones", action: nil, keyEquivalent: "")
        item.attributedTitle = NSAttributedString(
            string: "FancyMacOSZones",
            attributes: [
                .font: NSFont.boldSystemFont(ofSize: NSFont.menuFont(ofSize: 0).pointSize),
                .foregroundColor: NSColor.labelColor,
            ]
        )
        item.isEnabled = false
        return item
    }

    private func statusLineItem(_ status: Status) -> NSMenuItem {
        let item = NSMenuItem(title: status.title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        let configuration = NSImage.SymbolConfiguration(pointSize: 9, weight: .regular)
            .applying(NSImage.SymbolConfiguration(paletteColors: [status.indicatorColor]))
        if let dot = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration) {
            dot.isTemplate = false
            item.image = dot
        }
        return item
    }

    private func editorItem(screens: [ScreenInfo], names: ScreenDisplayNames) -> NSMenuItem {
        let title = "Zonen bearbeiten…"
        guard screens.count > 1 else {
            let item = actionItem(title, action: #selector(openEditor(_:)), keyEquivalent: "e", symbol: "square.and.pencil")
            item.representedObject = screens.first?.id
            item.isEnabled = !screens.isEmpty
            return item
        }

        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = Self.symbol("square.and.pencil")
        let submenu = makeSubmenu(title: title)
        // representedObject nil means "screen under the mouse cursor".
        submenu.addItem(actionItem("Bildschirm unter dem Mauszeiger", action: #selector(openEditor(_:)), keyEquivalent: "e", symbol: "cursorarrow"))
        submenu.addItem(.separator())
        for screen in screens {
            let screenItem = actionItem(names.nameWithResolution(for: screen), action: #selector(openEditor(_:)), symbol: "display")
            screenItem.representedObject = screen.id
            submenu.addItem(screenItem)
        }
        item.submenu = submenu
        return item
    }

    private func layoutItem(for screen: ScreenInfo, title: String) -> NSMenuItem {
        let current = model.screenConfig(for: screen.id).layout
        let aspectRatio = Self.aspectRatio(of: screen)

        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.image = Self.symbol("square.grid.2x2")
        if #available(macOS 14.4, *) {
            item.subtitle = model.config.displayName(for: current)
        }

        let submenu = makeSubmenu(title: title)
        submenu.addItem(layoutChoiceItem(
            title: "Keine Zonen",
            choice: LayoutChoice(screenID: screen.id, layout: nil),
            isCurrent: current == nil,
            zonesNormalized: [],
            aspectRatio: aspectRatio
        ))
        submenu.addItem(.separator())

        for kind in TemplateKind.allCases {
            var currentCount: Int?
            if case .template(let currentKind, let count) = current, currentKind == kind {
                currentCount = min(max(count, kind.countRange.lowerBound), kind.countRange.upperBound)
            }
            let kindItem = NSMenuItem(title: kind.displayName, action: nil, keyEquivalent: "")
            kindItem.image = Self.symbol(kind.symbolName)
            kindItem.state = currentCount == nil ? .off : .on
            let kindMenu = makeSubmenu(title: kind.displayName)
            for count in kind.countRange {
                kindMenu.addItem(layoutChoiceItem(
                    title: Self.zoneCountTitle(count),
                    choice: LayoutChoice(screenID: screen.id, layout: .template(kind, count: count)),
                    isCurrent: currentCount == count,
                    zonesNormalized: kind.zones(count: count),
                    aspectRatio: aspectRatio
                ))
            }
            kindItem.submenu = kindMenu
            submenu.addItem(kindItem)
        }

        let customLayouts = model.config.customLayouts
        if !customLayouts.isEmpty {
            submenu.addItem(.separator())
            for layout in customLayouts {
                let name = layout.name.trimmingCharacters(in: .whitespacesAndNewlines)
                submenu.addItem(layoutChoiceItem(
                    title: name.isEmpty ? "Unbenanntes Layout" : name,
                    choice: LayoutChoice(screenID: screen.id, layout: .custom(layout.id)),
                    isCurrent: current == .custom(layout.id),
                    zonesNormalized: layout.zones,
                    aspectRatio: aspectRatio
                ))
            }
        }

        submenu.addItem(.separator())
        let editItem = actionItem("Bearbeiten…", action: #selector(openEditor(_:)), symbol: "square.and.pencil")
        editItem.representedObject = screen.id
        submenu.addItem(editItem)

        item.submenu = submenu
        return item
    }

    private func layoutChoiceItem(
        title: String,
        choice: LayoutChoice,
        isCurrent: Bool,
        zonesNormalized: [CGRect],
        aspectRatio: CGFloat
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(chooseLayout(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = choice
        item.state = isCurrent ? .on : .off
        item.image = Self.layoutGlyph(zonesNormalized: zonesNormalized, aspectRatio: aspectRatio)
        return item
    }

    private func actionItem(_ title: String, action: Selector, keyEquivalent: String = "", symbol: String? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        if let symbol {
            item.image = Self.symbol(symbol)
        }
        return item
    }

    private func makeSubmenu(title: String) -> NSMenu {
        let submenu = NSMenu(title: title)
        submenu.autoenablesItems = false
        return submenu
    }

    // MARK: - Actions

    private var appDelegate: AppDelegate? {
        NSApp.delegate as? AppDelegate
    }

    @objc private func chooseLayout(_ sender: NSMenuItem) {
        guard let choice = sender.representedObject as? LayoutChoice else { return }
        model.updateScreenConfig(choice.screenID) { $0.layout = choice.layout }
        Log.app.info("Layout of \(choice.screenID, privacy: .public) set to \(self.model.config.displayName(for: choice.layout), privacy: .public)")
    }

    @objc private func openEditor(_ sender: NSMenuItem) {
        appDelegate?.openEditor(screenID: sender.representedObject as? String)
    }

    @objc private func grantAccessibility(_ sender: NSMenuItem) {
        permission.request()
        appDelegate?.showOnboarding()
    }

    @objc private func togglePause(_ sender: NSMenuItem) {
        if let appDelegate {
            appDelegate.togglePaused()
        } else {
            model.config.settings.paused.toggle()
        }
    }

    @objc private func applyDisplayProfile(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? UUID,
              let profile = model.config.displayProfiles.first(where: { $0.id == id }) else { return }
        DisplayProfileManager.shared.apply(profile)
    }

    @objc private func openDisplaySettings(_ sender: NSMenuItem) {
        appDelegate?.openSettings(tab: .displays)
    }

    @objc private func openSettings(_ sender: NSMenuItem) {
        appDelegate?.openSettings()
    }

    @objc private func showAbout(_ sender: NSMenuItem) {
        NSApp.activate()
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func quit(_ sender: NSMenuItem) {
        NSApp.terminate(nil)
    }

    // MARK: - Images

    private static func symbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }

    private static func zoneCountTitle(_ count: Int) -> String {
        count == 1 ? "1 Zone" : "\(count) Zonen"
    }

    /// Width to height ratio of the screen's work area, used for layout glyphs.
    private static func aspectRatio(of screen: ScreenInfo) -> CGFloat {
        let visibleFrameCocoa = screen.visibleFrame
        guard visibleFrameCocoa.width > 0, visibleFrameCocoa.height > 0 else { return 16.0 / 10.0 }
        return visibleFrameCocoa.width / visibleFrameCocoa.height
    }

    /// Small template image of a layout: the screen outline with its zones filled.
    private static func layoutGlyph(zonesNormalized: [CGRect], aspectRatio: CGFloat) -> NSImage {
        let height: CGFloat = 12
        let ratio = aspectRatio.isFinite ? min(max(aspectRatio, 0.6), 2.4) : 1.6
        let size = NSSize(width: (height * ratio).rounded(), height: height)
        let drawableZones = zonesNormalized.filter { zone in
            zone.origin.x.isFinite && zone.origin.y.isFinite && zone.width.isFinite && zone.height.isFinite
                && zone.width > 0 && zone.height > 0
        }

        // Flipped drawing context: origin top-left like the normalized zones.
        let image = NSImage(size: size, flipped: true) { bounds in
            let outlineRect = bounds.insetBy(dx: 0.5, dy: 0.5)
            let outline = NSBezierPath(roundedRect: outlineRect, xRadius: 2, yRadius: 2)
            outline.lineWidth = 1
            NSColor.black.withAlphaComponent(0.85).setStroke()
            outline.stroke()

            let contentRect = outlineRect.insetBy(dx: 1.5, dy: 1.5)
            NSColor.black.withAlphaComponent(0.55).setFill()
            for zone in drawableZones {
                let zoneRect = CGRect(
                    x: contentRect.minX + zone.minX * contentRect.width,
                    y: contentRect.minY + zone.minY * contentRect.height,
                    width: zone.width * contentRect.width,
                    height: zone.height * contentRect.height
                )
                guard zoneRect.width > 1.5, zoneRect.height > 1.5 else { continue }
                NSBezierPath(roundedRect: zoneRect.insetBy(dx: 0.5, dy: 0.5), xRadius: 1, yRadius: 1).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}

extension StatusMenuController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === self.menu else { return }
        permission.refresh()
        model.refreshScreens()
        rebuild(menu)
    }
}

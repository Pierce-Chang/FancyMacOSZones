import AppKit
import Carbon.HIToolbox
import ZonesCore

/// Four character code 'FMZn' that marks this app's hotkeys.
private let hotKeySignature: OSType = "FMZn".utf8.reduce(0) { ($0 << 8) | OSType($1) }

/// Global hotkeys via Carbon `RegisterEventHotKey` (no extra permission needed).
@MainActor
final class HotKeyManager {
    enum Action: Hashable {
        case previousZone
        case nextZone
        /// 0-based zone index.
        case zone(Int)
        case openEditor
        /// Display profile shortcut, number key 1...9.
        case displayProfile(Int)
    }

    var handler: ((Action) -> Void)?

    /// True while at least one hotkey is registered.
    var isRegistered: Bool { !hotKeyRefs.isEmpty }

    private var hotKeyRefs: [EventHotKeyRef] = []
    private var actionsByID: [UInt32: Action] = [:]
    private var eventHandlerRef: EventHandlerRef?
    private var profileHotKeyRefs: [EventHotKeyRef] = []
    /// Hotkey ids of display profiles start here (zone hotkeys use 1...12).
    private static let profileIDBase: UInt32 = 100
    private static let numberKeyCodes = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    /// Key bindings in registration order. Virtual key codes are layout independent (ANSI positions).
    private static let bindings: [(keyCode: Int, action: Action)] = [
        (kVK_LeftArrow, .previousZone),
        (kVK_RightArrow, .nextZone),
        (kVK_ANSI_1, .zone(0)),
        (kVK_ANSI_2, .zone(1)),
        (kVK_ANSI_3, .zone(2)),
        (kVK_ANSI_4, .zone(3)),
        (kVK_ANSI_5, .zone(4)),
        (kVK_ANSI_6, .zone(5)),
        (kVK_ANSI_7, .zone(6)),
        (kVK_ANSI_8, .zone(7)),
        (kVK_ANSI_9, .zone(8)),
        (kVK_ANSI_E, .openEditor),
    ]

    init() {}

    /// Virtual key codes of all hotkeys (to spot shortcuts of other apps on the same keys).
    static var keyCodes: Set<Int> {
        Set(bindings.map(\.keyCode))
    }

    /// Unregisters everything, then registers ←, →, 1…9 and E with the given modifiers.
    /// Registers nothing unless the modifiers contain ⌃, ⌥ or ⌘ (plain or ⇧-only keys would break typing).
    func register(modifiers: [ModifierKey]) {
        unregisterAll()

        let carbonModifiers = Self.carbonModifiers(for: modifiers)
        let commandLike = UInt32(cmdKey) | UInt32(optionKey) | UInt32(controlKey)
        guard carbonModifiers & commandLike != 0 else {
            Log.hotkeys.error("Hotkeys need ⌃, ⌥ or ⌘ as modifier, nothing registered")
            return
        }
        guard installEventHandlerIfNeeded() else { return }

        let symbols = Self.symbols(for: modifiers)
        var failures: [String] = []
        for (offset, binding) in Self.bindings.enumerated() {
            let id = UInt32(offset + 1)
            var hotKeyRef: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(binding.keyCode),
                carbonModifiers,
                EventHotKeyID(signature: hotKeySignature, id: id),
                GetApplicationEventTarget(),
                OptionBits(0),
                &hotKeyRef
            )
            if status == noErr, let hotKeyRef {
                hotKeyRefs.append(hotKeyRef)
                actionsByID[id] = binding.action
            } else {
                failures.append("\(binding.action) (\(status))")
            }
        }

        if failures.isEmpty {
            Log.hotkeys.info("Registered \(self.hotKeyRefs.count, privacy: .public) hotkeys with \(symbols, privacy: .public)")
        } else {
            Log.hotkeys.error("Registered \(self.hotKeyRefs.count, privacy: .public) hotkeys with \(symbols, privacy: .public), failed: \(failures.joined(separator: ", "), privacy: .public)")
        }
    }

    func unregisterAll() {
        for hotKeyRef in hotKeyRefs {
            let status = UnregisterEventHotKey(hotKeyRef)
            if status != noErr {
                Log.hotkeys.error("UnregisterEventHotKey failed: \(status, privacy: .public)")
            }
        }
        if !hotKeyRefs.isEmpty {
            Log.hotkeys.info("Unregistered \(self.hotKeyRefs.count, privacy: .public) hotkeys")
        }
        hotKeyRefs.removeAll()
        actionsByID = actionsByID.filter { $0.key >= Self.profileIDBase }
    }

    /// Registers the display profile shortcuts (number keys 1...9) with their own modifiers.
    func registerProfiles(modifiers: [ModifierKey], numbers: [Int]) {
        unregisterProfiles()
        let carbonModifiers = Self.carbonModifiers(for: modifiers)
        let commandLike = UInt32(cmdKey) | UInt32(optionKey) | UInt32(controlKey)
        guard carbonModifiers & commandLike != 0, !numbers.isEmpty, installEventHandlerIfNeeded() else { return }
        for number in Set(numbers).sorted() where (1...9).contains(number) {
            let id = Self.profileIDBase + UInt32(number)
            var hotKeyRef: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(Self.numberKeyCodes[number - 1]),
                carbonModifiers,
                EventHotKeyID(signature: hotKeySignature, id: id),
                GetApplicationEventTarget(),
                OptionBits(0),
                &hotKeyRef
            )
            if status == noErr, let hotKeyRef {
                profileHotKeyRefs.append(hotKeyRef)
                actionsByID[id] = .displayProfile(number)
            } else {
                Log.hotkeys.error("Profile hotkey \(number) could not be registered: \(status, privacy: .public)")
            }
        }
        Log.hotkeys.info("Registered \(self.profileHotKeyRefs.count, privacy: .public) display profile hotkeys with \(Self.symbols(for: modifiers), privacy: .public)")
    }

    func unregisterProfiles() {
        for hotKeyRef in profileHotKeyRefs {
            UnregisterEventHotKey(hotKeyRef)
        }
        profileHotKeyRefs.removeAll()
        actionsByID = actionsByID.filter { $0.key < Self.profileIDBase }
    }

    /// Display rows for the settings, e.g. ("⌃⌥⌘←", "Fenster in vorherige Zone").
    static func shortcutList(modifiers: [ModifierKey]) -> [(keys: String, action: String)] {
        let symbols = symbols(for: modifiers)
        return [
            (keys: "\(symbols)←", action: "Fenster in vorherige Zone"),
            (keys: "\(symbols)→", action: "Fenster in nächste Zone"),
            (keys: "\(symbols)1 … 9", action: "Fenster in Zone 1 bis 9"),
            (keys: "\(symbols)E", action: "Zonen-Editor öffnen"),
        ]
    }

    // MARK: - Private

    /// Called by the Carbon callback on the main thread. Returns false for ids this manager does not own.
    fileprivate func handleHotKey(_ hotKeyID: EventHotKeyID) -> Bool {
        guard hotKeyID.signature == hotKeySignature, let action = actionsByID[hotKeyID.id] else { return false }
        Log.hotkeys.debug("Hotkey pressed: \(String(describing: action), privacy: .public)")
        handler?(action)
        return true
    }

    /// Installs the `kEventHotKeyPressed` handler on the application event target once.
    private func installEventHandlerIfNeeded() -> Bool {
        if eventHandlerRef != nil { return true }

        // The handler keeps the sink alive for as long as it is installed (the rest of the process
        // lifetime), and the sink only holds the manager weakly: the callback can never reach a
        // deallocated manager, even if its owner forgets `unregisterAll()`.
        let sink = HotKeyEventSink(manager: self)
        let userData = Unmanaged.passRetained(sink).toOpaque()
        var eventSpec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var handlerRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, userData -> OSStatus in
                guard let event, let userData else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr else { return status }
                let sink = Unmanaged<HotKeyEventSink>.fromOpaque(userData).takeUnretainedValue()
                // Events of the application event target are dispatched on the main thread.
                let handled = MainActor.assumeIsolated { sink.deliver(hotKeyID) }
                return handled ? OSStatus(noErr) : OSStatus(eventNotHandledErr)
            },
            1,
            &eventSpec,
            userData,
            &handlerRef
        )
        guard status == noErr, let handlerRef else {
            Unmanaged<HotKeyEventSink>.fromOpaque(userData).release()
            Log.hotkeys.error("InstallEventHandler failed: \(status, privacy: .public)")
            return false
        }
        eventHandlerRef = handlerRef
        return true
    }

    private static func carbonModifiers(for modifiers: [ModifierKey]) -> UInt32 {
        var flags: UInt32 = 0
        for modifier in Set(modifiers) {
            switch modifier {
            case .shift: flags |= UInt32(shiftKey)
            case .control: flags |= UInt32(controlKey)
            case .option: flags |= UInt32(optionKey)
            case .command: flags |= UInt32(cmdKey)
            }
        }
        return flags
    }

    /// Modifier symbols in canonical order ⌃⌥⇧⌘.
    static func symbols(for modifiers: [ModifierKey]) -> String {
        ModifierKey.canonicalOrder.filter { modifiers.contains($0) }.map(\.symbol).joined()
    }
}

/// Weak bridge from the Carbon callback (`userData`) to the manager.
@MainActor
private final class HotKeyEventSink {
    weak var manager: HotKeyManager?

    init(manager: HotKeyManager) {
        self.manager = manager
    }

    func deliver(_ hotKeyID: EventHotKeyID) -> Bool {
        manager?.handleHotKey(hotKeyID) ?? false
    }
}

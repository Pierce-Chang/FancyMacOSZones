import AppKit
import IOKit
import ZonesCore

/// An external display the window server knows, connected or software-disconnected.
struct PhysicalDisplay: Identifiable, Equatable {
    /// `KnownDisplay.id` (EDID key).
    let id: String
    let displayID: CGDirectDisplayID
    /// Product name from the display's EDID, nil if unknown.
    let productName: String?
    let isOnline: Bool
    let isMain: Bool
    /// Display UUID (zone layout key), only while connected.
    let screenID: String?
}

/// Connects and disconnects displays in software, like BetterDisplay does.
///
/// macOS has no public API for this: the private SkyLight functions `SLSConfigureDisplayEnabled` (switch a
/// display on or off) and `SLSGetDisplayList` (lists disconnected displays too) are loaded at runtime, so a
/// missing symbol only disables the feature (`isAvailable`). The built-in display is never touched.
@MainActor
enum DisplaySwitcher {
    private typealias DisplayListFunction = @convention(c) (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> Int32
    private typealias ConfigureEnabledFunction = @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> Int32

    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let getDisplayList: DisplayListFunction? = symbol("SLSGetDisplayList")
    private static let configureEnabled: ConfigureEnabledFunction? =
        symbol("SLSConfigureDisplayEnabled") ?? symbol("CGSConfigureDisplayEnabled")

    static var isAvailable: Bool {
        getDisplayList != nil && configureEnabled != nil
    }

    /// External displays, connected or not. Placeholder slots (vendor 0) and built-in displays are skipped.
    static func externalDisplays() -> [PhysicalDisplay] {
        guard let getDisplayList else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard getDisplayList(UInt32(ids.count), &ids, &count) == 0 else { return [] }

        let online = Set(onlineDisplayIDs())
        let main = CGMainDisplayID()
        let names = productNames()
        var seenKeys = Set<String>()
        return ids.prefix(Int(count)).compactMap { displayID in
            let vendor = CGDisplayVendorNumber(displayID)
            guard vendor != 0, CGDisplayIsBuiltin(displayID) == 0 else { return nil }
            let baseKey = KnownDisplay.key(vendor: vendor, model: CGDisplayModelNumber(displayID), serial: CGDisplaySerialNumber(displayID))
            // Two identical displays without serial number: keep them apart by display id.
            let key = seenKeys.contains(baseKey) ? "\(baseKey)#\(displayID)" : baseKey
            seenKeys.insert(key)
            let isOnline = online.contains(displayID)
            return PhysicalDisplay(
                id: key,
                displayID: displayID,
                productName: names[baseKey],
                isOnline: isOnline,
                isMain: displayID == main,
                screenID: isOnline ? uuidString(of: displayID) : nil
            )
        }
    }

    static func isOnline(_ displayID: CGDirectDisplayID) -> Bool {
        onlineDisplayIDs().contains(displayID)
    }

    /// Connects or disconnects a display. Returns false if the window server refused the change.
    @discardableResult
    static func setEnabled(_ displayID: CGDirectDisplayID, _ enabled: Bool) -> Bool {
        guard let configureEnabled else { return false }
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        let status = configureEnabled(config, displayID, enabled)
        guard status == 0 else {
            CGCancelDisplayConfiguration(config)
            Log.app.error("Display \(displayID) could not be \(enabled ? "connected" : "disconnected", privacy: .public): \(status)")
            return false
        }
        return CGCompleteDisplayConfiguration(config, .permanently) == .success
    }

    /// Gives `displayID` the menu bar by moving it to the origin of the global space, keeping the arrangement.
    @discardableResult
    static func makeMain(_ displayID: CGDirectDisplayID) -> Bool {
        guard isOnline(displayID) else { return false }
        guard CGMainDisplayID() != displayID else { return true }
        let originAX = CGDisplayBounds(displayID).origin
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        for id in activeDisplayIDs() {
            let bounds = CGDisplayBounds(id)
            CGConfigureDisplayOrigin(config, id, Int32(bounds.minX - originAX.x), Int32(bounds.minY - originAX.y))
        }
        return CGCompleteDisplayConfiguration(config, .permanently) == .success
    }

    /// Restarts the Dock when it sits on another display than the main one. With "Displays have separate
    /// Spaces" the Dock keeps its display when the main display changes; launchd relaunches it at once, on the
    /// main display. Returns whether the Dock was restarted.
    @discardableResult
    static func moveDockToMainDisplay() -> Bool {
        guard let dock = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
              let windows = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        let frames = windows.compactMap { info -> CGRect? in
            guard info[kCGWindowOwnerPID as String] as? pid_t == dock.processIdentifier,
                  info[kCGWindowLayer as String] as? Int == dockLevel,
                  let bounds = info[kCGWindowBounds as String] as? NSDictionary
            else { return nil }
            return CGRect(dictionaryRepresentation: bounds as CFDictionary)
        }
        let main = CGDisplayBounds(CGMainDisplayID())
        guard !frames.isEmpty, !frames.contains(where: { main.contains(CGPoint(x: $0.midX, y: $0.midY)) }) else {
            return false
        }
        return kill(dock.processIdentifier, SIGTERM) == 0
    }

    // MARK: - Private

    private static func symbol<T>(_ name: String) -> T? {
        guard let skyLight, let pointer = dlsym(skyLight, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    private static func onlineDisplayIDs() -> [CGDirectDisplayID] {
        displayIDs(CGGetOnlineDisplayList)
    }

    private static func activeDisplayIDs() -> [CGDirectDisplayID] {
        displayIDs(CGGetActiveDisplayList)
    }

    private static func displayIDs(_ list: (UInt32, UnsafeMutablePointer<CGDirectDisplayID>?, UnsafeMutablePointer<UInt32>?) -> CGError) -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard list(UInt32(ids.count), &ids, &count) == .success else { return [] }
        return Array(ids.prefix(Int(count)))
    }

    private static func uuidString(of displayID: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(displayID)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String?
    }

    /// Product names from the EDID data in the I/O Registry (also for disconnected displays), keyed like
    /// `KnownDisplay.key`. Apple silicon exposes them on the `IOMobileFramebufferShim` services.
    private static func productNames() -> [String: String] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOMobileFramebufferShim"), &iterator) == KERN_SUCCESS else {
            return [:]
        }
        defer { IOObjectRelease(iterator) }
        var names: [String: String] = [:]
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard let attributes = IORegistryEntryCreateCFProperty(service, "DisplayAttributes" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? [String: Any],
                  let product = attributes["ProductAttributes"] as? [String: Any],
                  let name = product["ProductName"] as? String,
                  let manufacturer = product["ManufacturerID"] as? String,
                  let vendor = pnpVendorNumber(manufacturer),
                  let model = (product["ProductID"] as? NSNumber)?.uint32Value
            else { continue }
            let serial = (product["SerialNumber"] as? NSNumber)?.uint32Value ?? 0
            names[KnownDisplay.key(vendor: vendor, model: model, serial: serial)] = name
        }
        return names
    }

    /// EDID manufacturer id ("BNQ") to the vendor number CoreGraphics reports (5 bits per letter).
    private static func pnpVendorNumber(_ id: String) -> UInt32? {
        let letters = Array(id.uppercased().unicodeScalars)
        guard letters.count == 3 else { return nil }
        var value: UInt32 = 0
        for letter in letters {
            guard letter.value >= 65, letter.value <= 90 else { return nil }
            value = (value << 5) | (letter.value - 64)
        }
        return value
    }
}

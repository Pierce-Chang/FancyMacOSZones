import AppKit
import CoreGraphics

/// Swallows right mouse clicks while a window is being dragged, so the app under the cursor does not
/// open its context menu when the user toggles the zones with the secondary button.
///
/// Backed by an active `CGEventTap` (needs the Accessibility permission) that is enabled only during a
/// drag; the rest of the time no event passes through it. A swallowed right mouse down also swallows its
/// matching up and drag events, even if the drag ends in between.
@MainActor
final class SecondaryClickInterceptor {
    /// Called on the main thread for every swallowed right mouse down.
    var onSecondaryDown: (() -> Void)?

    private var tap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var wantsActive = false
    private var swallowedDownPending = false

    /// True while right clicks are swallowed and reported through `onSecondaryDown`.
    var isIntercepting: Bool {
        tap != nil && wantsActive
    }

    /// Creates the (disabled) tap. Fails without the Accessibility permission; safe to call repeatedly.
    @discardableResult
    func install() -> Bool {
        if tap != nil { return true }
        let mask = (1 << CGEventType.rightMouseDown.rawValue)
            | (1 << CGEventType.rightMouseUp.rawValue)
            | (1 << CGEventType.rightMouseDragged.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: secondaryClickTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            Log.drag.error("Could not create the right click event tap (Accessibility permission missing?)")
            return false
        }
        CGEvent.tapEnable(tap: tap, enable: false)
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.tap = tap
        runLoopSource = source
        return true
    }

    func uninstall() {
        wantsActive = false
        swallowedDownPending = false
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        tap = nil
        runLoopSource = nil
    }

    /// Starts or stops swallowing right clicks. Stopping waits for the up of a swallowed down.
    func setActive(_ active: Bool) {
        wantsActive = active
        guard let tap else { return }
        if active {
            CGEvent.tapEnable(tap: tap, enable: true)
        } else if !swallowedDownPending {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
    }

    /// Decides inside the tap callback; true drops the event.
    fileprivate func shouldSwallow(_ type: CGEventType) -> Bool {
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            if let tap, wantsActive || swallowedDownPending {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            return false
        case .rightMouseDown:
            guard wantsActive else { return false }
            swallowedDownPending = true
            // Out of the callback, so the tap answers fast.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.onSecondaryDown?()
                }
            }
            return true
        case .rightMouseDragged:
            return swallowedDownPending
        case .rightMouseUp:
            guard swallowedDownPending else { return false }
            swallowedDownPending = false
            if !wantsActive, let tap {
                CGEvent.tapEnable(tap: tap, enable: false)
            }
            return true
        default:
            return false
        }
    }
}

/// C callback of the tap. The run loop source lives on the main run loop, so this runs on the main thread.
private let secondaryClickTapCallback: CGEventTapCallBack = { _, type, event, userInfo in
    guard let userInfo else { return Unmanaged.passUnretained(event) }
    let interceptor = Unmanaged<SecondaryClickInterceptor>.fromOpaque(userInfo).takeUnretainedValue()
    let swallow = MainActor.assumeIsolated {
        interceptor.shouldSwallow(type)
    }
    return swallow ? nil : Unmanaged.passUnretained(event)
}

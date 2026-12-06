import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ZonesCore

/// Collects the self-test report and mirrors every line to stdout as it is written.
@MainActor
final class SelfTestReport {
    private(set) var lines: [String] = []
    private(set) var passCount = 0
    private(set) var failCount = 0
    private(set) var skipCount = 0

    var succeeded: Bool { failCount == 0 }
    var text: String { lines.joined(separator: "\n") + "\n" }

    func info(_ text: String) {
        emit(text)
    }

    /// Indented detail line below a step.
    func detail(_ text: String) {
        emit("      " + text)
    }

    func pass(_ text: String) {
        passCount += 1
        emit("PASS  " + text)
        Log.selfTest.info("PASS \(text, privacy: .public)")
    }

    func fail(_ text: String) {
        failCount += 1
        emit("FAIL  " + text)
        Log.selfTest.error("FAIL \(text, privacy: .public)")
    }

    func skip(_ text: String) {
        skipCount += 1
        emit("SKIP  " + text)
        Log.selfTest.info("SKIP \(text, privacy: .public)")
    }

    private func emit(_ line: String) {
        lines.append(line)
        try? FileHandle.standardOutput.write(contentsOf: Data((line + "\n").utf8))
    }
}

/// Number and rect formatting for the report.
enum SelfTestFormat {
    static func number(_ value: CGFloat) -> String {
        guard value.isFinite, abs(value) < 1_000_000_000 else { return "?" }
        let rounded = value.rounded()
        if abs(value - rounded) < 0.05 {
            return String(Int(rounded))
        }
        return String(format: "%.1f", Double(value))
    }

    static func rect(_ rect: CGRect) -> String {
        "x=\(number(rect.minX)) y=\(number(rect.minY)) w=\(number(rect.width)) h=\(number(rect.height))"
    }

    static func size(_ size: CGSize) -> String {
        "\(number(size.width)) × \(number(size.height))"
    }

    static func onOff(_ value: Bool) -> String {
        value ? "an" : "aus"
    }
}

/// Compares a window frame with the expected zone frame (both AX).
enum SelfTestFrameCheck {
    enum Verdict {
        /// Every edge within the tolerance.
        case exact
        /// Smaller than the zone but inside it (apps with size increments).
        case insideZone
        /// At the zone origin but larger (apps with a minimum size).
        case minimumSize
        case mismatch

        var isSuccess: Bool { self != .mismatch }

        var note: String {
            switch self {
            case .exact: return "exakt"
            case .insideZone: return "innerhalb der Zone (Größenraster der App)"
            case .minimumSize: return "am Zonenursprung, größer als die Zone (Mindestgröße der App)"
            case .mismatch: return "weicht ab"
            }
        }
    }

    static func verdict(actualAX: CGRect, expectedAX: CGRect, tolerance: CGFloat = 2) -> Verdict {
        if SnapMath.maxEdgeDeviation(actualAX, expectedAX) <= tolerance {
            return .exact
        }
        let expandedAX = expectedAX.insetBy(dx: -tolerance, dy: -tolerance)
        if expandedAX.contains(actualAX) {
            return .insideZone
        }
        let atOrigin = abs(actualAX.minX - expectedAX.minX) <= tolerance && abs(actualAX.minY - expectedAX.minY) <= tolerance
        if atOrigin, actualAX.width >= expectedAX.width - tolerance, actualAX.height >= expectedAX.height - tolerance {
            return .minimumSize
        }
        return .mismatch
    }
}

/// The helper process started with `--test-window` and its AX window.
@MainActor
final class SelfTestHelper {
    let process: Process
    let window: AXWindow

    var pid: pid_t { process.processIdentifier }

    private init(process: Process, window: AXWindow) {
        self.process = process
        self.window = window
    }

    /// Starts the helper from this executable and waits up to 5 s for its window.
    static func launch(report: SelfTestReport) async -> SelfTestHelper? {
        guard let executablePath = Bundle.main.executablePath else {
            report.fail("Pfad des Programms unbekannt, das Testfenster kann nicht gestartet werden.")
            return nil
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = ["--test-window"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            report.fail("Testfenster konnte nicht gestartet werden: \(error.localizedDescription)")
            return nil
        }

        let pid = process.processIdentifier
        let start = Date()
        while Date().timeIntervalSince(start) < 5 {
            guard process.isRunning else {
                report.fail("Der Testfenster-Prozess hat sich vorzeitig beendet (Status \(process.terminationStatus)).")
                return nil
            }
            if let window = findWindow(pid: pid) {
                let milliseconds = Int(Date().timeIntervalSince(start) * 1000)
                report.pass("Testfenster gestartet (PID \(pid), Fenster nach \(milliseconds) ms gefunden)")
                return SelfTestHelper(process: process, window: window)
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        report.fail("Kein Fenster des Testfensters nach 5 s gefunden (PID \(pid)).")
        process.terminate()
        return nil
    }

    private static func findWindow(pid: pid_t) -> AXWindow? {
        let windows = AXWindow.windows(ofPID: pid).filter { $0.frame != nil }
        return windows.first { $0.title == SelfTest.testWindowTitle } ?? windows.first
    }

    /// Makes the helper the frontmost app and raises its window (Accessibility, works from the background).
    func bringToFront() {
        let appElement = AXUIElementCreateApplication(pid)
        if let trueValue = kCFBooleanTrue {
            let result = AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, trueValue)
            if result != .success {
                Log.selfTest.debug("Setting the helper frontmost failed: \(result.rawValue)")
            }
        }
        let raise = AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
        if raise != .success {
            Log.selfTest.debug("Raising the helper window failed: \(raise.rawValue)")
        }
    }

    func terminate() {
        if process.isRunning {
            process.terminate()
        }
    }
}

/// Posts synthetic HID events for the drag self-test and remembers what it pressed, so everything can
/// be released again.
@MainActor
final class SelfTestInput {
    private let source = CGEventSource(stateID: .hidSystemState)
    /// Modifier flags currently held, applied to every mouse event.
    private(set) var flags: CGEventFlags = []
    private var isMouseDown = false
    private var heldModifiers: [ModifierKey] = []

    @discardableResult
    func mouse(_ type: CGEventType, atAX pointAX: CGPoint, delta: CGVector = .zero) -> Bool {
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: pointAX, mouseButton: .left) else {
            return false
        }
        event.flags = flags
        switch type {
        case .leftMouseDown:
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            isMouseDown = true
        case .leftMouseUp:
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            isMouseDown = false
        case .leftMouseDragged:
            event.setIntegerValueField(.mouseEventDeltaX, value: Int64(delta.dx.rounded()))
            event.setIntegerValueField(.mouseEventDeltaY, value: Int64(delta.dy.rounded()))
        default:
            break
        }
        event.post(tap: .cghidEventTap)
        return true
    }

    /// Presses or releases a modifier key (posted as a flags changed event).
    @discardableResult
    func modifier(_ key: ModifierKey, down: Bool) -> Bool {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: Self.virtualKeyCode(for: key), keyDown: down) else {
            return false
        }
        let mask = CGEventFlags(rawValue: UInt64(key.flagMask))
        if down {
            flags.insert(mask)
            heldModifiers.append(key)
        } else {
            flags.remove(mask)
            heldModifiers.removeAll { $0 == key }
        }
        event.type = .flagsChanged
        event.flags = flags
        event.post(tap: .cghidEventTap)
        return true
    }

    /// Right mouse down and up at a point (the left button state is kept).
    func rightClick(atAX pointAX: CGPoint) {
        for type in [CGEventType.rightMouseDown, .rightMouseUp] {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: pointAX, mouseButton: .right) else { continue }
            event.flags = flags
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cghidEventTap)
            usleep(30_000)
        }
    }

    /// Presses and releases a key.
    func key(_ code: CGKeyCode) {
        for down in [true, false] {
            CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)?.post(tap: .cghidEventTap)
        }
    }

    /// Releases the mouse button and every held modifier.
    func releaseAll(atAX pointAX: CGPoint) {
        if isMouseDown {
            mouse(.leftMouseUp, atAX: pointAX)
        }
        for key in heldModifiers.reversed() {
            modifier(key, down: false)
        }
    }

    /// Moves the cursor without posting events (AX / Quartz coordinates).
    static func warpCursor(toAX pointAX: CGPoint) {
        _ = CGWarpMouseCursorPosition(pointAX)
        // Re-associating ends the short input suppression that follows a warp.
        _ = CGAssociateMouseAndMouseCursorPosition(1)
    }

    static func virtualKeyCode(for key: ModifierKey) -> CGKeyCode {
        switch key {
        case .shift: return CGKeyCode(kVK_Shift)
        case .control: return CGKeyCode(kVK_Control)
        case .option: return CGKeyCode(kVK_Option)
        case .command: return CGKeyCode(kVK_Command)
        }
    }
}

/// Window server queries for the self test.
enum SelfTestWindows {
    /// Number of on-screen pop-up menu windows (context menus) owned by a process.
    static func popUpMenus(ofPID pid: pid_t) -> Int {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return 0 }
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow))
        return list.filter { info in
            (info[kCGWindowOwnerPID as String] as? Int).map { pid_t($0) } == pid
                && (info[kCGWindowLayer as String] as? Int) == menuLevel
        }.count
    }
}

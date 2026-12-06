import AppKit
import ApplicationServices
import Carbon.HIToolbox
import ZonesCore

enum SelfTestMode: Equatable {
    case testWindow
    case selfTest(output: URL)
    case selfTestDrag(output: URL)
    /// Renders the app's own windows to PNG files next to the report (no screen recording needed).
    case snapshotUI(output: URL)
}

/// Command line self tests, see docs/SPEC.md section 7.
@MainActor
enum SelfTest {
    /// Title of the helper window shown with `--test-window`.
    static let testWindowTitle = "FancyMacOSZones Testfenster"
    /// Frame size of the helper window.
    static let testWindowSize = CGSize(width: 520, height: 360)
    private static let testWindowLifetime: Duration = .seconds(60)
    /// Hard limit for a whole test run, in case something hangs.
    private static let watchdogSeconds: Double = 120
    private static let defaultBundleID = "dev.pierce.FancyMacOSZones"

    /// Objects that must stay alive while the helper window or a test runs.
    private static var retainedObjects: [AnyObject] = []

    /// `~/Library/Logs/FancyMacOSZones/selftest.txt`
    static var defaultOutputURL: URL {
        let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
        return library
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("FancyMacOSZones", isDirectory: true)
            .appendingPathComponent("selftest.txt", isDirectory: false)
    }

    // MARK: - Mode parsing

    /// Parses `--test-window`, `--self-test`, `--self-test-drag` and `--output <path>` (also
    /// `--output=<path>`). Unknown arguments are ignored. nil means normal app start.
    static func mode(from arguments: [String]) -> SelfTestMode? {
        var wantsTestWindow = false
        var wantsSelfTest = false
        var wantsDragTest = false
        var wantsSnapshot = false
        var output: URL?

        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            switch argument {
            case "--test-window":
                wantsTestWindow = true
            case "--self-test":
                wantsSelfTest = true
            case "--self-test-drag":
                wantsDragTest = true
            case "--snapshot-ui":
                wantsSnapshot = true
            case "--start-size":
                if index + 1 < arguments.count {
                    let parts = arguments[index + 1].split(separator: "x").compactMap { Double($0) }
                    if parts.count == 2 { dragStartSize = CGSize(width: parts[0], height: parts[1]) }
                    index += 1
                }
            case "--zone":
                if index + 1 < arguments.count, let number = Int(arguments[index + 1]), number >= 1 {
                    dragZoneIndex = number - 1
                    index += 1
                }
            case "--target":
                if index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") {
                    dragTargetBundleID = arguments[index + 1]
                    index += 1
                }
            case "--output":
                if index + 1 < arguments.count, !arguments[index + 1].hasPrefix("--") {
                    output = outputURL(fromPath: arguments[index + 1]) ?? output
                    index += 1
                }
            default:
                if argument.hasPrefix("--output=") {
                    output = outputURL(fromPath: String(argument.dropFirst("--output=".count))) ?? output
                }
            }
            index += 1
        }

        if wantsTestWindow { return .testWindow }
        if wantsSnapshot { return .snapshotUI(output: output ?? defaultOutputURL) }
        if wantsDragTest { return .selfTestDrag(output: output ?? defaultOutputURL) }
        if wantsSelfTest { return .selfTest(output: output ?? defaultOutputURL) }
        return nil
    }

    /// Bundle id from `--target <id>`: the drag test then uses the first standard window of that running
    /// app instead of the helper window, and puts the window back afterwards.
    private(set) static var dragTargetBundleID: String?
    /// Size from `--start-size <w>x<h>`: the drag test window gets this size before the test.
    private(set) static var dragStartSize: CGSize?
    /// 0-based target zone from `--zone <n>` (1-based on the command line).
    private(set) static var dragZoneIndex = 0

    private static func outputURL(fromPath path: String) -> URL? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let expanded = (trimmed as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL
    }

    // MARK: - Helper window

    /// Helper process mode: shows a plain test window and nothing else.
    static func runTestWindow() {
        NSApplication.shared.setActivationPolicy(.regular)

        let size = testWindowSize
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = testWindowTitle
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.contentView = makeTestWindowContent()

        // Frame (not content) of 520 × 360, centered in the work area of the primary screen.
        if let primary = NSScreen.screens.first {
            let areaCocoa = primary.visibleFrame
            let frameCocoa = CGRect(
                x: (areaCocoa.midX - size.width / 2).rounded(),
                y: (areaCocoa.midY - size.height / 2).rounded(),
                width: size.width,
                height: size.height
            )
            window.setFrame(frameCocoa, display: false)
        } else {
            window.center()
        }

        let delegate = TestWindowDelegate()
        window.delegate = delegate
        retainedObjects = [window, delegate]

        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate()
        Log.selfTest.info("Test window shown")

        // exit instead of terminate(_:): the helper must not run the app's termination work.
        Task { @MainActor in
            try? await Task.sleep(for: testWindowLifetime)
            exit(0)
        }
    }

    /// Frame-based layout on purpose: Auto Layout constraints of the label could impose a minimum window
    /// size and keep the window from shrinking into small zones.
    private static func makeTestWindowContent() -> NSView {
        let container = NSView(frame: CGRect(origin: .zero, size: testWindowSize))
        let label = NSTextField(labelWithString: "Testfenster für den Selbsttest von FancyMacOSZones.\nEs schließt sich nach 60 Sekunden automatisch.")
        label.alignment = .center
        label.maximumNumberOfLines = 2
        label.sizeToFit()
        let labelSize = label.frame.size
        label.frame = CGRect(
            x: ((container.bounds.width - labelSize.width) / 2).rounded(),
            y: ((container.bounds.height - labelSize.height) / 2).rounded(),
            width: labelSize.width,
            height: labelSize.height
        )
        label.autoresizingMask = [.minXMargin, .maxXMargin, .minYMargin, .maxYMargin]
        container.addSubview(label)
        return container
    }

    /// Ends the helper process when its window is closed.
    private final class TestWindowDelegate: NSObject, NSWindowDelegate {
        func windowWillClose(_ notification: Notification) {
            exit(0)
        }
    }

    // MARK: - Test runs

    /// Runs the test asynchronously and terminates the process with exit code 0 or 1.
    static func run(_ mode: SelfTestMode, app: AppDelegate) {
        switch mode {
        case .testWindow:
            runTestWindow()
        case .selfTest(let output):
            startRun(output: output) { report in
                await runSnapTest(app: app, report: report)
            }
        case .selfTestDrag(let output):
            startRun(output: output) { report in
                await runDragTest(app: app, report: report)
            }
        case .snapshotUI(let output):
            startRun(output: output) { report in
                await runUISnapshot(app: app, report: report, directory: output.deletingLastPathComponent())
            }
        }
    }

    private static func startRun(output: URL, _ body: @escaping @MainActor (SelfTestReport) async -> Void) {
        // A closed stdout must not kill the run before the report file is written.
        signal(SIGPIPE, SIG_IGN)
        startWatchdog()
        Task { @MainActor in
            let report = SelfTestReport()
            await body(report)
            finish(report: report, output: output)
        }
    }

    /// Exits with status 1 if the run does not finish in time (works even if the main thread hangs).
    private static func startWatchdog() {
        let seconds = watchdogSeconds
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + seconds) {
            let message = "FAIL  Selbsttest nach \(Int(seconds)) s abgebrochen (Zeitüberschreitung)\n"
            try? FileHandle.standardError.write(contentsOf: Data(message.utf8))
            exit(1)
        }
    }

    private static func finish(report: SelfTestReport, output: URL) {
        report.info("")
        let counts = "\(report.passCount) bestanden, \(report.failCount) fehlgeschlagen, \(report.skipCount) übersprungen"
        report.info(report.succeeded ? "ERGEBNIS: PASS (\(counts))" : "ERGEBNIS: FAIL (\(counts))")

        var exitCode: Int32 = report.succeeded ? 0 : 1
        do {
            try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
            try report.text.write(to: output, atomically: true, encoding: .utf8)
            try? FileHandle.standardOutput.write(contentsOf: Data("Bericht gespeichert: \(output.path)\n".utf8))
        } catch {
            let message = "Bericht konnte nicht gespeichert werden (\(output.path)): \(error.localizedDescription)\n"
            try? FileHandle.standardError.write(contentsOf: Data(message.utf8))
            exitCode = 1
        }
        Log.selfTest.info("Self-test finished with exit code \(exitCode)")
        // Short delay so the helper can terminate and output is flushed.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            exit(exitCode)
        }
    }

    // MARK: - Snap test (--self-test)

    private static func runSnapTest(app: AppDelegate, report: SelfTestReport) async {
        reportEnvironment(app: app, report: report, title: "Snap-Test (--self-test)")
        runBasicChecks(app: app, report: report)

        guard AXIsProcessTrusted() else {
            report.skip("Fenstertest übersprungen: Bedienungshilfen-Zugriff fehlt (Systemeinstellungen > Datenschutz & Sicherheit > Bedienungshilfen).")
            return
        }
        let snapper = app.snapper ?? retained(WindowSnapper(model: app.model))
        guard let helper = await SelfTestHelper.launch(report: report) else { return }
        defer { helper.terminate() }

        // Give the helper a moment to finish window setup.
        try? await Task.sleep(for: .milliseconds(300))
        guard let initialFrameAX = helper.window.frame, SnapMath.isUsable(initialFrameAX) else {
            report.fail("Rahmen des Testfensters nicht lesbar.")
            return
        }
        report.info("Testfenster (AX): \(SelfTestFormat.rect(initialFrameAX))")
        guard let screen = Screens.screen(containingCocoaRect: Screens.toCocoa(initialFrameAX)) else {
            report.fail("Kein Bildschirm für das Testfenster gefunden.")
            return
        }

        var zoneFramesCocoa = app.model.zoneFrames(for: screen)
        if zoneFramesCocoa.isEmpty {
            let spacing = CGFloat(app.model.screenConfig(for: screen.id).spacing)
            zoneFramesCocoa = ZoneGeometry.frames(
                forNormalized: TemplateKind.columns.zones(count: 3),
                in: screen.visibleFrame,
                spacing: spacing
            )
            report.info("Bildschirm \"\(screen.name)\" hat keine Zonen, der Test nutzt ersatzweise Spalten (3).")
        }

        for index in 0..<min(3, zoneFramesCocoa.count) {
            let zoneCocoa = zoneFramesCocoa[index]
            let expectedAX = Screens.toAX(zoneCocoa)
            let applied = snapper.snap(
                helper.window,
                toCocoaRect: zoneCocoa,
                originalFrame: helper.window.frame,
                screenID: screen.id,
                zoneIndices: [index]
            )
            // Longer than the snapper's drift check (150 ms).
            try? await Task.sleep(for: .milliseconds(350))
            guard let actualAX = helper.window.frame else {
                report.fail("Zone \(index + 1): Rahmen nach dem Einrasten nicht lesbar")
                continue
            }
            let verdict = SelfTestFrameCheck.verdict(actualAX: actualAX, expectedAX: expectedAX)
            let line = "Zone \(index + 1): \(verdict.note)"
            if verdict.isSuccess {
                report.pass(line)
            } else {
                report.fail(line + (applied ? "" : " (AX-Aufruf fehlgeschlagen)"))
            }
            report.detail("Soll (AX): \(SelfTestFormat.rect(expectedAX))")
            report.detail("Ist  (AX): \(SelfTestFormat.rect(actualAX))")
        }

        await checkRestoreOnUnsnap(app: app, snapper: snapper, helper: helper, initialFrameAX: initialFrameAX, report: report)
    }

    /// Checks that need no Accessibility permission: the Cocoa to AX conversion against the display
    /// bounds of the window server, every zone frame inside its work area and a lossless config round trip.
    private static func runBasicChecks(app: AppDelegate, report: SelfTestReport) {
        let model = app.model
        let screens = Screens.all()
        if screens.isEmpty {
            report.fail("Keine Bildschirme gefunden.")
        }
        for (index, screen) in screens.enumerated() {
            let label = "[\(index + 1)] \(screen.name)"
            // Quartz reports display bounds in AX coordinates, so the converted Cocoa frame must match them.
            if screen.displayID != 0 {
                let frameAX = Screens.toAX(screen.frame)
                let displayBoundsAX = CGDisplayBounds(screen.displayID)
                if SnapMath.maxEdgeDeviation(frameAX, displayBoundsAX) <= 0.5 {
                    report.pass("\(label): Koordinatenumrechnung passt zum Fensterserver")
                } else {
                    report.fail("\(label): Koordinatenumrechnung weicht vom Fensterserver ab")
                    report.detail("Umgerechnet (AX): \(SelfTestFormat.rect(frameAX))")
                    report.detail("Fensterserver (AX): \(SelfTestFormat.rect(displayBoundsAX))")
                }
            } else {
                report.skip("\(label): Display-ID unbekannt, Koordinatenvergleich übersprungen")
            }

            let zoneFramesCocoa = model.zoneFrames(for: screen)
            guard !zoneFramesCocoa.isEmpty else { continue }
            // Zone edges are rounded to whole points and may stick out by half a point.
            let workAreaCocoa = screen.visibleFrame.insetBy(dx: -1, dy: -1)
            let misplaced = zoneFramesCocoa.indices.filter { zoneIndex in
                let zoneCocoa = zoneFramesCocoa[zoneIndex]
                return !SnapMath.isUsable(zoneCocoa) || !workAreaCocoa.contains(zoneCocoa)
            }
            if misplaced.isEmpty {
                let zones = zoneFramesCocoa.count == 1 ? "1 Zone liegt" : "\(zoneFramesCocoa.count) Zonen liegen"
                report.pass("\(label): \(zones) im Arbeitsbereich")
            } else {
                report.fail("\(label): Zonen \(misplaced.map { $0 + 1 }) liegen nicht im Arbeitsbereich")
            }
        }

        if let problem = model.configLoadProblem {
            // The test runs on defaults then; the file itself is left as it is.
            report.fail("Konfigurationsdatei ist \(problem), die App nutzt Standardwerte: \(model.storageURL.path)")
        }
        do {
            let decoded = try AppConfig.decode(from: model.config.encoded())
            if decoded == model.config {
                report.pass("Konfiguration bleibt beim Speichern und Laden unverändert")
            } else {
                report.fail("Konfiguration ändert sich beim Speichern und Laden")
            }
        } catch {
            report.fail("Konfiguration lässt sich nicht speichern oder laden: \(error.localizedDescription)")
        }
        report.info("")
    }

    /// Restore-on-unsnap without input events: the drag controller calls the same snapper method when a
    /// drag of a snapped window begins.
    private static func checkRestoreOnUnsnap(app: AppDelegate, snapper: WindowSnapper, helper: SelfTestHelper, initialFrameAX: CGRect, report: SelfTestReport) async {
        guard app.model.settings.restoreSizeOnUnsnap else {
            report.skip("Größe beim Herausziehen wiederherstellen: Einstellung ist aus")
            return
        }
        guard let snappedAX = helper.window.frame else {
            report.fail("Größe beim Herausziehen wiederherstellen: Rahmen nicht lesbar")
            return
        }
        let cursorAX = CGPoint(x: snappedAX.midX, y: snappedAX.minY + 10)
        let restored = snapper.restoreSizeIfSnapped(helper.window, currentFrame: snappedAX, cursorAX: cursorAX)
        try? await Task.sleep(for: .milliseconds(250))
        let afterAX = helper.window.frame
        let expected = SelfTestFormat.size(initialFrameAX.size)
        if restored, let afterAX,
           abs(afterAX.width - initialFrameAX.width) <= 2, abs(afterAX.height - initialFrameAX.height) <= 2 {
            report.pass("Größe beim Herausziehen wiederhergestellt (\(expected))")
        } else {
            let actual = afterAX.map { SelfTestFormat.size($0.size) } ?? "unbekannt"
            report.fail("Größe beim Herausziehen nicht wiederhergestellt (Soll \(expected), Ist \(actual))")
        }
    }

    // MARK: - Drag test (--self-test-drag)

    private static func runDragTest(app: AppDelegate, report: SelfTestReport) async {
        reportEnvironment(app: app, report: report, title: "Drag-Test (--self-test-drag)")
        report.info("Bitte Maus und Tastatur während des Tests nicht benutzen.")

        app.permission.refresh()
        guard AXIsProcessTrusted() else {
            report.fail("Der Drag-Test braucht den Bedienungshilfen-Zugriff (Systemeinstellungen > Datenschutz & Sicherheit > Bedienungshilfen).")
            return
        }
        guard CGPreflightPostEventAccess() else {
            report.fail("Synthetische Eingaben sind nicht erlaubt (Bedienungshilfen-Zugriff prüfen).")
            return
        }
        let others = otherRunningInstances()
        guard others.isEmpty else {
            let pids = others.map { String($0.processIdentifier) }.joined(separator: ", ")
            report.fail("Eine andere Instanz von FancyMacOSZones läuft bereits (PID \(pids)). Bitte beenden und den Test erneut starten, sonst rastet sie das Testfenster ebenfalls ein.")
            return
        }
        let settings = app.model.settings
        guard !settings.paused else {
            report.fail("FancyMacOSZones ist pausiert, Ziehen ist deaktiviert. Pause aufheben und erneut testen.")
            return
        }
        if settings.excludedBundleIDs.contains(Bundle.main.bundleIdentifier ?? defaultBundleID) {
            report.fail("FancyMacOSZones steht selbst in der Liste der ausgeschlossenen Apps, das Testfenster wäre ignoriert.")
            return
        }

        let controller = dragController(for: app)
        controller.start()
        defer { controller.stop() }
        guard controller.isRunning else {
            report.fail("Die Ereignisüberwachung konnte nicht gestartet werden.")
            return
        }

        guard let subject = await dragSubject(report: report) else { return }
        defer { subject.cleanup() }
        subject.bringToFront()
        if let size = dragStartSize, let screen = Screens.all().first {
            let originAX = Screens.toAX(screen.visibleFrame).origin
            subject.window.setFrame(CGRect(origin: CGPoint(x: originAX.x + 80, y: originAX.y + 20), size: size))
        }
        try? await Task.sleep(for: .milliseconds(400))

        guard let initialFrameAX = subject.window.frame, SnapMath.isUsable(initialFrameAX) else {
            report.fail("Rahmen des Testfensters nicht lesbar.")
            return
        }
        report.info("Testfenster (AX): \(SelfTestFormat.rect(initialFrameAX))")
        guard let screen = Screens.screen(containingCocoaRect: Screens.toCocoa(initialFrameAX)) else {
            report.fail("Kein Bildschirm für das Testfenster gefunden.")
            return
        }
        let zoneFramesCocoa = app.model.zoneFrames(for: screen)
        guard zoneFramesCocoa.indices.contains(dragZoneIndex) else {
            report.fail("Bildschirm \"\(screen.name)\" hat keine Zone \(dragZoneIndex + 1).")
            return
        }
        let targetZoneCocoa = zoneFramesCocoa[dragZoneIndex]

        // Title bar: right of the window buttons, left of a centered title.
        let grabAX = CGPoint(x: initialFrameAX.minX + min(120, initialFrameAX.width / 3), y: initialFrameAX.minY + 12)
        guard let hit = AXWindow.window(atAXPoint: grabAX), hit.pid == subject.pid else {
            report.fail("Die Titelleiste des Testfensters ist verdeckt (Punkt AX \(SelfTestFormat.number(grabAX.x)), \(SelfTestFormat.number(grabAX.y))).")
            return
        }
        report.pass("Titelleiste des Testfensters ist frei")

        let targetCocoa = dragTargetPoint(inZone: dragZoneIndex, zoneFramesCocoa: zoneFramesCocoa, settings: settings)
        let targetAX = Screens.toAX(targetCocoa)
        let expectedHighlight = ZoneHitTester.zones(
            at: targetCocoa,
            in: zoneFramesCocoa,
            sensitivityRadius: CGFloat(max(0, settings.sensitivityRadius)),
            algorithm: settings.overlapAlgorithm
        )
        let modifier: ModifierKey? = settings.activationMode == .holdModifier ? settings.activationModifier : nil
        report.info("Ziehen: von AX (\(SelfTestFormat.number(grabAX.x)), \(SelfTestFormat.number(grabAX.y))) nach AX (\(SelfTestFormat.number(targetAX.x)), \(SelfTestFormat.number(targetAX.y))), Taste: \(modifier?.displayName ?? "keine (immer aktiv)")")

        let savedCursorAX = Screens.toAX(NSEvent.mouseLocation)
        let input = SelfTestInput()
        defer {
            input.releaseAll(atAX: targetAX)
            SelfTestInput.warpCursor(toAX: savedCursorAX)
        }

        await performDrag(input: input, from: grabAX, to: targetAX, modifier: modifier)

        // Before releasing: zones must be active with zone 1 highlighted.
        let before = controller.diagnostics
        report.info("Zustand vor dem Loslassen: \(before.phase), aktiv: \(before.isActive ? "ja" : "nein"), hervorgehoben: \(before.highlighted.map { $0 + 1 }), Maustasten: \(NSEvent.pressedMouseButtons), Modifier: \(NSEvent.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue)")
        if let reason = before.lastIgnoreReason {
            report.detail("Letzter Ignorier-Grund: \(reason)")
        }
        let overlayVisible = (app.overlay ?? retainedOverlay)?.isVisible ?? false
        if overlayVisible {
            report.pass("Zonen-Overlay ist während des Ziehens sichtbar")
        } else {
            report.fail("Zonen-Overlay ist während des Ziehens nicht sichtbar")
        }
        if before.isActive, before.highlighted == expectedHighlight {
            report.pass("Hervorgehobene Zonen: \(before.highlighted.map { $0 + 1 })")
        } else {
            report.fail("Hervorgehobene Zonen: \(before.highlighted.map { $0 + 1 }), erwartet \(expectedHighlight.map { $0 + 1 })")
        }

        input.mouse(.leftMouseUp, atAX: targetAX)
        try? await Task.sleep(for: .milliseconds(40))
        if let modifier {
            input.modifier(modifier, down: false)
        }
        try? await Task.sleep(for: .milliseconds(500))

        let snapRequests = controller.diagnostics.snapRequests
        report.info("Snap-Anforderungen des Drag-Controllers: \(snapRequests)")
        let validHighlight = expectedHighlight.filter { zoneFramesCocoa.indices.contains($0) }
        let expectedCocoa = validHighlight.isEmpty ? targetZoneCocoa : ZoneGeometry.union(validHighlight.map { zoneFramesCocoa[$0] })
        let expectedAX = Screens.toAX(expectedCocoa)
        guard let actualAX = subject.window.frame else {
            report.fail("Rahmen des Testfensters nach dem Loslassen nicht lesbar")
            return
        }
        let verdict = SelfTestFrameCheck.verdict(actualAX: actualAX, expectedAX: expectedAX)
        if verdict.isSuccess {
            report.pass("Fenster nach dem Ziehen eingerastet: \(verdict.note)")
        } else {
            report.fail("Fenster nach dem Ziehen nicht eingerastet")
        }
        report.detail("Soll (AX): \(SelfTestFormat.rect(expectedAX))")
        report.detail("Ist  (AX): \(SelfTestFormat.rect(actualAX))")

        guard verdict.isSuccess else { return }
        if settings.restoreSizeOnUnsnap, settings.activationMode == .holdModifier {
            await checkUnsnapDrag(input: input, window: subject.window, snappedAX: actualAX, originalSize: initialFrameAX.size, report: report)
        } else {
            report.skip("Herausziehen: braucht \"Größe wiederherstellen\" und den Modus \"Taste halten\"")
        }
        if settings.secondaryButtonToggles, settings.activationMode == .holdModifier {
            await checkSecondaryToggleDrag(
                input: input, subject: subject, controller: controller,
                zoneIndex: dragZoneIndex, zoneFramesCocoa: zoneFramesCocoa, settings: settings, report: report
            )
        } else {
            report.skip("Rechtsklick beim Ziehen: braucht \"Sekundäre Maustaste\" und den Modus \"Taste halten\"")
        }
    }

    /// Drags the window again without the modifier and right-clicks halfway: the zones must turn on, the
    /// window must snap on release, and the app must not open a context menu (the click is swallowed).
    private static func checkSecondaryToggleDrag(
        input: SelfTestInput,
        subject: DragSubject,
        controller: DragSnapController,
        zoneIndex: Int,
        zoneFramesCocoa: [CGRect],
        settings: AppSettings,
        report: SelfTestReport
    ) async {
        try? await Task.sleep(for: .milliseconds(300))
        guard let startAX = subject.window.frame else {
            report.fail("Rechtsklick beim Ziehen: Rahmen nicht lesbar")
            return
        }
        let grabAX = CGPoint(x: startAX.minX + min(120, startAX.width / 3), y: startAX.minY + 12)
        let targetAX = Screens.toAX(dragTargetPoint(inZone: zoneIndex, zoneFramesCocoa: zoneFramesCocoa, settings: settings))
        report.info("Ziehen mit Rechtsklick (ohne Taste): von AX (\(SelfTestFormat.number(grabAX.x)), \(SelfTestFormat.number(grabAX.y))) nach AX (\(SelfTestFormat.number(targetAX.x)), \(SelfTestFormat.number(targetAX.y)))")

        input.mouse(.leftMouseDown, atAX: grabAX)
        try? await Task.sleep(for: .milliseconds(80))
        let steps = 20
        var previousAX = grabAX
        for step in 1...steps {
            let progress = CGFloat(step) / CGFloat(steps)
            let pointAX = CGPoint(x: grabAX.x + (targetAX.x - grabAX.x) * progress, y: grabAX.y + (targetAX.y - grabAX.y) * progress)
            input.mouse(.leftMouseDragged, atAX: pointAX, delta: CGVector(dx: pointAX.x - previousAX.x, dy: pointAX.y - previousAX.y))
            previousAX = pointAX
            try? await Task.sleep(for: .milliseconds(15))
            if step == 8 {
                input.rightClick(atAX: pointAX)
                try? await Task.sleep(for: .milliseconds(120))
            }
        }
        try? await Task.sleep(for: .milliseconds(150))

        let state = controller.diagnostics
        if state.isActive, state.highlighted.contains(zoneIndex) {
            report.pass("Rechtsklick beim Ziehen aktiviert die Zonen")
        } else {
            report.fail("Rechtsklick beim Ziehen aktiviert die Zonen nicht (aktiv: \(state.isActive ? "ja" : "nein"), hervorgehoben: \(state.highlighted.map { $0 + 1 }))")
        }
        let menus = SelfTestWindows.popUpMenus(ofPID: subject.pid)
        if menus == 0 {
            report.pass("Kein Kontextmenü der App geöffnet")
        } else {
            report.fail("Die App hat ein Kontextmenü geöffnet (\(menus) Menüfenster)")
        }

        input.mouse(.leftMouseUp, atAX: targetAX)
        try? await Task.sleep(for: .milliseconds(500))
        if SelfTestWindows.popUpMenus(ofPID: subject.pid) > 0 {
            input.key(CGKeyCode(kVK_Escape))
        }
        let expectedAX = Screens.toAX(zoneFramesCocoa[zoneIndex])
        if let actualAX = subject.window.frame, SelfTestFrameCheck.verdict(actualAX: actualAX, expectedAX: expectedAX).isSuccess {
            report.pass("Fenster nach Rechtsklick-Aktivierung eingerastet")
        } else {
            report.fail("Fenster nach Rechtsklick-Aktivierung nicht eingerastet")
            report.detail("Soll (AX): \(SelfTestFormat.rect(expectedAX))")
            report.detail("Ist  (AX): \(subject.window.frame.map { SelfTestFormat.rect($0) } ?? "unbekannt")")
        }
    }

    /// Window the drag test moves: the helper window, or a window of the app given with `--target`.
    private struct DragSubject {
        let window: AXWindow
        let pid: pid_t
        let bringToFront: () -> Void
        let cleanup: () -> Void
    }

    private static func dragSubject(report: SelfTestReport) async -> DragSubject? {
        guard let bundleID = dragTargetBundleID else {
            guard let helper = await SelfTestHelper.launch(report: report) else { return nil }
            return DragSubject(window: helper.window, pid: helper.pid, bringToFront: { helper.bringToFront() }, cleanup: { helper.terminate() })
        }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first(where: { !$0.isTerminated }) else {
            report.fail("Ziel-App \(bundleID) läuft nicht.")
            return nil
        }
        let pid = app.processIdentifier
        guard let window = AXWindow.windows(ofPID: pid).first(where: { $0.isSnappable && $0.frame != nil }),
              let originalFrameAX = window.frame else {
            report.fail("Ziel-App \(bundleID) hat kein verschiebbares Fenster.")
            return nil
        }
        report.pass("Ziel-App \(bundleID) (PID \(pid)), Fenster \"\(window.title ?? "")\"")
        return DragSubject(
            window: window,
            pid: pid,
            bringToFront: {
                app.activate()
                AXUIElementPerformAction(window.element, kAXRaiseAction as CFString)
            },
            cleanup: { window.setFrame(originalFrameAX) }
        )
    }

    /// Drags the snapped window out of its zone without the modifier, like a user would. The window
    /// must get its pre-snap size back, and keep it after the mouse is released.
    private static func checkUnsnapDrag(input: SelfTestInput, window: AXWindow, snappedAX: CGRect, originalSize: CGSize, report: SelfTestReport) async {
        let grabAX = CGPoint(x: snappedAX.minX + min(120, snappedAX.width / 3), y: snappedAX.minY + 12)
        let targetAX = CGPoint(x: grabAX.x + 60, y: grabAX.y + 180)
        report.info("Herausziehen ohne Taste: von AX (\(SelfTestFormat.number(grabAX.x)), \(SelfTestFormat.number(grabAX.y))) nach AX (\(SelfTestFormat.number(targetAX.x)), \(SelfTestFormat.number(targetAX.y)))")

        await performDrag(input: input, from: grabAX, to: targetAX, modifier: nil)
        let duringAX = window.frame
        input.mouse(.leftMouseUp, atAX: targetAX)
        try? await Task.sleep(for: .milliseconds(600))
        let afterAX = window.frame

        let expected = SelfTestFormat.size(originalSize)
        let during = duringAX.map { SelfTestFormat.size($0.size) } ?? "unbekannt"
        report.detail("Größe während des Ziehens: \(during)")
        guard let afterAX else {
            report.fail("Herausziehen: Rahmen nach dem Loslassen nicht lesbar")
            return
        }
        if abs(afterAX.width - originalSize.width) <= 2, abs(afterAX.height - originalSize.height) <= 2 {
            report.pass("Herausziehen stellt die Größe wieder her (\(expected))")
        } else {
            report.fail("Herausziehen stellt die Größe nicht wieder her (Soll \(expected), Ist \(SelfTestFormat.size(afterAX.size)))")
        }
        // The window stays under the cursor (title bar), unless its full height did not fit below its
        // top edge at the drag start: then it is moved up into the work area after the drag.
        let workAreaAX = Screens.screen(containingCocoaPoint: Screens.toCocoa(grabAX)).map { Screens.toAX($0.visibleFrame) }
        let fitsBelowCursor = workAreaAX.map { snappedAX.minY + originalSize.height <= $0.maxY + 1 } ?? true
        if fitsBelowCursor {
            if afterAX.minX <= targetAX.x, targetAX.x <= afterAX.maxX, afterAX.minY <= targetAX.y, targetAX.y <= afterAX.minY + 40 {
                report.pass("Fenster bleibt beim Herausziehen unter dem Mauszeiger")
            } else {
                report.fail("Fenster liegt nach dem Herausziehen nicht unter dem Mauszeiger")
            }
        } else if let workAreaAX, afterAX.maxY <= workAreaAX.maxY + 1, afterAX.minY >= workAreaAX.minY - 1 {
            report.pass("Hohes Fenster wurde nach dem Loslassen in den Arbeitsbereich geschoben")
        } else {
            report.fail("Hohes Fenster ragt nach dem Loslassen aus dem Arbeitsbereich")
        }
        report.detail("Ist (AX): \(SelfTestFormat.rect(afterAX))")
    }

    /// Mouse down on the title bar, about 20 drag steps with short pauses, the activation modifier
    /// pressed after the first steps (as a user would). The mouse up is posted by the caller.
    private static func performDrag(input: SelfTestInput, from startAX: CGPoint, to endAX: CGPoint, modifier: ModifierKey?) async {
        input.mouse(.leftMouseDown, atAX: startAX)
        try? await Task.sleep(for: .milliseconds(80))

        let steps = 20
        var previousAX = startAX
        for step in 1...steps {
            if step == 3, let modifier {
                input.modifier(modifier, down: true)
                try? await Task.sleep(for: .milliseconds(40))
            }
            let progress = CGFloat(step) / CGFloat(steps)
            let pointAX = CGPoint(
                x: startAX.x + (endAX.x - startAX.x) * progress,
                y: startAX.y + (endAX.y - startAX.y) * progress
            )
            input.mouse(.leftMouseDragged, atAX: pointAX, delta: CGVector(dx: pointAX.x - previousAX.x, dy: pointAX.y - previousAX.y))
            previousAX = pointAX
            try? await Task.sleep(for: .milliseconds(15))
        }
        // A few timer ticks of the drag controller at the final position.
        try? await Task.sleep(for: .milliseconds(150))
    }

    /// A point inside zone `index` (Cocoa) where the hit test selects exactly that zone, as close to the
    /// zone center as possible. Overlapping layouts may cover the center with another zone.
    private static func dragTargetPoint(inZone index: Int, zoneFramesCocoa: [CGRect], settings: AppSettings) -> CGPoint {
        let zoneCocoa = zoneFramesCocoa[index]
        let centerCocoa = CGPoint(x: zoneCocoa.midX, y: zoneCocoa.midY)
        let radius = CGFloat(max(0, settings.sensitivityRadius))
        var best: (point: CGPoint, distance: CGFloat)?
        let divisions = 8
        for column in 1..<divisions {
            for row in 1..<divisions {
                let pointCocoa = CGPoint(
                    x: zoneCocoa.minX + zoneCocoa.width * CGFloat(column) / CGFloat(divisions),
                    y: zoneCocoa.minY + zoneCocoa.height * CGFloat(row) / CGFloat(divisions)
                )
                let hits = ZoneHitTester.zones(at: pointCocoa, in: zoneFramesCocoa, sensitivityRadius: radius, algorithm: settings.overlapAlgorithm)
                guard hits == [index] else { continue }
                let distance = hypot(pointCocoa.x - centerCocoa.x, pointCocoa.y - centerCocoa.y)
                if best == nil || distance < (best?.distance ?? .infinity) {
                    best = (pointCocoa, distance)
                }
            }
        }
        return best?.point ?? centerCocoa
    }

    // MARK: - Shared helpers

    private static var retainedOverlay: ZoneOverlayController?

    /// The app's drag controller, or a private one if the app did not create it.
    private static func dragController(for app: AppDelegate) -> DragSnapController {
        if let controller = app.dragController {
            return controller
        }
        let overlay = app.overlay ?? retained(ZoneOverlayController(model: app.model))
        retainedOverlay = overlay
        let snapper = app.snapper ?? retained(WindowSnapper(model: app.model))
        return retained(DragSnapController(model: app.model, permission: app.permission, overlay: overlay, snapper: snapper))
    }

    private static func retained<T: AnyObject>(_ object: T) -> T {
        retainedObjects.append(object)
        return object
    }

    /// Other processes of this app (by bundle id), without this process.
    private static func otherRunningInstances() -> [NSRunningApplication] {
        let bundleID = Bundle.main.bundleIdentifier ?? defaultBundleID
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != ownPID && !$0.isTerminated }
    }

    private static func reportEnvironment(app: AppDelegate, report: SelfTestReport, title: String) {
        let model = app.model
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current

        report.info("FancyMacOSZones Selbsttest: \(title)")
        report.info("Zeit: \(formatter.string(from: Date()))")
        report.info("Version: \(version) (\(build)), macOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        report.info("Programm: \(Bundle.main.executablePath ?? "unbekannt")")
        report.info("Bedienungshilfen-Zugriff: \(AXIsProcessTrusted() ? "erteilt" : "fehlt")")

        let settings = model.settings
        report.info("Einstellungen: \(settings.activationMode.displayName), Aktivierung \(settings.activationModifier.symbol), Spannen \(settings.spanModifier.symbol), Sekundärtaste \(SelfTestFormat.onOff(settings.secondaryButtonToggles)), alle Bildschirme \(SelfTestFormat.onOff(settings.showZonesOnAllScreens)), Größe wiederherstellen \(SelfTestFormat.onOff(settings.restoreSizeOnUnsnap)), Radius \(SelfTestFormat.number(CGFloat(settings.sensitivityRadius))) pt, Überlappung \(settings.overlapAlgorithm.displayName), pausiert \(settings.paused ? "ja" : "nein"), ausgeschlossene Apps \(settings.excludedBundleIDs.count)")

        let screens = Screens.all()
        report.info("Bildschirme: \(screens.count)")
        for (index, screen) in screens.enumerated() {
            report.info("  [\(index + 1)] \(screen.name) (\(screen.resolutionDescription))\(screen.isPrimary ? ", Hauptbildschirm" : "")")
            report.detail("ID: \(screen.id)")
            report.detail("Frame (Cocoa): \(SelfTestFormat.rect(screen.frame))")
            report.detail("Arbeitsbereich (Cocoa): \(SelfTestFormat.rect(screen.visibleFrame))")
            let config = model.screenConfig(for: screen.id)
            report.detail("Layout: \(model.config.displayName(for: config.layout)), Abstand \(SelfTestFormat.number(CGFloat(config.spacing))) pt")
            let zoneFramesCocoa = model.zoneFrames(for: screen)
            if zoneFramesCocoa.isEmpty {
                report.detail("Keine Zonen")
            }
            for (zoneIndex, zoneCocoa) in zoneFramesCocoa.enumerated() {
                report.detail("Zone \(zoneIndex + 1) (Cocoa): \(SelfTestFormat.rect(zoneCocoa))")
            }
        }
        report.info("")
    }
}

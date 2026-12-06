# FancyMacOSZones: Engineering Spec

A macOS menu bar app that replicates Microsoft PowerToys **FancyZones**: zone layouts per screen,
drag a window while holding a modifier key (or toggling with the secondary mouse button), release
over a zone and the window takes the zone's frame.

- App name: `FancyMacOSZones`, bundle id `dev.pierce.FancyMacOSZones`, menu bar only (`LSUIElement`).
- Config file: `~/Library/Application Support/FancyMacOSZones/config.json`.
- The **skeleton Swift files are the source of truth for every cross-module API** (types, signatures).
  This document defines behavior.

---

## 1. Ground rules (everyone)

1. Toolchain: Xcode 27 (Swift 6.4 compiler). The package uses `swift-tools-version: 5.10`, i.e. **Swift 5
   language mode**. Deployment target **macOS 14**. No third-party dependencies.
2. **Keep every declared skeleton signature** (name, parameters, return type, isolation). You may add
   members, private helpers, extensions and new types/files *inside your own module directory*. Never
   delete or rename skeleton files. If a declared signature is truly unworkable, keep it compiling (add
   an overload) and report the problem in your final summary.
3. **Concurrency**: every app-layer type that touches AppKit, AX or app state is `@MainActor` (already
   declared in the skeleton). Callbacks that are `@Sendable`, `@convention(c)` or otherwise nonisolated
   (Timer blocks, NotificationCenter blocks, Carbon handlers) must hop explicitly:
   `MainActor.assumeIsolated { ... }` when the callback is guaranteed to run on the main thread
   (NSEvent monitors, main run loop timers, Carbon application event target), otherwise
   `DispatchQueue.main.async { ... }`. Never block the main thread with sleeps (except in SelfTest helpers
   that are explicitly allowed to).
4. **Language**: UI strings German with real umlauts (ä ö ü ß). Identifiers, code and comments English.
5. **Never use the characters "—" (em dash) or "–" (en dash)** anywhere: UI strings, comments, docs,
   log messages. Use commas, colons or parentheses. Plain hyphen-minus in compound words is fine, "×"
   for dimensions is fine, "…" for ellipsis is fine.
6. Comments: concise. `///` doc comments on non-trivial declarations. No commented-out code, no TODOs left
   behind unless reported.
7. Logging: `Log.<category>` from `System/Log.swift` (os.Logger). No `print` (SelfTest output excepted).
8. **Coordinates** (the number one source of bugs, be explicit in every function):
   - *Cocoa global*: origin bottom-left of the primary screen, y up. Used by `NSScreen.frame`,
     `NSScreen.visibleFrame`, `NSEvent.mouseLocation`, `NSWindow.frame`.
   - *AX / Quartz global*: origin top-left of the primary screen, y down. Used by the Accessibility API,
     `CGWindowListCopyWindowInfo` bounds and `CGEvent.location`.
   - Primary screen = `NSScreen.screens[0]` (never `NSScreen.main`, that is the key-window screen).
   - Convert **only** via `Screens.toAX(_:)` / `Screens.toCocoa(_:)` (backed by `CoordinateConverter.flip`).
   - *Normalized zone*: unit square of a screen's work area (`visibleFrame`), origin top-left, y down.
   - `AppModel.zoneFrames(...)` returns **Cocoa global** rects with spacing applied.
9. **Compile-check your module in isolation** during the parallel phase:
   `$SCRATCH/isolated-build.sh <name> <your files or dirs ...>` (path given in your task prompt). It builds a
   private copy of the package in which every file except yours is the compiling skeleton. Add `--test`
   as the first argument after the name to also run `swift test`. Do **not** run `swift build` in the
   live project directory during the parallel phase (other modules are in flux there).

---

## 2. Package layout and ownership

| Path | Owner |
|---|---|
| `Package.swift` | orchestrator (do not edit) |
| `Sources/ZonesCore/*.swift`, `Tests/ZonesCoreTests/*` | **core** |
| `Sources/FancyMacOSZones/System/Log.swift` | shared, finished |
| `Sources/FancyMacOSZones/System/*` (rest) | **system** |
| `Sources/FancyMacOSZones/Snapping/*` | **snapping** |
| `Sources/FancyMacOSZones/Editor/*` | **editor** |
| `Sources/FancyMacOSZones/App/*`, `Sources/FancyMacOSZones/Settings/*` | **app** |
| `Resources/Info.plist`, `scripts/*`, `Makefile`, `README.md`, `.gitignore` | **build** |

`ZonesCore` is pure Swift + CoreGraphics + Foundation (no AppKit) and fully unit tested.

---

## 3. User experience (behavior contract)

### 3.1 Drag to snap (the core feature)

1. The user drags any standard window of another app (title bar or any drag that moves the window).
2. Zones are **active** when:
   - `activationMode == .holdModifier`: the activation modifier (default ⇧ Shift) is held.
   - `activationMode == .always`: always, unless the activation modifier is held (then suppressed).
   - If `secondaryButtonToggles` is on, **each press of the secondary (right) mouse button during the
     drag flips** the active state (FancyZones "non-primary mouse button toggles zone activation").
     This works in both modes and is reset at the next drag. During a window drag an active event tap
     (`SecondaryClickInterceptor`, enabled only while a drag is moving) swallows these right clicks, so
     the app under the cursor never opens its context menu.
3. While active, a click-through overlay shows all zones of the screen under the cursor (on all screens if
   `showZonesOnAllScreens`), with zone numbers. The zone(s) under the cursor are highlighted using the
   FancyZones hit test (section 5.3), so dropping near a shared border highlights both neighbours.
4. Holding the **span modifier** (default ⌃ Control) while active: the selection becomes the combined
   range (section 5.4) between the zones that were highlighted when the span modifier went down and the
   zones currently under the cursor. Releasing the span modifier returns to normal selection.
5. Releasing the left mouse button while active with at least one highlighted zone: the window gets the
   bounding rect of the highlighted zone frames (spacing applied). Otherwise nothing happens.
6. `Esc` during the drag cancels zone snapping until the next drag.
7. If `restoreSizeOnUnsnap` is on and the user starts dragging a window that is still exactly at a frame
   this app snapped it to, the window immediately gets its pre-snap size back, staying under the cursor.
   "Still at the snapped frame" is judged on the frame before the drag moved the window (window server
   bounds taken at mouse down), not on a frame read while it already follows the cursor.
8. A press whose cursor travels less than 4 pt from the mouse-down point is a click, not a drag: even if
   the window server moved the window by a point or two, nothing is restored, shown or snapped.
9. Ignored: windows of this process, bundle ids in `excludedBundleIDs`, full-screen or minimized windows,
   non-standard windows (subroles other than `AXStandardWindow`, `AXDialog` or missing), when `paused`,
   when the Accessibility permission is missing, screens without zones, and for about 5 s the windows of
   an app that did not answer an Accessibility request within the messaging timeout (it hangs).

### 3.2 Keyboard (global hotkeys)

Active when `hotkeysEnabled` and not `paused` (the editor hotkey works even when paused). Modifiers come
from `hotkeyModifiers` (default ⌃⌥⌘).

- mods+← / mods+→: move the focused window to the previous / next zone (index order, wraps around) on
  the screen that contains the window. If the window is not in a zone: snap to the zone nearest to the
  window center.
- mods+1 … mods+9: snap the focused window to zone N of its screen (beep if that zone does not exist).
- mods+E: open the zone editor on the screen under the mouse cursor.

### 3.3 Menu bar

`NSStatusItem` with SF Symbol `rectangle.split.2x2` (`rectangle.dashed` when paused,
`exclamationmark.triangle` when the Accessibility permission is missing). Menu rebuilt in
`menuNeedsUpdate(_:)`:

1. Disabled header "FancyMacOSZones" and a disabled state line: "Aktiv" / "Pausiert" /
   "Bedienungshilfen-Zugriff fehlt".
2. If not trusted: "Bedienungshilfen-Zugriff erteilen…" (requests permission and shows onboarding).
3. "Zonen bearbeiten…" (⌘E). One screen: opens the editor there. Several: submenu with
   "Bildschirm unter dem Mauszeiger" followed by one item per screen "<name> (<resolution>)".
4. Per screen a submenu "Layout: <screen name>" (just "Layout" with a single screen): "Keine Zonen",
   separator, one submenu per `TemplateKind` listing its counts, separator, custom layouts, separator,
   "Bearbeiten…". The current choice carries a checkmark.
5. "Pausieren" (checkmark when paused).
6. "Einstellungen…" (⌘,).
7. Separator, "Über FancyMacOSZones" (standard about panel), "Beenden" (⌘Q).

### 3.4 Settings window

SwiftUI hosted in an `NSWindow` (title "FancyMacOSZones", about 680×600, resizable, frame autosaved),
`TabView` with four tabs. Changes apply immediately (bindings into `AppModel.config`).

- **Allgemein**
  - Status: Accessibility state with "Zugriff erteilen…" button, "Pausiert" toggle,
    "Beim Anmelden starten" toggle (`LoginItem`, show approval hint or error inline).
  - Conflicts (only if `ConflictDetector.detect()` is not empty, refreshed on appear): each with title,
    detail and "Einstellungen öffnen" when a URL exists.
  - Ziehen: activation mode picker, activation modifier picker, span modifier picker (if the user picks
    the same key as the other one, swap them), toggle "Sekundäre Maustaste (Rechtsklick) schaltet Zonen
    um", toggle "Zonen auf allen Bildschirmen anzeigen", toggle "Ursprüngliche Größe beim Herausziehen
    wiederherstellen", slider "Empfindlichkeitsradius" 0…50 pt with value label, picker
    "Bei überlappenden Zonen".
  - Ausgeschlossene Apps: list (app icon and name resolved via NSWorkspace when possible, else bundle id),
    "+" menu with currently running regular apps, "−" removes the selection.
- **Bildschirme**
  - One card per connected screen: name, resolution, "Hauptbildschirm" badge, `LayoutPreview`, layout
    type picker ("Keine", the five templates, "Benutzerdefiniert"), count stepper for templates (range
    from `TemplateKind.countRange`), custom layout picker when "Benutzerdefiniert", spacing slider
    0…40 pt, button "Bearbeiten…" (opens the editor on that screen).
  - "Gespeicherte Layouts": every custom layout with preview, rename field, zone count, delete button
    (confirmation dialog).
  - Disconnected screens that still have a config: compact list with "Entfernen".
- **Darstellung**: ColorPickers "Zonenfarbe", "Hervorhebung", "Rahmen"; sliders "Deckkraft Zonen",
  "Deckkraft Hervorhebung"; toggle "Zonennummern anzeigen"; live preview (three zones, one highlighted);
  button "Standard wiederherstellen".
- **Tastatur**: toggle "Tastenkürzel aktivieren", modifier preset picker (shows symbols), list of
  shortcuts from `HotKeyManager.shortcutList(modifiers:)`, hint that other tools may use the same keys
  (macOS accepts the same combination from several apps, then all of them react).
- A saved layout's rename field applies the name while typing (non-empty names), so quitting without
  Return keeps it.

### 3.5 Zone editor

Opens on one screen at a time (menu, settings, hotkey). A borderless, key-capable window exactly
covering the screen's `visibleFrame` at `.floating` level with a translucent dark backdrop. A floating
toolbar panel (child window, top center, movable by background) holds the controls.

- Zones are drawn as rounded rects with big centered numbers (index + 1) and their size in points
  ("960 × 1080"). The selection gets an accent border and 8 resize handles.
- Mouse:
  - Drag on empty space, or ⌥+drag anywhere (also over zones, layouts without free space): rubber band
    creates a new zone (discarded if smaller than the minimum size).
  - Click a zone: select it (Shift+click toggles membership in a multi-selection). Drag: move the
    selection.
  - Drag a handle (its drawn knob, also for knobs pulled inside at the work area edge) or an edge band of
    the selected zone: resize.
  - ⌥+click inside a zone: split it vertically at the click x. ⇧⌥+click: split horizontally at the click y.
  - Right click: context menu ("Vertikal teilen", "Horizontal teilen", "Duplizieren", "Neue Zone",
    "Nach vorne", "Nach hinten", "Löschen"; "Zusammenführen" when several are selected; on empty space
    "Neue Zone", "Alle auswählen", "Vorlage", "Alle entfernen", undo, redo).
  - While moving, resizing and creating, edges snap (8 pt) to the work area edges and to the edges of
    other zones; thin guide lines show the active snaps. Holding ⌘ disables snapping.
- Keyboard: ⌫/⌦ delete selection, Esc deselects (or cancels the editor when nothing is selected),
  ↩ saves, ⌘Z / ⇧⌘Z undo / redo, arrows nudge 1 pt (⇧ 10 pt), ⌘A select all, ⌘D duplicate, ⌘W cancels
  like "Abbrechen". ⌘, ⌘H and ⌘M do nothing while the editor is open (they would act behind it).
- Toolbar: name field, "Vorlage" menu (every template and count, replaces all zones, undoable),
  "Neue Zone" (half the work area, centered, cascaded when taken), "Vertikal teilen", "Horizontal
  teilen", "Zusammenführen", "Löschen", "Alle entfernen", undo, redo, help popover listing the gestures,
  "Abbrechen", "Speichern", and "Als neues Layout speichern" when an existing custom layout is being
  edited.
- Duplicating a multi-selection moves all copies by one shared offset (per axis towards the bottom right,
  else the other way), so they keep the arrangement of the originals.
- Unsaved changes are never dropped silently: cancelling, ⌘W, quitting the app and opening the editor on
  another screen ask first ("Speichern", "Weiter bearbeiten", "Nicht speichern").
- Accessibility: the canvas is a layout area with one layout item per zone (number, size, position,
  selection); zone and selection changes are posted to assistive apps.
- Saving: editing an existing custom layout overwrites it (name and zones), unless "Als neues Layout
  speichern". Otherwise a new custom layout is created. Either way the screen is assigned the saved layout.
  Saving with zero zones is allowed (the screen then has no zones).

### 3.6 First launch and permission

- On launch only *check* `AXIsProcessTrusted()` (never prompt automatically).
- If not trusted, show the onboarding window: what the app does, why Accessibility is needed, button
  "Zugriff erteilen…" (prompts and opens System Settings), "Später". The status turns green and the
  window closes itself about 1.5 s after the permission is detected (polled every second).
- Short usage hint in the onboarding: "Fenster ziehen, ⇧ halten, über einer Zone loslassen".

---

## 4. Data model (ZonesCore/Models.swift, Templates.swift)

See the skeleton for exact declarations. Semantics:

- `ZoneLayout.zones`: normalized rects, array order = zone number (index + 1).
- `LayoutRef.template(kind, count)` is generated on the fly by `TemplateKind.zones(count:)`; only custom
  layouts are stored.
- `ScreenConfig` per screen id (stable display UUID string, see `Screens.identifier(for:)`). It remembers
  `lastKnownName` and `lastKnownIsPortrait` (optional, set whenever the screen is seen) for screens that
  are not connected.
- `AppSettings` holds every user preference with the defaults listed in the skeleton.
- **Robust decoding**: `AppSettings`, `ScreenConfig` and `AppConfig` implement `init(from:)` so that every
  key is optional and invalid values fall back to the default:
  `(try? c.decodeIfPresent(T.self, forKey: .k)) ?? default`. Unknown keys are ignored. `ZoneLayout`
  decoding drops zones that are not finite or have non-positive size and clamps the rest with
  `ZoneGeometry.clampNormalized`.
- `AppConfig.encoded()` uses `JSONEncoder` with `[.prettyPrinted, .sortedKeys]`.
- `AppConfig.displayName(for:)`: nil → "Keine Zonen", template → "Spalten (3)" style
  (`"\(kind.displayName) (\(count))"`), custom → its name, unknown custom id → "Unbekanntes Layout".
- `AppConfig.zones(for:)`: nil → [], template → `kind.zones(count:)`, custom → its zones or [].

---

## 5. Core algorithms (ZonesCore)

### 5.1 Templates (`TemplateKind.zones(count:)`)

`count` is clamped into `countRange`. Output is normalized, in zone-number order. Use exact fractions
(`x_i = Double(i) / Double(n)`), so the last edge is exactly 1.

- `columns(n)`: n equal vertical strips, left to right.
- `rows(n)`: n equal horizontal strips, top to bottom.
- `grid(n)` (FancyZones algorithm): `rows = 1; while n / rows >= rows { rows += 1 }; rows -= 1`
  (integer division), `cols = ceil(n / rows)`. The cell grid is `rows × cols`; `extra = rows*cols - n`
  (always `< rows`). The first `extra + 1` cells of column 0 (rows `0...extra`) merge into one tall zone;
  every other cell is its own zone. Order: reading order (sort by minY, then minX).
  Examples: 4 → 2×2, 5 → tall left zone + 2×2, 6 → 2×3, 9 → 3×3, 10 → 3 rows × 4 cols with column 0
  fully merged.
- `priorityGrid(n)`: for n in 1...11 use the FancyZones table below (row and column sizes in 1/10000,
  cell map gives the zone index of each cell; each zone is the bounding box of its cells; zone order is
  the index order). For n > 11 fall back to `grid(n)`.

  | n | rows | cols | cells (row by row) |
  |---|---|---|---|
  | 1 | 10000 | 10000 | `[0]` |
  | 2 | 10000 | 6667, 3333 | `[0,1]` |
  | 3 | 10000 | 2500, 5000, 2500 | `[0,1,2]` |
  | 4 | 5000, 5000 | 2500, 5000, 2500 | `[0,1,2] [0,1,3]` |
  | 5 | 5000, 5000 | 2500, 5000, 2500 | `[0,1,2] [3,1,4]` |
  | 6 | 3333, 3334, 3333 | 2500, 5000, 2500 | `[0,1,2] [0,1,3] [4,1,5]` |
  | 7 | 3333, 3334, 3333 | 2500, 5000, 2500 | `[0,1,2] [3,1,4] [5,1,6]` |
  | 8 | 3333, 3334, 3333 | 2500 ×4 | `[0,1,2,3] [4,1,2,5] [6,1,2,7]` |
  | 9 | 3333, 3334, 3333 | 2500 ×4 | `[0,1,2,3] [4,1,2,5] [6,1,7,8]` |
  | 10 | 3333, 3334, 3333 | 2500 ×4 | `[0,1,2,3] [4,1,5,6] [7,1,8,9]` |
  | 11 | 3333, 3334, 3333 | 2500 ×4 | `[0,1,2,3] [4,1,5,6] [7,8,9,10]` |

- `focus(n)`: n overlapping cascaded zones, each 0.6 × 0.6; zone k has origin `(k*s, k*s)` with
  `s = 0.4 / (n - 1)` (n ≥ 2), so the last zone touches the bottom-right corner.

### 5.2 Geometry (`CoordinateConverter`, `ZoneGeometry`)

- `CoordinateConverter.flip(rect, primaryScreenHeight: h)`: `y' = h - rect.maxY` (x, size unchanged).
  `flip(point, h)`: `y' = h - y`. Both are their own inverse.
- `ZoneGeometry.frame(forNormalized:in:spacing:)` (Cocoa output, `visibleFrame` in Cocoa coords):
  `s = max(0, spacing)`, `area = visibleFrame.insetBy(dx: s/2, dy: s/2)`;
  `x0 = area.minX + z.minX*area.width`, `x1 = area.minX + z.maxX*area.width`,
  `yTop = area.maxY - z.minY*area.height`, `yBottom = area.maxY - z.maxY*area.height`;
  rect from those, then `insetBy(dx: s/2, dy: s/2)`; finally round each edge (minX, minY, maxX, maxY)
  to whole points. Neighbours end up exactly `s` apart and outer edges `s` from the work area edge. If the
  inset would make width or height < 1, return a 1 × 1 rect at the raw rect's center (never negative).
- `denormalize(_:in:)` / `normalize(_:in:)`: plain scale between unit square and a flipped (top-left)
  view of `size` (guard zero sizes, return .zero).
- `union(_:)`: bounding box, `.null` for empty input.
- `clampNormalized(_:minSize:)`: standardize, keep inside the unit square, width and height at least
  `minSize` (default 0.01), never NaN.

### 5.3 Hit test (`ZoneHitTester.zones(at:in:sensitivityRadius:algorithm:)`, port of FancyZones `ZonesFromPoint`)

Inputs in one consistent coordinate space (the app passes Cocoa global frames and the cursor).

```
captured = [], strict = []
for (i, f) in frames where f.width > 0 && f.height > 0:
    if f.minX - r <= p.x <= f.maxX + r && f.minY - r <= p.y <= f.maxY + r: captured += i
        if f.minX <= p.x <= f.maxX && f.minY <= p.y <= f.maxY: strict += i
if captured.count == 1 && strict.isEmpty: return []
overlap = any pair (a, b) of captured with
          max(a.minY, b.minY) + r < min(a.maxY, b.maxY) && max(a.minX, b.minX) + r < min(a.maxX, b.maxX)
if !overlap: return captured (ascending)
pool = strict.isEmpty ? captured : strict
smallest: min area, largest: max area, closestCenter: min distance from p to center;
ties go to the higher index (drawn on top). return [winner]
```

### 5.4 Combined range (`ZoneHitTester.combinedRange(initial:current:in:)`, port of `GetCombinedZoneRange`)

Union of both index sets, bounding box of their frames, return every zone whose frame lies fully inside
that box (0.5 pt tolerance), ascending. Empty input → [].

### 5.5 Navigation (`ZoneNavigator`)

- `matchingZoneIndex(windowFrame:zoneFrames:tolerance:)`: per zone the max absolute deviation of the four
  edges; return the zone with the smallest deviation if it is ≤ tolerance, else nil.
- `nearestZoneIndex(to:zoneFrames:)`: smallest distance from point to zone center; nil if empty.
- `adjacentIndex(from:count:forward:)`: nil if count == 0; nil current → forward ? 0 : count - 1;
  else `(current ± 1 + count) % count`.

### 5.6 Editor math (`EditorMath`, flipped view coordinates, origin top-left)

- `handleRects(for:handleSize:)`: 8 squares of `handleSize` centered on corners and edge midpoints.
- `handle(at:for:handleSize:)`: corners first (point within `handleSize` of the corner, Chebyshev
  distance), then edges (within `handleSize / 2` of an edge line and between the corners), else nil.
- `resize(_:handle:to:bounds:minSize:)`: move only the edges owned by the handle to the point, never closer
  than `minSize` to the opposite edge, clamp to `bounds`.
- `move(_:by:within:)`: translate, keep the size, clamp fully inside `bounds`.
- `rect(from:to:within:)`: rect spanned by two points, intersected with bounds (standardized).
- `split(_:vertically:at:minSize:)`: vertical split cuts at x (left, right), horizontal at y (top, bottom).
  nil if a piece would be smaller than `minSize` along the cut axis.
- `snapCandidates(bounds:others:)`: x: bounds.minX, bounds.maxX and minX/maxX of others; y analog;
  deduplicated, sorted.
- `snapMoved(_:candidatesX:candidatesY:threshold:)`: for x, try aligning minX or maxX to every candidate,
  take the smallest |delta| ≤ threshold, apply it; same for y. `guidesX` / `guidesY` contain the used
  candidate lines.
- `snapResized(_:handle:candidatesX:candidatesY:threshold:minSize:)`: snap only the edges the handle moves;
  skip a snap that would violate `minSize`.
- `snapPoint(_:candidatesX:candidatesY:threshold:)`: snap a free point (rubber band corner).

---

## 6. App modules

### 6.1 System (owner: system)

**Screens / ScreenInfo** (`ScreenInfo.swift`)
- `identifier(for:)`: display id from `deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]`,
  then `CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue()` and `CFUUIDCreateString`. Fallback
  `"\(name)-\(w)x\(h)-\(displayID)"`.
- `all()`: `NSScreen.screens` in order, `isPrimary` for index 0. `name` = `localizedName`.
- `primaryHeight`: `NSScreen.screens.first?.frame.height ?? 0`.
- `screen(containingCocoaPoint:)`: inclusive containment in `frame`; otherwise the nearest screen.
- `screen(containingCocoaRect:)`: largest intersection area; otherwise nearest to the rect center.
- `toAX` / `toCocoa`: `CoordinateConverter.flip` with `primaryHeight`.

**AXWindow** (`AXWindow.swift`). All frames in AX coordinates. Never crash on AX errors; check
`CFGetTypeID(value) == AXValueGetTypeID()` / `AXUIElementGetTypeID()` before casting CF values.
- `configureMessagingTimeout`: `AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), s)`.
- `window(atAXPoint:)`: `AXUIElementCopyElementAtPosition(systemWide, x, y)`; pid via
  `AXUIElementGetPid`; reject own pid. Resolve the window: element itself if role `AXWindow`, else its
  `kAXWindowAttribute`, else walk `kAXParentAttribute` (max 25 levels). Fallback when that fails:
  `CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)` front to
  back, first entry with layer 0, alpha > 0, owner pid not ours and bounds containing the point; then
  `windows(ofPID:)` matched by window id, else by frame (±2 pt). A hit test that times out
  (`cannotComplete`) ends the lookup without the fallback (it would message the same app again);
  `lookUpWindow(atAXPoint:)` and `lookUpWindows(ofPID:)` report such timeouts to the caller.
- `focusedWindow()`: system-wide `kAXFocusedApplicationAttribute` → `kAXFocusedWindowAttribute`;
  fallback frontmost app pid via NSWorkspace → `kAXFocusedWindowAttribute`, then `kAXMainWindowAttribute`.
  Reject own pid.
- `windowID`: private `_AXUIElementGetWindow` declared with `@_silgen_name("_AXUIElementGetWindow")`.
- `frame`: `kAXPositionAttribute` + `kAXSizeAttribute`.
- `setFrame`: read the app element's `"AXEnhancedUserInterface"`; if true set it false for the duration
  (Chrome, Electron and VoiceOver-enhanced apps otherwise animate and ignore frames); then size, position,
  size again (size is re-applied because constraints change when a window crosses screens); restore the
  flag. Returns true if the position and size calls succeeded.
- `isResizable`: `AXUIElementIsAttributeSettable(kAXSizeAttribute)`. `isResizableIfKnown` is nil when the
  query timed out (busy app), so callers can tell "fixed size" from "unknown".
- `isSnappable`: role `AXWindow`, subrole `AXStandardWindow` / `AXDialog` / missing, `"AXFullScreen"`
  not true, `kAXMinimizedAttribute` not true, position settable.
- `isSameWindow`: `CFEqual`.

**AccessibilityPermission**: `isTrusted` from `AXIsProcessTrusted()`, refreshed by a main run loop timer
(publish only on change): every 1 s while untrusted, every 5 s while trusted (only a revocation has to be
noticed, the CPU may sleep), plus at once on `NSApplication.didBecomeActiveNotification`. `request()`:
`AXIsProcessTrustedWithOptions` with prompt, and if still untrusted after 0.5 s open System Settings at
`x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`.

**HotKeyManager**: Carbon `RegisterEventHotKey` with signature `'FMZn'`. One `InstallEventHandler` on
`GetApplicationEventTarget()` for `kEventHotKeyPressed`, `userData` = unretained self; the C callback reads
the `EventHotKeyID` with `GetEventParameter` and calls `handler` on the main actor. Keys: ←
(`kVK_LeftArrow`) previousZone, → nextZone, `kVK_ANSI_1` … `kVK_ANSI_9` zone(0…8), `kVK_ANSI_E`
openEditor. `register(modifiers:)` unregisters everything first; log (do not fail on) registration
errors. `shortcutList` returns display rows, e.g. ("⌃⌥⌘←", "Fenster in vorherige Zone"),
("⌃⌥⌘→", "Fenster in nächste Zone"), ("⌃⌥⌘1 … 9", "Fenster in Zone 1 bis 9"),
("⌃⌥⌘E", "Zonen-Editor öffnen"). Modifier symbols in canonical order ⌃⌥⇧⌘.

**LoginItem**: `SMAppService.mainApp` (`status == .enabled`, `.requiresApproval`, register / unregister).

**ConflictDetector**: returns `SystemConflict`s for
- macOS window tiling (`CFPreferencesCopyAppValue` in `com.apple.WindowManager`: `EnableTilingByEdgeDrag`,
  `EnableTopTilingByEdgeDrag`, `EnableTilingOptionAccelerator`; absent means enabled): title
  "macOS-Fensteranordnung ist aktiv", detail explaining that edge dragging or ⌥ while dragging can
  interfere (mention ⌥ explicitly if the user chose Option as activation or span modifier), URL
  `x-apple.systempreferences:com.apple.Desktop-Settings.extension`.
- Rectangle running (`com.knollsoft.Rectangle`) with `dragToSnap` not false: "Rectangle rastet Fenster
  beim Ziehen ebenfalls ein" with the hint to disable "Snap windows by dragging" in Rectangle or quit it.
- Rectangle running, hotkeys enabled, and its `previousDisplay` / `nextDisplay` shortcuts on the same keys
  and modifiers as ours (absent key = default ⌃⌥⌘← / ⌃⌥⌘→, empty dictionary = removed, else MASShortcut
  `keyCode` and `modifierFlags`): "Rectangle nutzt dieselben Tastenkürzel". Carbon accepts duplicate
  hotkeys from several apps without an error and delivers them to all, so this cannot be detected at
  registration.
- Other running snappers (Magnet `com.crowdcafe.windowmagnet`, BetterSnapTool `com.hegenberg.BetterSnapTool`,
  Loop `com.MrKai77.Loop`): informational. Magnet with hotkeys on ⌃⌥⌘: the detail also mentions its default
  display shortcuts ⌃⌥⌘← / ⌃⌥⌘→.

**ColorConversions**: `RGBAColor` ↔ `NSColor` (sRGB) ↔ SwiftUI `Color`.

### 6.2 Snapping (owner: snapping)

**WindowSnapper**
- `snap(_:toCocoaRect:originalFrame:screenID:zoneIndices:)`: convert to AX, `setFrame`, read back the
  actual frame and remember a record per window key (window id, else pid + `CFHash`):
  `originalSize` (keep the first original size while the window stays snapped: existing record's
  `originalSize` wins, else `originalFrame?.size`), `snappedFrame` (actual AX frame), `screenID`,
  `zoneIndices`. 150 ms later re-read the frame once: if the origin drifted more than 2 pt from the
  snapped origin (an app finishing its own drag), re-apply the frame once. Non-resizable windows: only
  move them so they are centered in the target rect. A resizability query that times out
  (`isResizableIfKnown == nil`) counts as the record's last value, else as resizable: the queued writes
  apply when the app catches up, and a fixed-size window only takes the position.
- `restoreSizeIfSnapped(_:currentFrame:cursorAX:)`: if a record exists and `currentFrame` differs from
  `snappedFrame` by more than 4 pt, the window was changed manually: drop the record, return false. If it
  matches and `restoreSizeOnUnsnap` is on: set size to `originalSize`, set x so the cursor keeps its
  relative horizontal position inside the window (`newX = cursor.x - (cursor.x - cur.minX) * newW / curW`),
  keep y, drop the record, return true. If it matches and the option is off: keep the record, return false.
  The drag controller uses `restoreFrameIfSnapped(_:dragStartFrames:currentFrame:cursorAX:)`: the record
  matches when one of several estimates of the pre-drag frame does (window server bounds at mouse down
  with the AX size, the AX frame moved back by the cursor travel, the AX frame as read). It returns the
  restored frame and, whenever a valid record was used up (also without a restore), its `originalSize`,
  which the drag keeps as its original size so the next snap does not remember the zone size.
- `moveFocusedWindow(forward:)`: focused window, its screen (`Screens.screen(containingCocoaRect:)`), zone
  frames; current index = record's last zone index if the record still matches, else
  `ZoneNavigator.matchingZoneIndex`; next via `adjacentIndex`; not in a zone → nearest to the window
  center. Beep (`NSSound.beep()`) when there is no window or no zones.
- `snapFocusedWindow(toZone:)`: 0-based index on the window's screen, beep if out of range.
- Respect `excludedBundleIDs` and `isSnappable` for keyboard actions too.

**ZoneOverlayController**
- One borderless `NSPanel` per screen (`.nonactivatingPanel`), frame = `visibleFrame`, level
  `.floating`, `ignoresMouseEvents = true`, clear background, no shadow,
  `collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]`,
  `hidesOnDeactivate = false`. Show with `orderFrontRegardless()`; never make it key.
- Custom view shows the screen's zone frames (from `AppModel.zoneFrames(for:)`, converted to view
  coordinates by subtracting the window origin): rounded rects (radius 10), fill `zoneColor` at
  `zoneOpacity`, 1.5 pt border `borderColor` at 60 %; highlighted zones fill `highlightColor` at
  `highlightOpacity`, 3 pt border in `highlightColor`, on top of overlapping zones; zone numbers (if
  `showZoneNumbers`) bold, white with shadow, size `clamp(min(w, h) * 0.28, 18, 96)`. Every zone is a
  `CALayer` (background, border, corner radius) with a `CATextLayer` for its number, composited on the
  GPU: no screen-sized CPU bitmap, and a highlight change only sets colors, border widths and `zPosition`
  (inside a `CATransaction` without actions).
- `show(activeScreenID:highlighted:)` shows the active screen (plus all others without highlight if
  `showZonesOnAllScreens`), skips screens without zones, redraws only on change, fades in 0.08 s.
  `hide()` fades out. `rebuild()` recreates panels for the current screens (screen changes).

**DragSnapController** (state machine, all on main)
- `start()` installs `NSEvent.addGlobalMonitorForEvents` for
  `[.leftMouseDown, .leftMouseDragged, .leftMouseUp, .rightMouseDown, .otherMouseDown, .flagsChanged, .keyDown]`.
  `stop()` removes monitors, hides the overlay, resets state. AppDelegate restarts it when the
  permission becomes trusted (key monitors only work once trusted).
- States: `idle`, `pressed(downPoint, windowIDHint, boundsAtPress)`, `tracking(window, attempts)`,
  `moving(context)`, `ignored`.
- `leftMouseDown`: reset; if paused or untrusted → `ignored`; else `pressed` with the event location, the
  window id the window server reports for the click and that window's window server bounds (no AX call,
  taken before any drag event can move the window).
- First `leftMouseDragged` in `pressed`: windows of this process → `ignored`; an app that recently timed
  out → `ignored`. A layer-0 window of another app named by the hint is tracked through the window server
  only (excluded bundle id via `NSRunningApplication` → `ignored`): no Accessibility call until it really
  moves, so text selection, drawing or file drags never wait for the app. Otherwise (no hint, other
  layers) `AXWindow.lookUpWindow(atAXPoint: downPoint)` as before; nil, not snappable or excluded bundle
  id → `ignored`; else `tracking`.
- `leftMouseDragged` in `tracking`: measure the frame (window server, else AX). Size changed →
  `ignored` (resize). Origin moved by ≥ 1 pt with the same size and the cursor at least 4 pt (either axis)
  from the mouse-down point → `moving`; a moved window with less cursor travel keeps waiting without
  counting an attempt. On the window server path the AX window is resolved now (by window id among the
  app's windows, else the app's window under the cursor), then `isSnappable` and its frame. Then
  `snapper.restoreFrameIfSnapped(...)` with the pre-drag frame estimates, remember the drag's original
  frame (after a restore the restored frame, else the current origin with the used-up record's original
  size) and start a 30 Hz main run loop timer. Otherwise `attempts += 1`; after 40 attempts → `ignored`
  (text selection and similar drags).
- An Accessibility request that times out (`cannotComplete`) ends the lookup at once: the drag is ignored
  ("app not responding") and the app's windows are skipped for 5 s, so a hanging app costs one messaging
  timeout instead of one per call and per attempt.
- From `moving` until the drag ends (and the deferred snap ran) a `ProcessInfo` activity
  (`[.userInitiated, .latencyCritical]`) keeps App Nap from throttling the timer and the snap.
- In `moving`, on every drag event, flags change, right/other mouse down and timer tick: `evaluate()`:
  - Secondary toggle: rising edge of `NSEvent.pressedMouseButtons & 0b10` flips `secondaryToggled` (edge
    detection via polling only, so the event and the timer cannot double toggle).
  - `active` per section 3.1 using `NSEvent.modifierFlags` (`.deviceIndependentFlagsMask`).
  - Cursor screen `Screens.screen(containingCocoaPoint: NSEvent.mouseLocation)`, its zone frames,
    `ZoneHitTester.zones(...)`; span modifier handling with an anchor set (reset when the screen changes
    or the span modifier is released); update the overlay only when screen, highlight or `active` changed.
  - Missed mouse up: if `NSEvent.pressedMouseButtons & 1 == 0` treat it as mouse up.
- `leftMouseUp` in `moving`: stop the timer; if active and the highlight is not empty: target =
  `ZoneGeometry.union(frames[highlight])`; `DispatchQueue.main.async { snapper.snap(...) }`. Hide the
  overlay, state `idle`.
- `keyDown` with Escape (keyCode 53) in `moving`: hide overlay, state `ignored` until next mouse down.
- Cheap work only per event: no AX calls in `moving`.

**SelfTest** (see section 7).

### 6.3 Editor (owner: editor)

- `ZoneEditorController.open(screenID:startingFrom:)`: closes a running session on another screen, asking
  first when it has unsaved changes ("Weiter bearbeiten" keeps it and opens nothing), resolves
  the screen (beep if gone), takes zones from `startingFrom ?? screenConfig.layout`, name = the custom
  layout's name or `model.nextCustomLayoutName()`, `editingCustomID` when a custom layout is edited.
  Creates the key-capable borderless window (subclass overriding `canBecomeKey` / `canBecomeMain`) and the
  toolbar panel, activates the app (`NSApp.activate()`), makes the editor view first responder.
  `screensDidChange()` follows a changed visibleFrame of the editor's screen (window, canvas, toolbar and
  `EditorSession.screenSize` re-laid out, the normalized zones stay valid, a running gesture is
  cancelled); only when the screen disappeared it closes the editor, asking "Speichern" / "Nicht
  speichern" first when there are unsaved changes. `confirmCloseForTermination()` asks before the app
  quits (`applicationShouldTerminate`). Alerts never run their modal loop inside a main queue block
  (deferred actions use `RunLoop.main.perform(inModes: [.common])`), so main queue blocks and main actor
  tasks (a pending snap, saving, screen updates) keep running while an alert is up.
- `EditorSession` (`ObservableObject`, `@MainActor`): `@Published zones` (normalized), `selection`
  (`Set<Int>`), `name`; `screenID`, `screenSize`, `editingCustomID`; undo / redo stacks of zone snapshots
  (cap 100) with `checkpoint()` before every mutation (one checkpoint per drag gesture, not per event);
  operations: applyTemplate, addZone, addNewZone, updateZone, deleteSelected, deleteAll, duplicateSelected
  (offset 2 %, one shared offset for the selection via `EditorMath.groupOffset`, clamped), split (selected
  in half, or at a position), mergeSelected (bounding box, keeps the lowest index), bringToFront,
  sendToBack, selectAll; `save(asNew:)` writes through `AppModel` (`saveCustomLayout`, then assigns
  `.custom(id)` to the screen).
- `ZoneEditorView` (flipped `NSView`): drawing, hit testing (topmost = highest index first), interactions,
  cursors (`NSCursor.resizeLeftRight`, `.resizeUpDown`, `.crosshair` on empty space, `.openHand` /
  `.closedHand` for moving; on macOS 15+ use `NSCursor.frameResize(position:directions:)` for corners via
  `#available`), key handling, context menu, snapping guides, bottom hint line with the main gestures.
  Minimum zone size 40 pt. All geometry through `EditorMath` and `ZoneGeometry.normalize/denormalize`.
- `EditorToolbarView` (SwiftUI) bound to the session, hosted in a borderless `NSPanel` subclass that can
  become key (so the name field can get focus), content wrapped in an `NSVisualEffectView` (HUD material,
  rounded corners), `isMovableByWindowBackground = true`, added as child window of the editor window
  (ordered above), level one above the editor window.

### 6.4 App shell and settings (owner: app)

**AppModel**
- `init(storageURL:)`: load JSON (`AppConfig.decode`). Missing file → defaults. Undecodable file → move it
  aside as `config.broken-<unix time>.json` and start with defaults. Then `refreshScreens()`. Observe
  `NSApplication.didChangeScreenParametersNotification` (coalesce with `DispatchQueue.main.async`) and
  call `refreshScreens()`. `init(storageURL:persistenceEnabled:)` decides persistence before loading:
  `AppModel.shared` disables it in every self-test mode, and then a broken file is left untouched (only
  reported through `configLoadProblem`, which the self test reports as FAIL).
- `refreshScreens()`: `Screens.all()`; every screen without a config gets
  `ScreenConfig.defaultConfig(isPortrait:name:)`; update `lastKnownName` and `lastKnownIsPortrait`;
  publish `screens` only if changed.
- `config` changes schedule a debounced save (0.3 s, atomic write, create the directory).
  `saveNow()` flushes (called on terminate).
- `zoneFrames(for:)` = `ZoneGeometry.frames(forNormalized: zones, in: screen.visibleFrame, spacing:)`.
- `saveCustomLayout(id:name:zones:)`: update existing (if id found) or append new; returns the id.
  `deleteCustomLayout`: screens referencing it fall back to their default config layout (disconnected
  screens by `lastKnownIsPortrait`).
  `nextCustomLayoutName()`: "Benutzerdefiniert N" with the smallest unused N ≥ 1.

**AppDelegate**: creates everything in `applicationDidFinishLaunching` (unless `SelfTest.mode` says
`.testWindow`): `AXWindow.configureMessagingTimeout()`, overlay, snapper, drag controller, editor,
settings, status menu, onboarding, hotkeys. Combine wiring:
- `permission.$isTrusted` (removeDuplicates): when true, restart the drag controller, close onboarding.
- settings relevant for hotkeys (`hotkeysEnabled`, `hotkeyModifiers`) → re-register (or unregister).
- `model.$screens` (dropFirst) → `overlay.rebuild()`, `editor.screensDidChange()`.
- Hotkey actions → snapper / `openEditor(screenID: nil)`; window actions ignored while paused.
- `applicationShouldTerminate` → `.terminateCancel` when the open editor has unsaved changes and the user
  keeps editing (`editor.confirmCloseForTermination()`), else `.terminateNow`.
- `applicationWillTerminate` → `model.saveNow()`. `applicationShouldHandleReopen` → open settings.
- Not trusted at launch → onboarding. Self-test modes → `SelfTest.run(mode, app: self)` after setup.
- `openEditor(screenID:)`: nil → screen under the mouse cursor.

**StatusMenuController**, **OnboardingWindowController**, **SettingsWindowController** and the settings
views: section 3. `LayoutPreview(zones:aspectRatio:highlighted:)` draws normalized zones into an aspect
correct rounded rect with numbers; reuse it in the editor-free places (settings cards, saved layouts,
appearance preview).

---

## 7. Self-test (owner: snapping)

Command line flags (parsed by `SelfTest.mode(from:)`):
- `--test-window`: helper mode. Shows one ordinary titled, resizable window "FancyMacOSZones Testfenster"
  (520 × 360, centered on the primary screen), `.regular` activation policy, no other app machinery,
  terminates itself after 60 s.
- `--self-test [--output <path>]`: report to stdout and to the file (default
  `~/Library/Logs/FancyMacOSZones/selftest.txt`), then `exit(0)` on success or `exit(1)`:
  screens, ids, zone frames per screen, permission state (an unreadable `config.json` is a FAIL and stays
  untouched); if trusted: launch the helper
  (`Process` with `Bundle.main.executablePath` and `--test-window`), wait up to 5 s for its AX window,
  snap it with `WindowSnapper` into each of the first three zones of its screen, read back, compare
  (±2 pt, or within the zone for windows with a minimum size), terminate the helper, print PASS / FAIL
  per step.
- `--self-test-drag [--output <path>]`: like above but drives the real drag path: requires trust, starts
  the normal drag controller, launches the helper, then posts synthetic events with
  `CGEvent(... ).post(tap: .cghidEventTap)`: Shift key down (`kVK_Shift`, flags `.maskShift`), mouse down
  on the helper's title bar, ~20 drag steps (flags `.maskShift`) towards the center of zone 1, mouse up,
  Shift up; waits 0.5 s, checks the helper frame equals zone 1, restores the cursor position, reports.
  Must abort with a clear message if another instance of the app is running.
- Drag test extras: after the snap it drags the window out again without the modifier and checks
  restore-on-unsnap (full size; a window that only fits when moved up ends inside the work area).
  `--target <bundle id>` uses the first standard window of a running app instead of the helper (frame put
  back afterwards), `--start-size <w>x<h>` resizes the window first, `--zone <n>` targets zone n.
- `--snapshot-ui [--output <path>]`: renders every settings tab, the onboarding and the editor (window and
  toolbar) of this process to PNG files next to the report and writes the status menu structure into it.
- Launch hint for tests (TCC attributes permissions to the responsible process, so launch through
  LaunchServices): `open -n -W FancyMacOSZones.app --args --self-test --output /path/report.txt`.

---

## 8. Build and packaging (owner: build)

- `Resources/Info.plist`: `CFBundleExecutable` FancyMacOSZones, `CFBundleIdentifier`
  dev.pierce.FancyMacOSZones, `CFBundleName` / `CFBundleDisplayName` FancyMacOSZones, `CFBundlePackageType`
  APPL, versions 1.0.0 / 1, `LSMinimumSystemVersion` 14.0, `LSUIElement` true, `NSHighResolutionCapable`
  true, `CFBundleIconFile` AppIcon, `NSPrincipalClass` NSApplication, `NSHumanReadableCopyright`.
- `scripts/make-icon.swift <out.icns>`: draws the icon with AppKit (rounded square, dark blue gradient,
  three translucent zones, one highlighted), writes an `.iconset` with all sizes (16…1024, @1x/@2x), runs
  `iconutil`.
- `scripts/build-app.sh [--debug] [--install] [--no-sign]`: `swift build -c release` (or debug) with
  `--build-system native` while SwiftPM lists it (the default swiftbuild system records the deployment
  target as the linked SDK, `LC_BUILD_VERSION sdk 14.0`, and macOS then applies macOS 14 compatibility
  behavior and appearance), falling back to the default build system when the native build fails; the bin
  path comes from `--show-bin-path` with the same flags. It requires the macOS 15 SDK or newer, prints the
  binary's linked SDK (otool) and warns loudly when it is older than `xcrun --show-sdk-version`. Then
  assemble `build/FancyMacOSZones.app` (binary, Info.plist, icon regenerated only if missing or the script
  is newer), sign with `$SIGN_IDENTITY` or the first "Apple Development" identity from
  `security find-identity -v -p codesigning` (stable signature, so the Accessibility permission survives
  rebuilds), fallback ad-hoc `-` with a warning that the permission must be re-granted after every build.
  `codesign --force --sign ... --identifier dev.pierce.FancyMacOSZones build/FancyMacOSZones.app`, then
  `codesign --verify --strict`. `--install`: quit a running instance (`osascript -e 'quit app id ...'`),
  copy with `ditto` to `/Applications` (fallback `~/Applications`), print the path.
- `Makefile`: `build`, `test`, `app`, `run` (app + `open`), `install`, `selftest`, `clean`.
- `README.md` in German: features, requirements, build and install, permission setup, usage, settings,
  keyboard shortcuts, conflicts (macOS tiling, Rectangle), troubleshooting
  (`tccutil reset Accessibility dev.pierce.FancyMacOSZones`), architecture overview.
- `.gitignore`: `.build/`, `build/`, `.swiftpm/`, `*.xcodeproj`, `DerivedData/`, `.DS_Store`.

---

## 9. Verification

- `swift build` and `swift test` clean (no errors; warnings minimized).
- `scripts/build-app.sh` produces a signed bundle; `open -n -W build/FancyMacOSZones.app --args --self-test
  --output <file>` exits 0 and writes a sensible report even without permission.

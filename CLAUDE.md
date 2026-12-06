# FancyMacOSZones: Hinweise für Claude

Bauen und installieren: `make install` (beendet laufende Instanz, installiert nach /Applications, startet neu).
Repo: `Pierce-Chang/FancyMacOSZones` (privat, GitHub), Branch `main`. Ordner seit 2026-12-06
`~/DEV/Dev-Projects/MacOSApps/FancyMacOSZones` (vorher `~/DEV/Dev-Projects/FancyMacOSZones`).
Spezifikation: `docs/SPEC.md`. Logs: `log show --info --last 10m --predicate 'subsystem == "dev.pierce.FancyMacOSZones"'`.

## Merkposten

- 2026-12-06: Bei "Displays have separate Spaces" (macOS-Standard) hat jeder Monitor eine Menüleiste; das Dock
  bleibt beim Wechsel des Hauptmonitors auf seinem alten Monitor. `DisplaySwitcher.moveDockToMainDisplay()`
  startet das Dock nach einem Profilwechsel neu, wenn es nicht auf dem Hauptmonitor sitzt (launchd startet es
  sofort neu, dann auf dem Hauptmonitor). Picker heißt deshalb "Menüleiste und Dock auf".
- 2026-12-06: `knownDisplays` in `~/Library/Application Support/FancyMacOSZones/config.json` sammelt Altlasten:
  Schlüssel mit `#<displayID>` (doppelter EDID-Schlüssel, z. B. BenQ RD320U mit Seriennummer 0) und
  `1970170734-1986622068-0` ("unkn"/"virt", virtueller Monitor ohne Namen). `refresh()` entfernt nie etwas.

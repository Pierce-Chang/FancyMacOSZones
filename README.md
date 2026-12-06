# FancyMacOSZones

FancyMacOSZones bringt Microsoft PowerToys FancyZones auf den Mac. Die App lebt in der Menüleiste.
Du legst für jeden Bildschirm Zonen fest. Ziehst du ein Fenster und hältst dabei ⇧, erscheinen die Zonen.
Lässt du die Maustaste über einer Zone los, übernimmt das Fenster Position und Größe der Zone.

## Funktionen

- Zonen-Layouts pro Bildschirm, auch mit mehreren Monitoren.
- Fünf Vorlagen mit wählbarer Zonenanzahl: Spalten, Zeilen, Raster, Prioritätsraster und Fokus.
- Eigene Layouts im grafischen Zonen-Editor.
- Einrasten per Ziehen: ⇧ halten und über einer Zone loslassen.
- Rechtsklick während des Ziehens schaltet die Zonen ein oder aus.
- Mehrere Zonen auf einmal: ⌃ halten oder nahe der Grenze zweier Zonen loslassen.
- Beim Herausziehen bekommt das Fenster seine vorherige Größe zurück.
- Globale Tastenkürzel: Fenster in die vorherige, nächste oder eine bestimmte Zone schieben.
- Abstand zwischen den Zonen pro Bildschirm, eigene Farben und Deckkraft.
- Monitor-Profile: externe Monitore per Menü oder ⌃⌥1 bis 9 softwareseitig verbinden und trennen, inklusive
  Hauptmonitor (ersetzt BetterDisplay-Skripte).
- Ausgeschlossene Apps, Pause-Schalter, Start beim Anmelden.
- Kein Dock-Symbol, nur ein Symbol in der Menüleiste.

## Voraussetzungen

- macOS 14 (Sonoma) oder neuer zum Ausführen.
- Zum Bauen: Xcode 16 oder neuer bzw. die passenden Command Line Tools (`xcode-select --install`), also
  das macOS-15-SDK oder neuer und Swift 6 (das Paket nutzt den Swift-5-Sprachmodus). Xcode 16 läuft ab
  macOS 14.5. `make app` prüft das SDK und bricht mit einer klaren Meldung ab, wenn es zu alt ist.
- Empfohlen: ein Zertifikat „Apple Development“ im Schlüsselbund. Das gibt es kostenlos mit einer
  Apple-ID (Xcode › Settings › Accounts). Mit ihm bleibt die Signatur über Builds hinweg gleich.
  Dann bleibt auch die Freigabe für die Bedienungshilfen erhalten.

## Bauen, starten, installieren

```sh
make app       # baut und signiert build/FancyMacOSZones.app
make run       # baut, beendet eine laufende Instanz und startet die App
make install   # baut und kopiert die App nach /Applications (ohne Schreibrecht: ~/Applications)
```

`make` ohne Ziel entspricht `make app`. Weitere Ziele:

```sh
make build     # swift build (Debug)
make test      # swift test
make selftest  # baut die App und führt den Selbsttest aus
make clean     # löscht .build und build
make help      # zeigt alle Ziele
```

Optionen:

- `make app APP_FLAGS=--debug` baut eine Debug-Version.
- `make app APP_FLAGS=--no-sign` überspringt das Signieren.
- `SIGN_IDENTITY=<SHA-1 oder Name> make app` wählt die Signatur-Identität. Ohne Angabe nimmt das
  Skript die erste „Apple Development“-Identität aus `security find-identity -v -p codesigning`.
  Gibt es keine, signiert es ad hoc und warnt. Dann musst du die Freigabe nach jedem Build neu erteilen.
- `scripts/build-app.sh --help` zeigt alle Optionen des Build-Skripts. Es läuft aus jedem Verzeichnis.

`make install` beendet eine laufende Instanz, ersetzt die installierte Version und startet sie wieder,
falls sie lief.

Das Build-Skript baut mit `swift build --build-system native`, solange SwiftPM das anbietet (SwiftPM
meldet dabei, dass die Option veraltet ist). Nur so wird das Binary gegen das installierte macOS-SDK
gelinkt; das Standard-Buildsystem trägt dort die Mindestversion 14.0 ein, und macOS zeigt die App dann
mit dem Verhalten und Aussehen von macOS 14. Nach dem Build gibt das Skript die SDK-Version des Binarys
aus und warnt deutlich, wenn sie älter als das installierte SDK ist.

## Erster Start: Bedienungshilfen

FancyMacOSZones braucht Zugriff auf die Bedienungshilfen. Nur so kann es Fenster anderer Apps
verschieben und ihre Größe ändern. Die App fragt beim Start nicht von selbst, sie prüft nur.

1. App starten, zum Beispiel mit `make run`.
2. Das Begrüßungsfenster erscheint. Klicke auf „Zugriff erteilen…“.
3. In Systemeinstellungen › Datenschutz & Sicherheit › Bedienungshilfen den Schalter bei
   FancyMacOSZones einschalten.
4. Der Status wird grün. Das Fenster schließt sich nach kurzer Zeit von selbst.

Das Menüleistensymbol zeigt den Zustand: geteiltes Rechteck heißt aktiv, gestricheltes Rechteck heißt
pausiert, ein Warndreieck heißt, dass der Zugriff fehlt.

## Bedienung

### Fenster per Ziehen einrasten

1. Ziehe ein Fenster an der Titelleiste.
2. Halte dabei ⇧ gedrückt. Die Zonen des Bildschirms unter dem Mauszeiger erscheinen.
3. Die Zone unter dem Mauszeiger ist hervorgehoben.
4. Lass die Maustaste los. Das Fenster füllt die Zone.

Während des Ziehens:

- Rechtsklick schaltet die Zonen ein oder aus. Jeder weitere Rechtsklick schaltet erneut um. So geht
  es auch ohne ⇧. Beim nächsten Ziehen gilt wieder der Normalzustand. Der Rechtsklick geht dabei nicht
  an die App unter dem Mauszeiger, es öffnet sich also kein Kontextmenü.
- ⌃ halten überspannt mehrere Zonen: von der Zone, in der du ⌃ gedrückt hast, bis zur Zone unter dem
  Mauszeiger. Lässt du ⌃ los, gilt wieder nur die Zone unter dem Mauszeiger.
- Nahe der Grenze zweier Zonen loslassen: Beide sind hervorgehoben und das Fenster überspannt beide.
  Wie nah, legt der Empfindlichkeitsradius fest.
- ⎋ (Esc) bricht das Einrasten für diesen Ziehvorgang ab.

Ziehst du ein eingerastetes Fenster wieder heraus, bekommt es seine vorherige Größe zurück und bleibt
unter dem Mauszeiger. Das lässt sich abschalten. Ein Klick auf die Titelleiste, bei dem die Maus nur ein
paar Punkte verrutscht, zählt nicht als Ziehen: Erst ab 4 pt Mausweg rastet ein Fenster aus oder ein.

Im Modus „Immer aktiv“ erscheinen die Zonen bei jedem Ziehen. ⇧ blendet sie dann aus.

Unberührt bleiben: Fenster ausgeschlossener Apps, Vollbildfenster, minimierte Fenster, Sonderfenster
wie Paletten, Bildschirme ohne Zonen, und alles, solange die App pausiert ist oder der Zugriff fehlt.

### Tastenkürzel

Standard ist ⌃⌥⌘. In den Einstellungen wählst du eine andere Kombination: ⌃⌥⇧, ⌃⇧⌘, ⌥⇧⌘ oder ⌃⌥⇧⌘.

| Kürzel | Aktion |
|---|---|
| ⌃⌥⌘← | Fenster in die vorherige Zone |
| ⌃⌥⌘→ | Fenster in die nächste Zone |
| ⌃⌥⌘1 … ⌃⌥⌘9 | Fenster in Zone 1 bis 9 |
| ⌃⌥⌘E | Zonen-Editor auf dem Bildschirm unter dem Mauszeiger öffnen |

Die Kürzel wirken auf das aktive Fenster und die Zonen seines Bildschirms. ← und → laufen im Kreis.
Liegt das Fenster in keiner Zone, springt es in die Zone, die seiner Mitte am nächsten liegt. Gibt es die
gewünschte Zone nicht, ertönt ein Warnton. Während der Pause funktioniert nur ⌃⌥⌘E.

### Menüleiste

- Zonen bearbeiten… (⌘E): öffnet den Editor. Bei mehreren Bildschirmen wählst du den Bildschirm.
- Layout: pro Bildschirm „Keine Zonen“, eine Vorlage mit Zonenanzahl oder ein eigenes Layout.
- Pausieren: schaltet Einrasten und Fenster-Kürzel vorübergehend ab.
- Einstellungen… (⌘,), Über FancyMacOSZones, Beenden (⌘Q).

Neue Bildschirme bekommen automatisch ein Layout: quer „Prioritätsraster (3)“, hochkant „Zeilen (2)“.

## Zonen-Editor

Der Editor liegt über dem Arbeitsbereich eines Bildschirms. Oben schwebt eine Werkzeugleiste. Jede Zone
zeigt ihre Nummer und ihre Größe in Punkten.

Maus:

- Auf freier Fläche ziehen: neue Zone aufziehen. Mit ⌥ geht das auch über anderen Zonen, etwa auf den
  Vorlagen ohne freie Fläche. „Neue Zone“ in der Werkzeugleiste und im Kontextmenü legt eine Zone in der
  Mitte an.
- Zone anklicken: auswählen. ⇧-Klick nimmt sie in die Auswahl auf oder heraus.
- Zone ziehen: Auswahl verschieben.
- Griff oder Kante ziehen: Größe ändern.
- ⌥-Klick in eine Zone: an dieser Stelle vertikal teilen. ⇧⌥-Klick: horizontal teilen.
- Rechtsklick: Kontextmenü mit Vertikal teilen, Horizontal teilen, Duplizieren, Neue Zone, Nach vorne,
  Nach hinten, Löschen und bei Mehrfachauswahl Zusammenführen.
- Kanten rasten an den Rändern des Arbeitsbereichs und an anderen Zonen ein. Hilfslinien zeigen das an.
  ⌘ halten schaltet das Einrasten ab.

Tastatur:

| Taste | Aktion |
|---|---|
| ⌫ oder ⌦ | Auswahl löschen |
| ⎋ | Auswahl aufheben, ohne Auswahl den Editor abbrechen |
| ↩ | speichern |
| ⌘Z / ⇧⌘Z | widerrufen / wiederholen |
| Pfeiltasten | Auswahl um 1 pt verschieben, mit ⇧ um 10 pt |
| ⌘A | alles auswählen |
| ⌘D | duplizieren |
| ⌘W | schließen (wie Abbrechen) |

Die Werkzeugleiste enthält Name, Vorlage, Neue Zone, Teilen, Zusammenführen, Löschen, Alle entfernen,
Widerrufen, Wiederholen, eine Hilfe mit allen Gesten, Abbrechen und Speichern. Bearbeitest du ein eigenes
Layout, überschreibt Speichern dieses Layout. „Als neues Layout speichern“ legt stattdessen eine Kopie an.
Danach nutzt der Bildschirm das gespeicherte Layout. Ein Layout ohne Zonen ist erlaubt.

Ungespeicherte Änderungen gehen nicht unbemerkt verloren: Abbrechen, ⌘W, Beenden der App und das Öffnen
des Editors auf einem anderen Bildschirm fragen vorher nach. Ändert sich der Arbeitsbereich des
Bildschirms (anderer Monitor angeschlossen, Dock verschoben), passt sich der Editor an. Nur wenn sein
Bildschirm getrennt wird, schließt er sich, bei Änderungen nach einer Rückfrage.

## Monitor-Profile

Tab „Monitore“ in den Einstellungen. Ein Profil legt fest, welche externen Monitore verbunden sind und welcher
die Menüleiste bekommt. Alle anderen werden softwareseitig getrennt, bleiben aber am Kabel und tauchen in der
Liste als „Getrennt“ auf. Namen liest die App aus dem Monitor (EDID), du musst nichts nachschlagen.

- Umschalten: Menüleiste › Monitor-Profil, oder ⌃⌥ plus Zahl (1 bis 9, pro Profil wählbar). Funktioniert auch
  pausiert.
- „Neues Profil aus aktuellem Zustand“ übernimmt die gerade verbundenen Monitore.
- Der letzte verbundene Monitor wird nie getrennt, das integrierte Display des Macs wird nie geschaltet.
- Technik: interne macOS-Funktion `SLSConfigureDisplayEnabled` (wie BetterDisplay). Fehlt sie in einer
  künftigen macOS-Version, zeigt der Tab einen Hinweis.

## Einstellungen

- **Allgemein**: Zugriffsstatus, Pause, Start beim Anmelden und erkannte Konflikte. Unter „Ziehen“:
  Aktivierungsmodus, Aktivierungstaste (Standard ⇧), Taste zum Überspannen (Standard ⌃), Rechtsklick
  schaltet Zonen um, Zonen auf allen Bildschirmen, ursprüngliche Größe beim Herausziehen,
  Empfindlichkeitsradius (0 bis 50 pt) und das Verhalten bei überlappenden Zonen. Dazu die Liste der
  ausgeschlossenen Apps.
- **Bildschirme**: pro Bildschirm Layout, Zonenanzahl, Abstand (0 bis 40 pt), Vorschau und Editor.
  Gespeicherte Layouts umbenennen oder löschen. Getrennte Bildschirme aus der Konfiguration entfernen.
- **Darstellung**: Zonenfarbe, Hervorhebung, Rahmen, Deckkraft und Zonennummern, mit Live-Vorschau.
- **Tastatur**: Tastenkürzel an oder aus, Modifier-Kombination, Übersicht aller Kürzel.

Änderungen gelten sofort. Die Konfiguration liegt in
`~/Library/Application Support/FancyMacOSZones/config.json`. Eine unlesbare Datei legt die App als
`config.broken-<Zeitstempel>.json` daneben und startet mit Standardwerten.

## Konflikte mit anderen Werkzeugen

- **macOS-Fensteranordnung** (ab macOS 15): Ziehen an den Bildschirmrand oder ⌥ beim Ziehen ordnet
  Fenster ebenfalls an. Abschalten unter Systemeinstellungen › Schreibtisch & Dock › Fenster. Das ist
  besonders wichtig, wenn du ⌥ als Aktivierungstaste oder Taste zum Überspannen wählst.
- **Rectangle**: In Rectangle die Option „Snap windows by dragging“ ausschalten oder Rectangle beenden.
- **Magnet, BetterSnapTool, Loop**: rasten beim Ziehen eventuell ebenfalls ein.
- **Tastenkürzel**: macOS lehnt doppelte Tastenkürzel nicht ab. Belegt ein anderes Programm dieselbe
  Kombination, reagieren beide. Rectangle und Magnet nutzen standardmäßig ⌃⌥⌘← und ⌃⌥⌘→ für den
  Bildschirmwechsel, genau wie die Standardkürzel dieser App. Wähle dann unter Einstellungen › Tastatur
  eine andere Kombination oder lösche die Kürzel im anderen Programm.

Die App erkennt die macOS-Fensteranordnung, Rectangle (Ziehen und die Kürzel für den Bildschirmwechsel)
sowie laufende Programme wie Magnet und zeigt sie unter Einstellungen › Allgemein an. Andere doppelte
Tastenkürzel erkennt sie nicht.

## Fehlerbehebung

**Zugriff erteilt, aber nichts rastet ein.** Nach einem Build mit Ad-hoc-Signatur oder einem Wechsel des
Zertifikats passt die alte Freigabe nicht mehr. Freigabe zurücksetzen, App neu starten, Zugriff erneut
erteilen:

```sh
tccutil reset Accessibility dev.pierce.FancyMacOSZones
```

**Zonen erscheinen nicht.** Prüfe das Menüleistensymbol (Warndreieck, Pause), das Layout des Bildschirms
(„Keine Zonen“), die Liste der ausgeschlossenen Apps und die Aktivierungstaste. Vollbildfenster rasten
nie ein.

**Logs live ansehen:**

```sh
log stream --level debug --predicate 'subsystem == "dev.pierce.FancyMacOSZones"'
```

Ohne `--level debug` zeigt `log stream` nur Hinweise und Fehler. Die Info- und Debug-Meldungen fehlen
dann, etwa „Drag ignored: …“ mit dem Grund, warum ein Ziehen nicht einrastet. Rückblickend zeigt

```sh
log show --info --last 10m --predicate 'subsystem == "dev.pierce.FancyMacOSZones"'
```

auch die Info-Meldungen. Debug-Meldungen speichert macOS nicht, sie erscheinen nur live mit
`log stream --level debug`.

**Selbsttest:**

```sh
make selftest
```

Der Selbsttest startet die App über `open`, schreibt einen Bericht nach `build/selftest.txt` und gibt ihn
aus. Er listet Bildschirme, Zonen und den Zugriffsstatus und prüft die Koordinatenumrechnung, die Lage der
Zonen im Arbeitsbereich und das Speichern und Laden der Konfiguration. Die Datei `config.json` bleibt dabei
unverändert, auch wenn sie unlesbar ist; das meldet der Test dann als Fehler. Mit Zugriff öffnet er
zusätzlich ein Testfenster und rastet es in die ersten drei Zonen ein.
Schlägt ein Schritt fehl, endet `make selftest` mit einem Fehlercode. Der Test des echten Ziehens mit
künstlichen Maus- und Tastaturereignissen läuft so (währenddessen Maus und Tastatur nicht berühren, keine
andere Instanz darf laufen):

```sh
open -n -W build/FancyMacOSZones.app --args --self-test-drag --output "$PWD/build/selftest-drag.txt"
```

Der Pfad nach `--output` muss absolut sein, denn über `open` gestartete Apps laufen im Verzeichnis `/`.

Der Drag-Test zieht das Fenster zuerst mit ⇧ in eine Zone und danach ohne Taste wieder heraus (prüft
„Ursprüngliche Größe wiederherstellen“). Zusätzliche Optionen:

- `--target <Bundle-ID>` nimmt statt des Testfensters das erste Fenster einer laufenden App, etwa
  `com.apple.finder`, und stellt dessen Rahmen danach wieder her.
- `--start-size <B>x<H>` gibt dem Fenster vor dem Test diese Größe, z. B. `760x1780`.
- `--zone <N>` zieht in Zone N statt in Zone 1.

Den Anmeldestart kann jede Kopie der App auch per Kommandozeile setzen, etwa nach dem Installieren:
`open -n -W /Applications/FancyMacOSZones.app --args --login-item on` (oder `off`, `status`).

Mit `--snapshot-ui` rendert die App alle Einstellungs-Tabs, das Onboarding und den Editor als PNG in den
Ordner der `--output`-Datei und schreibt den Aufbau des Statusmenüs in den Bericht.

**Fenster passt nicht genau in die Zone.** Manche Apps haben eine Mindestgröße. Ist die Zone kleiner,
ragt das Fenster über sie hinaus. Fenster mit fester Größe werden in der Zone zentriert.

**Fenster rasten doppelt oder springen.** Vermutlich laufen zwei Instanzen, etwa die installierte und die
gebaute. `make run` und `make install` beenden laufende Instanzen vorher.

**Konfiguration zurücksetzen:** App beenden und
`~/Library/Application Support/FancyMacOSZones/config.json` löschen.

## Projektstruktur

```text
Package.swift                 Swift-Paket (macOS 14, Swift 5, keine Abhängigkeiten)
Sources/ZonesCore/            reine Logik ohne AppKit: Modelle, Vorlagen, Geometrie,
                              Hit-Test, Navigation, Editor-Mathematik
Sources/FancyMacOSZones/
  App/                        Start, AppDelegate, AppModel (Konfiguration), Menüleiste, Begrüßung
  Settings/                   Einstellungsfenster (SwiftUI)
  Editor/                     Zonen-Editor
  Snapping/                   Ziehen und Einrasten, Overlay, Fenster setzen, Selbsttest
  System/                     Bedienungshilfen (AX), Bildschirme, Tastenkürzel, Anmeldeobjekt,
                              Konflikterkennung, Logging
Tests/ZonesCoreTests/         Unit-Tests für ZonesCore
Resources/Info.plist          Bundle-Metadaten (LSUIElement, Bundle-ID dev.pierce.FancyMacOSZones)
scripts/build-app.sh          baut, signiert, installiert und startet das App-Bundle
scripts/make-icon.swift       zeichnet das App-Symbol und erzeugt AppIcon.icns
docs/SPEC.md                  Spezifikation
Makefile                      Kurzbefehle
```

So greift alles ineinander:

- Globale Ereignis-Monitore erkennen Mausklicks, Ziehen, Modifier und ⎋. Beim Ziehen ermittelt die App
  per Accessibility-API das Fenster unter dem Mauszeiger und prüft, ob es sich bewegt.
- Sind die Zonen aktiv, zeichnen durchklickbare Overlay-Fenster die Zonen jedes Bildschirms. Der Hit-Test
  folgt dem Algorithmus von FancyZones.
- Beim Loslassen setzt die App Position und Größe des Fensters über die Accessibility-API.
- Die Tastenkürzel laufen über Carbon `RegisterEventHotKey` und brauchen keine eigene Freigabe.
- Die Konfiguration ist eine JSON-Datei. Bildschirme werden über ihre stabile Display-UUID erkannt.

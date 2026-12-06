# FancyMacOSZones: common tasks. `make help` lists them.
# Works with GNU make 3.81 (the version shipped with macOS), also via `make -C <dir>` or `make -f <path>`.

# Absolute project root: the directory of this Makefile.
ROOT := $(patsubst %/,%,$(dir $(abspath $(lastword $(MAKEFILE_LIST)))))
APP := $(ROOT)/build/FancyMacOSZones.app
SELFTEST_REPORT := $(ROOT)/build/selftest.txt
# Extra options for scripts/build-app.sh, e.g. `make app APP_FLAGS=--debug`.
APP_FLAGS ?=

.DEFAULT_GOAL := app
.PHONY: help build test app run install selftest clean

help:
	@echo "make build     swift build (Debug)"
	@echo "make test      swift test"
	@echo "make app       App-Bundle bauen und signieren: build/FancyMacOSZones.app (Standardziel)"
	@echo "make run       App bauen, laufende Instanz beenden, App starten"
	@echo "make install   App bauen und nach /Applications installieren (sonst ~/Applications)"
	@echo "make selftest  App bauen, Selbsttest ausführen, Bericht ausgeben (build/selftest.txt)"
	@echo "make clean     .build und build löschen"
	@echo ""
	@echo "Optionen: APP_FLAGS=--debug (Debug-Build), APP_FLAGS=--no-sign (unsigniert),"
	@echo "          SIGN_IDENTITY=<SHA-1 | Name | -> (Signatur-Identität, - für ad hoc)"

build:
	swift build --package-path "$(ROOT)"

test:
	swift test --package-path "$(ROOT)"

app:
	"$(ROOT)/scripts/build-app.sh" $(APP_FLAGS)

# Same as `app` followed by `open build/FancyMacOSZones.app`, but quits a running instance first,
# so the new build really starts (and an installed copy does not snap windows twice).
run:
	"$(ROOT)/scripts/build-app.sh" --open $(APP_FLAGS)

install:
	"$(ROOT)/scripts/build-app.sh" --install $(APP_FLAGS)

# Launched through LaunchServices (open), so the Accessibility permission of the app applies,
# not the one of the terminal. The app writes the report and exits on its own. `open -W` does not pass
# on the app's exit code, so the verdict line of the report decides the result.
selftest: app
	@rm -f "$(SELFTEST_REPORT)"
	@echo "==> Selbsttest: open -n -W build/FancyMacOSZones.app --args --self-test"
	@open -n -W "$(APP)" --args --self-test --output "$(SELFTEST_REPORT)"
	@if [ -s "$(SELFTEST_REPORT)" ]; then \
		cat "$(SELFTEST_REPORT)"; \
	else \
		echo "Fehler: Kein Bericht unter $(SELFTEST_REPORT). Absturzberichte: ~/Library/Logs/DiagnosticReports" >&2; \
		exit 1; \
	fi
	@grep -q '^ERGEBNIS: PASS' "$(SELFTEST_REPORT)" || { echo "Fehler: Der Selbsttest ist fehlgeschlagen." >&2; exit 1; }

clean:
	rm -rf "$(ROOT)/.build" "$(ROOT)/build"

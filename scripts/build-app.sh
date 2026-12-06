#!/bin/bash
# Builds build/FancyMacOSZones.app from the Swift package, signs it and optionally installs or opens it.
#
# Usage: scripts/build-app.sh [--debug] [--install] [--no-sign] [--open]
#
#   --release   Release build (default).
#   --debug     Debug build instead of release.
#   --install   Install into /Applications (fallback ~/Applications). Quits a running instance first
#               and starts the installed app again if one was running.
#   --no-sign   Skip code signing. The binary keeps only the linker's ad-hoc signature, so the
#               Accessibility permission does not survive rebuilds.
#   --open      Quit a running instance, then open the built (with --install: the installed) app.
#
# Signing identity: $SIGN_IDENTITY (SHA-1, certificate name or "-" for ad-hoc), else the first
# "Apple Development" identity from `security find-identity -v -p codesigning`, else ad-hoc with a
# warning. A stable identity keeps the Accessibility permission across rebuilds.
#
# SDK: the binary must be linked against the installed macOS SDK (LC_BUILD_VERSION sdk), otherwise macOS
# runs it with the compatibility behavior and look of the older SDK. SwiftPM's default build system
# (swiftbuild) records the deployment target (14.0) there, the native build system the real SDK. The
# script therefore builds with `--build-system native` while SwiftPM offers it (it prints a deprecation
# warning), falls back to the default build system otherwise, and checks the result.
#
# Works from any directory: all paths are resolved from the real location of this script.
set -euo pipefail

APP_NAME="FancyMacOSZones"
BUNDLE_ID="dev.pierce.FancyMacOSZones"

# Resolve the real script location, also when it is called through a symlink.
SCRIPT_SOURCE="${BASH_SOURCE[0]}"
while [ -L "$SCRIPT_SOURCE" ]; do
    SCRIPT_LINK_DIR="$(cd -P "$(dirname "$SCRIPT_SOURCE")" && pwd)"
    SCRIPT_SOURCE="$(readlink "$SCRIPT_SOURCE")"
    case "$SCRIPT_SOURCE" in
        /*) ;;
        *) SCRIPT_SOURCE="$SCRIPT_LINK_DIR/$SCRIPT_SOURCE" ;;
    esac
done
SCRIPT_DIR="$(cd -P "$(dirname "$SCRIPT_SOURCE")" && pwd)"
ROOT="$(cd -P "$SCRIPT_DIR/.." && pwd)"
BUILD_DIR="$ROOT/build"
APP_PATH="$BUILD_DIR/$APP_NAME.app"
PLIST_SOURCE="$ROOT/Resources/Info.plist"
ICON_SCRIPT="$SCRIPT_DIR/make-icon.swift"
ICON_CACHE="$BUILD_DIR/AppIcon.icns"

CONFIGURATION="release"
DO_INSTALL=0
DO_SIGN=1
DO_OPEN=0

# Temporary paths, removed on exit.
STAGING_DIR=""
TOOLS_DIR=""
INSTALL_STAGING=""
# Set by quit_running_app when an instance had to be quit.
WAS_RUNNING=0
# Set by install_app.
INSTALLED_PATH=""

# MARK: - Output

step() { printf '==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf 'Warnung: %s\n' "$*" >&2; }
fail() {
    printf 'Fehler: %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<EOF
Aufruf: scripts/build-app.sh [--debug] [--install] [--no-sign] [--open]

Baut build/$APP_NAME.app aus dem Swift-Paket und signiert es.

  --release   Release-Build (Standard)
  --debug     Debug-Build statt Release
  --install   nach /Applications installieren (sonst ~/Applications), laufende Instanz vorher beenden
  --no-sign   nicht signieren (Bedienungshilfen-Freigabe übersteht keinen neuen Build)
  --open      laufende Instanz beenden und die gebaute (mit --install: die installierte) App starten
  -h, --help  diese Hilfe

Umgebung:
  SIGN_IDENTITY  Signatur-Identität (SHA-1, Zertifikatsname oder - für ad hoc).
                 Standard: erste "Apple Development"-Identität aus
                 security find-identity -v -p codesigning, sonst ad hoc.
EOF
}

cleanup() {
    local status=$?
    if [ -n "$STAGING_DIR" ]; then rm -rf "$STAGING_DIR"; fi
    if [ -n "$TOOLS_DIR" ]; then rm -rf "$TOOLS_DIR"; fi
    if [ -n "$INSTALL_STAGING" ]; then rm -rf "$INSTALL_STAGING"; fi
    if [ "$status" -ne 0 ]; then
        printf 'build-app.sh: abgebrochen (Exit-Code %d)\n' "$status" >&2
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# MARK: - Helpers

require_tool() {
    if ! command -v "$1" >/dev/null 2>&1; then
        fail "$1 nicht gefunden. $2"
    fi
}

# Prints a top-level string value of an Info.plist, or nothing.
plist_value() {
    plutil -extract "$2" raw -o - "$1" 2>/dev/null || true
}

# PIDs of this user's running instances (also matches the self-test helper).
running_pids() {
    pgrep -x -u "$(id -u)" "$APP_NAME" 2>/dev/null || true
}

# Asks every running instance to quit (Apple Event, so the app saves its configuration) and waits.
quit_running_app() {
    if [ -z "$(running_pids)" ]; then
        return 0
    fi
    WAS_RUNNING=1
    step "Beende laufende Instanz von $APP_NAME"
    local ticks=0
    while [ -n "$(running_pids)" ]; do
        if [ "$ticks" -ge 150 ]; then
            fail "$APP_NAME ließ sich nicht beenden. Bitte manuell beenden (Menüleiste › Beenden) und erneut versuchen."
        fi
        # Re-send every 2 s: with several instances each quit reaches only one of them.
        # The "is running" guard makes sure AppleScript never launches the app just to quit it.
        if [ $((ticks % 20)) -eq 0 ]; then
            osascript -e "if application id \"$BUNDLE_ID\" is running then" \
                -e 'with timeout of 5 seconds' \
                -e "tell application id \"$BUNDLE_ID\" to quit" \
                -e 'end timeout' \
                -e 'end if' >/dev/null 2>&1 || true
        fi
        sleep 0.1
        ticks=$((ticks + 1))
    done
}

# True when the dotted version $1 is lower than $2 (major, minor, patch; missing parts count as 0).
version_lt() {
    local a b i x y
    IFS=. read -r -a a <<<"$1"
    IFS=. read -r -a b <<<"$2"
    for i in 0 1 2; do
        x="${a[i]:-0}"
        y="${b[i]:-0}"
        x="${x//[^0-9]/}"
        y="${y//[^0-9]/}"
        x="${x:-0}"
        y="${y:-0}"
        if [ "$x" -lt "$y" ]; then return 0; fi
        if [ "$x" -gt "$y" ]; then return 1; fi
    done
    return 1
}

# Prints the SDK the binary was linked against (LC_BUILD_VERSION) and warns loudly when it is older than
# the installed SDK: macOS then applies the compatibility behavior and appearance of that older SDK.
check_sdk_version() {
    if ! command -v otool >/dev/null 2>&1; then
        return 0
    fi
    local linked installed
    linked="$(otool -l "$1" | awk '$1 == "cmd" && $2 == "LC_BUILD_VERSION" { found = 1 } found && $1 == "sdk" { print $2; exit }')"
    installed="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
    if [ -z "$linked" ]; then
        warn "Die SDK-Version des Binarys ist nicht lesbar (kein LC_BUILD_VERSION)."
        return 0
    fi
    info "Gelinkt gegen macOS-SDK $linked (installiert: ${installed:-unbekannt})"
    if [ -n "$installed" ] && version_lt "$linked" "$installed"; then
        warn "################################################################################"
        warn "Das Binary ist gegen das macOS-SDK $linked gelinkt, installiert ist SDK $installed."
        warn "macOS führt die App dann mit dem Verhalten und Aussehen von SDK $linked aus."
        warn "Ursache ist meist das Standard-Buildsystem von SwiftPM. Prüfe, ob"
        warn "swift build --build-system native verfügbar ist (swift build --help)."
        warn "################################################################################"
    fi
}

# Warns about dynamic libraries outside the OS that would not travel with the bundle.
check_linked_libraries() {
    if ! command -v otool >/dev/null 2>&1; then
        return 0
    fi
    local foreign
    foreign="$(otool -L "$1" | tail -n +2 | awk '{ print $1 }' | grep -vE '^(/System/Library/|/usr/lib/)' || true)"
    if [ -n "$foreign" ]; then
        warn "Das Binary lädt Bibliotheken außerhalb von macOS, die nicht im Bundle liegen:"
        sed 's/^/      /' <<<"$foreign" >&2
    fi
}

# Regenerates build/AppIcon.icns when it is missing or make-icon.swift is newer.
ensure_icon() {
    if [ -s "$ICON_CACHE" ] && [ ! "$ICON_SCRIPT" -nt "$ICON_CACHE" ]; then
        return 0
    fi
    step "Erzeuge App-Symbol"
    TOOLS_DIR="$(mktemp -d "${TMPDIR:-/tmp}/$APP_NAME-icon.XXXXXX")"
    xcrun --sdk macosx swiftc -swift-version 5 -o "$TOOLS_DIR/make-icon" "$ICON_SCRIPT" \
        || fail "scripts/make-icon.swift ließ sich nicht kompilieren."
    "$TOOLS_DIR/make-icon" "$ICON_CACHE" | sed 's/^/    /' \
        || fail "Das App-Symbol konnte nicht erzeugt werden."
    rm -rf "$TOOLS_DIR"
    TOOLS_DIR=""
}

# Signs the bundle with a stable identity if possible and verifies the result.
sign_app() {
    local app="$1" identity="${SIGN_IDENTITY:-}" label="" output
    if [ -n "$identity" ]; then
        label="$identity (SIGN_IDENTITY)"
    else
        local identities
        identities="$(security find-identity -v -p codesigning 2>/dev/null || true)"
        identity="$(awk '/"Apple Development: / { print $2; exit }' <<<"$identities")"
        label="$(awk -F'"' '/"Apple Development: / { print $2; exit }' <<<"$identities")"
        if [ -z "$identity" ]; then
            identity="-"
            warn "Keine \"Apple Development\"-Identität im Schlüsselbund gefunden, signiere ad hoc."
        fi
    fi
    if [ "$identity" = "-" ]; then
        label="ad hoc"
        warn "Ad-hoc-Signatur: Die Bedienungshilfen-Freigabe gilt nur für diesen Build und muss nach jedem Build neu erteilt werden (vorher: tccutil reset Accessibility $BUNDLE_ID)."
    fi

    step "Signiere mit $label"
    if ! output="$(codesign --force --sign "$identity" --identifier "$BUNDLE_ID" --timestamp=none "$app" 2>&1)"; then
        printf '%s\n' "$output" >&2
        fail "codesign ist fehlgeschlagen. Tipp: Schlüsselbund entsperren (security unlock-keychain) oder SIGN_IDENTITY=- für eine Ad-hoc-Signatur setzen."
    fi
    if ! output="$(codesign --verify --strict --verbose=1 "$app" 2>&1)"; then
        printf '%s\n' "$output" >&2
        fail "Die Signaturprüfung (codesign --verify --strict) ist fehlgeschlagen."
    fi
    info "Signatur geprüft (codesign --verify --strict)"
}

# Copies the built app into /Applications (fallback ~/Applications) and sets INSTALLED_PATH.
install_app() {
    local dest_dir="/Applications"
    local existing="$dest_dir/$APP_NAME.app"
    if [ ! -w "$dest_dir" ]; then
        dest_dir="$HOME/Applications"
        info "Keine Schreibrechte für /Applications, weiche auf $dest_dir aus."
    elif [ -e "$existing" ] && [ ! -O "$existing" ]; then
        dest_dir="$HOME/Applications"
        warn "$existing gehört einem anderen Benutzer und bleibt unverändert. Installiere nach $dest_dir."
    fi
    mkdir -p "$dest_dir" || fail "$dest_dir konnte nicht angelegt werden."
    local dest="$dest_dir/$APP_NAME.app"
    if [ -e "$dest" ]; then
        local existing_id
        existing_id="$(plist_value "$dest/Contents/Info.plist" CFBundleIdentifier)"
        if [ "$existing_id" != "$BUNDLE_ID" ]; then
            fail "$dest ist keine $APP_NAME-App (CFBundleIdentifier: ${existing_id:-unbekannt}). Abbruch, nichts überschrieben."
        fi
    fi

    step "Installiere nach $dest_dir"
    # Copy next to the destination first, so the old version stays intact if the copy fails.
    INSTALL_STAGING="$dest_dir/.$APP_NAME.app.installing-$$"
    rm -rf "$INSTALL_STAGING"
    ditto "$APP_PATH" "$INSTALL_STAGING" || fail "ditto nach $dest_dir ist fehlgeschlagen."

    quit_running_app
    if [ -e "$dest" ]; then
        rm -rf "$dest" || fail "Die alte Version unter $dest ließ sich nicht entfernen."
    fi
    mv "$INSTALL_STAGING" "$dest" || fail "$dest konnte nicht angelegt werden."
    INSTALL_STAGING=""

    if [ "$DO_SIGN" -eq 1 ]; then
        codesign --verify --strict "$dest" || fail "Die Signatur der installierten App ist ungültig: $dest"
    fi
    INSTALLED_PATH="$dest"
    step "Installiert: $dest"
}

# MARK: - Arguments and checks

while [ $# -gt 0 ]; do
    case "$1" in
        --debug) CONFIGURATION="debug" ;;
        --release) CONFIGURATION="release" ;;
        --install) DO_INSTALL=1 ;;
        --no-sign) DO_SIGN=0 ;;
        --open) DO_OPEN=1 ;;
        -h | --help)
            usage
            exit 0
            ;;
        *)
            printf 'Unbekannte Option: %s\n\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
    shift
done

if [ "$(uname -s)" != "Darwin" ]; then
    fail "Dieses Skript läuft nur unter macOS."
fi
require_tool swift "Xcode oder die Command Line Tools installieren (xcode-select --install)."
require_tool xcrun "Xcode oder die Command Line Tools installieren (xcode-select --install)."
require_tool plutil "plutil gehört zu macOS."
require_tool iconutil "iconutil gehört zu macOS."
if [ "$DO_SIGN" -eq 1 ]; then
    require_tool codesign "codesign gehört zu macOS."
    require_tool security "security gehört zu macOS."
fi
if [ "$DO_INSTALL" -eq 1 ]; then
    require_tool ditto "ditto gehört zu macOS."
fi
if [ "$DO_INSTALL" -eq 1 ] || [ "$DO_OPEN" -eq 1 ]; then
    require_tool osascript "osascript gehört zu macOS."
fi

# NSCursor.frameResize and other APIs used by the app exist from the macOS 15 SDK on.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || true)"
if [ -n "$SDK_VERSION" ] && version_lt "$SDK_VERSION" "15.0"; then
    fail "Gefunden: macOS-SDK $SDK_VERSION. Nötig ist das macOS-15-SDK oder neuer (Xcode 16 oder neuer bzw. die passenden Command Line Tools)."
fi

[ -f "$PLIST_SOURCE" ] || fail "Resources/Info.plist fehlt ($PLIST_SOURCE)."
[ -f "$ICON_SCRIPT" ] || fail "scripts/make-icon.swift fehlt ($ICON_SCRIPT)."
plutil -lint -s "$PLIST_SOURCE" || fail "Resources/Info.plist ist keine gültige Property List."
[ "$(plist_value "$PLIST_SOURCE" CFBundleExecutable)" = "$APP_NAME" ] \
    || fail "CFBundleExecutable in Resources/Info.plist muss $APP_NAME sein."
[ "$(plist_value "$PLIST_SOURCE" CFBundleIdentifier)" = "$BUNDLE_ID" ] \
    || fail "CFBundleIdentifier in Resources/Info.plist muss $BUNDLE_ID sein."

# MARK: - Build

# The native build system links against the installed SDK (see the header). Only used while SwiftPM
# still lists it.
BUILD_SYSTEM_ARGS=()
if swift build --help 2>/dev/null | grep -qE '^[[:space:]]+native[[:space:]]'; then
    BUILD_SYSTEM_ARGS=(--build-system native)
fi

# Builds the app product with the selected build system (bash 3.2 safe for an empty argument list).
build_binary() {
    swift build --package-path "$ROOT" --configuration "$CONFIGURATION" \
        ${BUILD_SYSTEM_ARGS[@]+"${BUILD_SYSTEM_ARGS[@]}"} --product "$APP_NAME"
}

step "Baue $APP_NAME ($CONFIGURATION${BUILD_SYSTEM_ARGS[*]+, ${BUILD_SYSTEM_ARGS[*]}})"
if ! build_binary; then
    if [ "${#BUILD_SYSTEM_ARGS[@]}" -gt 0 ]; then
        warn "swift build mit ${BUILD_SYSTEM_ARGS[*]} ist fehlgeschlagen, versuche das Standard-Buildsystem."
        BUILD_SYSTEM_ARGS=()
        build_binary || fail "swift build ist fehlgeschlagen."
    else
        fail "swift build ist fehlgeschlagen."
    fi
fi
# Same flags, so the path belongs to the build system that produced the binary.
BIN_DIR="$(swift build --package-path "$ROOT" --configuration "$CONFIGURATION" \
    ${BUILD_SYSTEM_ARGS[@]+"${BUILD_SYSTEM_ARGS[@]}"} --show-bin-path 2>/dev/null | tail -n 1)" \
    || fail "swift build --show-bin-path ist fehlgeschlagen."
BINARY="$BIN_DIR/$APP_NAME"
[ -x "$BINARY" ] || fail "Binary nicht gefunden: $BINARY"
check_linked_libraries "$BINARY"
check_sdk_version "$BINARY"

mkdir -p "$BUILD_DIR"
ensure_icon

# MARK: - Bundle

step "Erstelle App-Bundle"
# Assemble in a staging directory, so a failed build never leaves a half-written app behind.
STAGING_DIR="$(mktemp -d "$BUILD_DIR/.staging.XXXXXX")"
STAGED_APP="$STAGING_DIR/$APP_NAME.app"
mkdir -p "$STAGED_APP/Contents/MacOS" "$STAGED_APP/Contents/Resources"
cp "$BINARY" "$STAGED_APP/Contents/MacOS/$APP_NAME"
cp "$PLIST_SOURCE" "$STAGED_APP/Contents/Info.plist"
printf 'APPL????' >"$STAGED_APP/Contents/PkgInfo"
cp "$ICON_CACHE" "$STAGED_APP/Contents/Resources/AppIcon.icns"
# Finder info or resource forks would break the strict signature check.
xattr -cr "$STAGED_APP" 2>/dev/null || true

if [ "$DO_SIGN" -eq 1 ]; then
    sign_app "$STAGED_APP"
else
    warn "--no-sign: Bundle ist nicht signiert (nur die Ad-hoc-Signatur des Linkers). Die Bedienungshilfen-Freigabe muss nach jedem Build neu erteilt werden."
fi

# Replace the previous bundle. A running instance keeps working: its files are unlinked, not overwritten.
rm -rf "$APP_PATH"
mv "$STAGED_APP" "$APP_PATH"
rm -rf "$STAGING_DIR"
STAGING_DIR=""

# Keep the debug symbols of this build (if any) next to the app for symbolicating crash reports.
rm -rf "$BUILD_DIR/$APP_NAME.app.dSYM"
if [ -d "$BIN_DIR/$APP_NAME.dSYM" ]; then
    cp -R "$BIN_DIR/$APP_NAME.dSYM" "$BUILD_DIR/$APP_NAME.app.dSYM"
fi

step "Fertig: $APP_PATH"

# MARK: - Install and open

if [ "$DO_INSTALL" -eq 1 ]; then
    install_app
    if [ "$DO_OPEN" -eq 1 ] || [ "$WAS_RUNNING" -eq 1 ]; then
        step "Starte $INSTALLED_PATH"
        open "$INSTALLED_PATH" || fail "open $INSTALLED_PATH ist fehlgeschlagen."
    fi
elif [ "$DO_OPEN" -eq 1 ]; then
    quit_running_app
    step "Starte $APP_PATH"
    open "$APP_PATH" || fail "open $APP_PATH ist fehlgeschlagen."
fi

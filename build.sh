#!/bin/bash
#
# Baut RepoCheck.app inklusive Widget-Extension.
#
#   ./build.sh             nur bauen (build/RepoCheck.app)
#   ./build.sh --install   zusätzlich nach ~/Applications installieren und registrieren
#   ./build.sh --open      bauen, installieren und starten
#   ./build.sh --dmg       zusätzlich build/RepoCheck.dmg für ein Release bauen
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD="$ROOT/build"

# Den pre-commit-Hook (Token-Schutz) bei jedem Build erneut aktivieren, damit er
# auch nach einem frischen Klon oder einem neuen Git-Repo nicht fehlt.
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    bash "$ROOT/setup.sh" >/dev/null || true
fi
APP="$BUILD/RepoCheck.app"
WIDGET="$APP/Contents/PlugIns/RepoCheckWidget.appex"

TARGET="$(uname -m)-apple-macos14.0"
SWIFT_FLAGS=(-O -swift-version 5 -target "$TARGET" -parse-as-library)

APP_SOURCES=$(find "$ROOT/Sources/Shared" "$ROOT/Sources/App" -name '*.swift')
WIDGET_SOURCES=$(find "$ROOT/Sources/Shared" "$ROOT/Sources/Widget" -name '*.swift')

# Die Widget-Extension muss über NSExtensionMain starten. Ohne diesen Einstiegspunkt
# startet sie direkt in WidgetBundle.main() und stürzt beim Laden ab; macOS zeigt
# das Widget dann nicht in der Auswahl.
check_widget_entry() {
    local binary="$1" entryoff text_vmaddr text_fileoff entry_addr stub

    # LC_MAIN nennt den Einstieg als Dateioffset, __TEXT bildet ihn auf eine
    # Ladeadresse ab. Dort steht ein Sprung-Stub mit dem Namen der Funktion.
    read -r entryoff text_vmaddr text_fileoff <<< "$(otool -l "$binary" | awk '
        $1 == "cmd" && $2 == "LC_MAIN" {main = 1}
        main && $1 == "entryoff" {entry = $2; main = 0}
        $1 == "segname" && $2 == "__TEXT" {text = 1}
        text && $1 == "vmaddr" {vm = $2}
        text && $1 == "fileoff" {fo = $2; text = 0}
        END {print entry, vm, fo}')"

    entry_addr=$(printf '0x%016x' $(( text_vmaddr + entryoff - text_fileoff )))
    stub=$(otool -Iv "$binary" | awk -v want="$entry_addr" '$1 == want {print $3; exit}')

    if [[ "$stub" != "_NSExtensionMain" ]]; then
        echo "FEHLER: Einstieg der Widget-Extension ist nicht _NSExtensionMain (gefunden: ${stub:-nichts})."
        echo "        So stürzt das Widget beim Laden ab und erscheint nicht in der Auswahl."
        echo "        Beim Widget-Aufruf in build.sh fehlt: -Xlinker -e -Xlinker _NSExtensionMain"
        exit 1
    fi

    echo "==> Widget-Einstiegspunkt geprüft: _NSExtensionMain"
}

echo "==> Baue App"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$WIDGET/Contents/MacOS"

# shellcheck disable=SC2086
swiftc "${SWIFT_FLAGS[@]}" \
    -o "$APP/Contents/MacOS/RepoCheck" \
    $APP_SOURCES

cp "$ROOT/Resources/Info-App.plist" "$APP/Contents/Info.plist"
cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> Baue Widget-Extension"
# shellcheck disable=SC2086
swiftc "${SWIFT_FLAGS[@]}" \
    -application-extension \
    -framework WidgetKit \
    -framework SwiftUI \
    -Xlinker -e -Xlinker _NSExtensionMain \
    -o "$WIDGET/Contents/MacOS/RepoCheckWidget" \
    $WIDGET_SOURCES

check_widget_entry "$WIDGET/Contents/MacOS/RepoCheckWidget"

cp "$ROOT/Resources/Info-Widget.plist" "$WIDGET/Contents/Info.plist"
printf 'XPC!????' > "$WIDGET/Contents/PkgInfo"

echo "==> Signiere (ad-hoc)"
# macOS registriert Widget-Extensions nur, wenn sie sandboxed sind.
codesign --force --sign - --timestamp=none \
    --entitlements "$ROOT/Resources/RepoCheckWidget.entitlements" \
    "$WIDGET"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"

VERSION=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")
echo "==> Fertig: $APP (Version $VERSION)"

# Installationsimage für ein GitHub-Release. Der Auto-Updater lädt genau diese
# Datei, prüft die Prüfsumme und ersetzt die laufende App.
if [[ "${1:-}" == "--dmg" ]]; then
    DMG="$BUILD/RepoCheck.dmg"
    RW="$BUILD/RepoCheck-rw.dmg"
    MOUNT="$BUILD/dmg-mount"

    # Aufräumen auch bei Abbruch: sonst bleibt ein Image eingehängt.
    cleanup_dmg() {
        diskutil eject "$MOUNT" >/dev/null 2>&1 || true
        rmdir "$MOUNT" 2>/dev/null || true
        rm -f "$RW"
    }
    trap cleanup_dmg EXIT

    # Beschreibbar bauen und einhängen: nur so lassen sich die Symboldatei am
    # Wurzelverzeichnis und das Finder-Flag "C" setzen. Ein leeres Image mit
    # Größe geht auch auf macOS 15; "create from <Ordner>" kann das erst ab 26.
    # Keine Ausgabeumleitung: schlägt ein Schritt fehl, steht die Meldung im Log
    # (in CI sonst nur "Process completed with exit code 1").
    SIZE=$(( $(du -sk "$APP" | cut -f1) * 2 + 20480 ))
    diskutil image create blank --format RAW --size "${SIZE}k" --volumeName RepoCheck "$RW"
    # diskutil braucht einen vorhandenen Mountpunkt.
    mkdir -p "$MOUNT"
    diskutil image attach -nobrowse -mountPoint "$MOUNT" "$RW"
    cp -R "$APP" "$MOUNT/RepoCheck.app"
    ln -s /Applications "$MOUNT/Applications"

    # Kurze Anleitung liegt sichtbar im Image: Installation und erster Start
    # auch dann, wenn macOS die nicht notarisierte App blockiert.
    cp "$ROOT/Resources/Installation.txt" "$MOUNT/Installation.txt"

    cp "$ROOT/Resources/AppIcon.icns" "$MOUNT/.VolumeIcon.icns"
    SetFile -a C "$MOUNT"

    # Das System kann das Image kurz nach dem Kopieren noch beschäftigt halten
    # (Spotlight, Finder). Ein einzelnes Aushängen scheitert dann mit "Resource busy".
    for attempt in 1 2 3 4 5; do
        diskutil eject "$MOUNT" >/dev/null && break
        if [[ "$attempt" == 5 ]]; then
            echo "FEHLER: Das Image ließ sich nicht aushängen: $MOUNT" >&2
            exit 1
        fi
        sleep 2
    done

    rm -f "$DMG"
    diskutil image create from --format UDZO "$RW" "$DMG"
    cleanup_dmg

    # Die Anleitung muss im fertigen Image liegen: Neue Nutzer sehen sie im
    # Finder-Fenster, bevor sie die App starten. Der Trap räumt das Image bei
    # jedem Abbruch wieder weg.
    mkdir -p "$MOUNT"
    if ! diskutil image attach -nobrowse -readOnly -mountPoint "$MOUNT" "$DMG" >/dev/null 2>&1; then
        echo "FEHLER: Das DMG ließ sich nicht prüfen: $DMG" >&2
        exit 1
    fi
    if [[ ! -s "$MOUNT/Installation.txt" ]]; then
        echo "FEHLER: Installation.txt fehlt im DMG oder ist leer: $DMG" >&2
        echo "        Das Image ist unvollständig. Bitte nicht veröffentlichen." >&2
        exit 1
    fi
    echo "==> Installation.txt im DMG geprüft"
    cleanup_dmg
    trap - EXIT

    echo "==> DMG: $DMG"
    shasum -a 256 "$DMG"
fi

if [[ "${1:-}" == "--install" || "${1:-}" == "--open" ]]; then
    DEST="$HOME/Applications"
    mkdir -p "$DEST"
    rm -rf "$DEST/RepoCheck.app"
    cp -R "$APP" "$DEST/RepoCheck.app"
    LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    if [[ -x "$LSREGISTER" ]]; then
        "$LSREGISTER" -f "$DEST/RepoCheck.app" || true
    fi
    pluginkit -a "$DEST/RepoCheck.app/Contents/PlugIns/RepoCheckWidget.appex" 2>/dev/null || true
    echo "==> Installiert: $DEST/RepoCheck.app"

    # Stündliche Prüfung: LaunchAgent startet die App bei der Anmeldung und
    # hält sie am Laufen, auch wenn das Fenster geschlossen wird.
    AGENT_LABEL="com.repocheck.app.agent"
    AGENT_PLIST="$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"
    mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs"
    cat > "$AGENT_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$AGENT_LABEL</string>
	<key>ProgramArguments</key>
	<array>
		<string>$DEST/RepoCheck.app/Contents/MacOS/RepoCheck</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>LimitLoadToSessionType</key>
	<string>Aqua</string>
	<key>StandardOutPath</key>
	<string>$HOME/Library/Logs/RepoCheck.log</string>
	<key>StandardErrorPath</key>
	<string>$HOME/Library/Logs/RepoCheck.log</string>
</dict>
</plist>
PLIST

    if launchctl print "gui/$(id -u)/$AGENT_LABEL" >/dev/null 2>&1; then
        echo "==> LaunchAgent bereits geladen: $AGENT_LABEL"
    elif launchctl bootstrap "gui/$(id -u)" "$AGENT_PLIST" 2>/dev/null; then
        echo "==> LaunchAgent installiert und geladen: $AGENT_PLIST"
    else
        echo "==> WARNUNG: LaunchAgent konnte nicht geladen werden: $AGENT_PLIST"
    fi

    if [[ "${1:-}" == "--open" ]]; then
        open "$DEST/RepoCheck.app"
    fi
fi

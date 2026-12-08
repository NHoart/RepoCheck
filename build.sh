#!/bin/bash
#
# Baut RepoCheck.app inklusive Widget-Extension.
#
#   ./build.sh             nur bauen (build/RepoCheck.app)
#   ./build.sh --install   zusätzlich nach ~/Applications installieren und registrieren
#   ./build.sh --open      bauen, installieren und starten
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

echo "==> Baue App"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$WIDGET/Contents/MacOS"

# shellcheck disable=SC2086
swiftc "${SWIFT_FLAGS[@]}" \
    -o "$APP/Contents/MacOS/RepoCheck" \
    $APP_SOURCES

cp "$ROOT/Resources/Info-App.plist" "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

echo "==> Baue Widget-Extension"
# shellcheck disable=SC2086
swiftc "${SWIFT_FLAGS[@]}" \
    -application-extension \
    -framework WidgetKit \
    -framework SwiftUI \
    -o "$WIDGET/Contents/MacOS/RepoCheckWidget" \
    $WIDGET_SOURCES

cp "$ROOT/Resources/Info-Widget.plist" "$WIDGET/Contents/Info.plist"
printf 'XPC!????' > "$WIDGET/Contents/PkgInfo"

echo "==> Signiere (ad-hoc)"
# macOS registriert Widget-Extensions nur, wenn sie sandboxed sind.
codesign --force --sign - --timestamp=none \
    --entitlements "$ROOT/Resources/RepoCheckWidget.entitlements" \
    "$WIDGET"
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --deep --strict "$APP"

echo "==> Fertig: $APP"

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

#!/bin/bash
#
# Reproduzierbare Checks für die kritischen RepoCheck-Funktionen.
#
#   ./check.sh                    GitHub-API-Check (anonym) + Widget- und Updater-Check
#   ./check.sh cli/cli            API-Check gegen ein anderes öffentliches Repo
#   ./check.sh                    API-Check mit dem Token aus dem Schlüsselbund (falls hinterlegt)
#   GITHUB_TOKEN=… ./check.sh     API-Check mit einem Token aus der Umgebung
#
# Das Token wird nie als Argument übergeben (steht sonst in Prozessliste und
# Shell-Verlauf) und nie ausgegeben.
#
# Der API-Check läuft gegen die echte GitHub-REST-API und vergleicht die
# gemappten Werte mit der rohen JSON-Antwort derselben Endpunkte.
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="$ROOT/build/checks"
mkdir -p "$OUT"

# 0) Kein Token darf im Projekt liegen.
echo "==> Secret-Scan"
"$ROOT/secret-scan.sh"
echo ""

# 1) Token für den API-Check: erst Umgebung, sonst der Eintrag, den die App im
#    Schlüsselbund ablegt. So muss kein Token in ein Skript, eine Datei oder den
#    Shell-Verlauf wandern.
if [[ -z "${GITHUB_TOKEN:-}" ]] && command -v security >/dev/null 2>&1; then
    GITHUB_TOKEN="$(security find-generic-password -s com.repocheck.github -a token -w 2>/dev/null || true)"
fi
export GITHUB_TOKEN="${GITHUB_TOKEN:-}"

TARGET="$(uname -m)-apple-macos14.0"
FLAGS=(-O -swift-version 5 -target "$TARGET" -parse-as-library)

REPO="${1:-github/explore}"

echo "==> Baue API-Check"
# shellcheck disable=SC2086
swiftc "${FLAGS[@]}" \
    "$ROOT"/Sources/Shared/*.swift \
    "$ROOT"/Sources/App/GitHubClient.swift \
    "$ROOT"/Checks/APICheck.swift \
    -o "$OUT/api-check"

echo "==> Baue Widget-Render-Check"
# shellcheck disable=SC2086
swiftc "${FLAGS[@]}" \
    -framework SwiftUI \
    -framework AppKit \
    "$ROOT"/Sources/Shared/*.swift \
    "$ROOT"/Sources/Widget/WidgetViews.swift \
    "$ROOT"/Checks/WidgetRenderCheck.swift \
    -o "$OUT/widget-render-check"

echo "==> Baue Updater-Check"
DMG="$ROOT/build/RepoCheck.dmg"
if [[ ! -f "$DMG" ]] || [[ -n "$(find "$ROOT/Sources" "$ROOT/Resources" -newer "$DMG" -type f -print -quit)" ]]; then
    "$ROOT/build.sh" --dmg
fi
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Resources/Info-App.plist")"
# shellcheck disable=SC2086
swiftc "${FLAGS[@]}" \
    "$ROOT"/Sources/App/UpdateChecker.swift \
    "$ROOT"/Sources/App/UpdateInstaller.swift \
    "$ROOT"/Checks/UpdaterCheck.swift \
    -o "$OUT/updater-check"

echo ""
echo "================ GitHub-API-Check ================"
"$OUT/api-check" "$REPO"

echo ""
echo "================ Widget-Render-Check ================"
"$OUT/widget-render-check"

echo ""
echo "================ Updater-Check ================"
"$OUT/updater-check" "$DMG" "$VERSION"

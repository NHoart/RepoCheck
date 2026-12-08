#!/bin/bash
#
# Sucht im Arbeitsverzeichnis nach GitHub-Tokens und privaten Schlüsseln.
#
#   ./secret-scan.sh
#
# Exit-Code 0 = nichts gefunden, 1 = Fund (Datei und Zeile werden gemeldet).
# Läuft auch als erster Schritt in ./check.sh und sollte vor jedem Push laufen.
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
PATTERNS='gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}|-----BEGIN ([A-Z]+ )?PRIVATE KEY-----'

found=0
while IFS= read -r -d '' file; do
    # build/ enthält kompilierte Artefakte, .git/ die Historie – beides prüft
    # `git log -S` bzw. der Push selbst.
    case "$file" in
        "$ROOT"/build/*|*/.git/*) continue ;;
    esac
    [[ -f "$file" ]] || continue
    if matches=$(grep -nEI "$PATTERNS" "$file" 2>/dev/null); then
        while IFS= read -r line; do
            echo "FEHLER: möglicher Token/Schlüssel in ${file#"$ROOT"/}:$line"
        done <<< "$matches"
        found=1
    fi
done < <(find "$ROOT" -type f -not -path "$ROOT/build/*" -not -path "*/.git/*" -print0)

if [[ $found -ne 0 ]]; then
    echo ""
    echo "ERGEBNIS: FEHLER – Zugangsdaten dürfen nicht im Projekt liegen."
    echo "Token entfernen, widerrufen (https://github.com/settings/tokens) und"
    echo "stattdessen im macOS-Schlüsselbund der App ablegen."
    exit 1
fi

# In einem Git-Repository zusätzlich die Historie prüfen: ein Token, der einmal
# committet und später gelöscht wurde, bleibt sonst unbemerkt öffentlich.
if git -C "$ROOT" rev-parse --git-dir >/dev/null 2>&1; then
    if history=$(git -C "$ROOT" log --all --pretty=format: -p 2>/dev/null \
        | grep -nE "^[+-].*($PATTERNS)"); then
        echo "FEHLER: möglicher Token/Schlüssel in der Git-Historie:"
        while IFS= read -r line; do
            echo "  $line"
        done <<< "$history"
        echo ""
        echo "ERGEBNIS: FEHLER – auch gelöschte Commits bleiben öffentlich. Token"
        echo "widerrufen (https://github.com/settings/tokens) und die Historie"
        echo "bereinigen, bevor das Repository öffentlich wird."
        exit 1
    fi
    echo "Secret-Scan: Historie OK – in keinem Commit ein Token oder Schlüssel."
fi

echo "Secret-Scan: OK – kein Token und kein privater Schlüssel im Arbeitsverzeichnis."

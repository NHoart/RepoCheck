#!/bin/bash
#
# Richtet das Projekt ein: aktiviert den pre-commit-Hook, der Commits mit
# Tokens blockiert. Einmal pro Klon ausführen – danach ist der Schutz aktiv.
#
#   ./setup.sh
#
# Idempotent: mehrfaches Ausführen ist unschädlich.
#
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

if ! git rev-parse --git-dir >/dev/null 2>&1; then
    echo "==> Kein Git-Repository gefunden – initialisiere eines."
    git init -q
fi

chmod +x .githooks/pre-commit
git config --local core.hooksPath .githooks

ACTIVE="$(git config --local core.hooksPath)"
if [[ "$ACTIVE" != ".githooks" ]]; then
    echo "FEHLER: core.hooksPath ist '$ACTIVE' statt '.githooks'." >&2
    exit 1
fi

echo "==> pre-commit-Hook aktiv (core.hooksPath = $ACTIVE)."
echo "    Commits mit GitHub-Token oder privatem Schlüssel werden abgelehnt."
echo "    Prüfung jederzeit: ./secret-scan.sh"

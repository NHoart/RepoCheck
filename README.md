# RepoCheck

Eine native macOS-App, die deine GitHub-Repositories und -Organisationen im Blick behält und
offene Pull Requests anzeigt – mit Widget für den Schreibtisch.

## Funktionen

- **Repositories hinzufügen**: `owner/repo` oder eine komplette GitHub-URL einfügen.
  Öffentliche Repositories funktionieren ohne Login.
- **Organisationen hinzufügen**: alle Repositories der Organisation werden zusammengezählt.
  RepoCheck nutzt dafür denselben Token wie für alle anderen Quellen – auch für private
  Organisationen. Einzelne Repository-Quellen derselben Organisation werden in der App nur
  einmal angezeigt – unter der Organisation. Das Widget zeigt die Repositories einzeln.
- **Sichtbare Repositories**: Die Einstellungen listen alle Repositories auf, die der Token
  lesen darf – eigene, freigegebene und die von Organisationen; verfolgte sind markiert.
- **Stündliche Prüfung**: RepoCheck fragt automatisch im gewählten Intervall (Standard: stündlich),
  beim Start und nach dem Aufwachen des Macs die offenen Pull Requests ab.
- **Startet bei der Anmeldung** über einen LaunchAgent und läuft weiter, auch wenn das Fenster
  geschlossen ist – die stündliche Prüfung braucht kein offenes Fenster.
- **Bereit zum Mergen**: Für jeden Pull Request wird der Merge-Status ermittelt
  (`clean`, `dirty`, `blocked`, `unstable`, `behind`, Entwurf) und als Badge angezeigt.
- **Titel und Autor**: Jede Zeile zeigt PR-Titel, Autor-Avatar, Accountnamen, Repository und Nummer.
- **Benachrichtigung**: macOS-Benachrichtigung bei neuen Pull Requests und sobald ein PR
  bereit zum Mergen ist. Klick auf die Benachrichtigung öffnet den PR auf GitHub.
- **Widget**: Klein, mittel und groß – Gesamtzahl offener PRs, bereite PRs und die Repositories
  mit offenen PRs. Eine Organisation erscheint als ihre einzelnen Repositories, das Repository
  mit den meisten offenen PRs zuerst. Ohne offene PRs bleibt die Liste leer.

## Voraussetzungen

- macOS 14 oder neuer
- Xcode bzw. die Command Line Tools (`swiftc`)

## Bauen und installieren

```bash
./setup.sh            # einmalig: aktiviert den pre-commit-Hook (Token-Schutz)
./build.sh            # baut build/RepoCheck.app (App + Widget-Extension)
./build.sh --install  # zusätzlich nach ~/Applications kopieren, Widget registrieren, Autostart einrichten
./build.sh --open     # bauen, installieren und starten
```

Die App wird ad-hoc signiert. Das reicht lokal für App und Widget; für die Weitergabe an andere
Macs wäre eine Developer-ID-Signatur samt Notarisierung nötig.

## GitHub-Token (optional)

Ohne Token liest RepoCheck öffentliche Repositories über die anonyme GitHub-API
(60 Anfragen/Stunde) und prüft dabei die Merge-Status-Details der 12 zuletzt aktualisierten PRs.
Für private Repositories, Organisationen und höhere Limits:

1. In RepoCheck **Einstellungen** öffnen (⌘, oder das Zahnrad im Fenster) und auf
   **Token erstellen** klicken – der Link öffnet GitHub bereits mit den richtigen Rechten.
2. Benötigte Scopes: `repo` (auch private Repositories) und `read:org` (Organisationen).
3. Token einfügen und **Token speichern**. Der Token liegt im macOS-Schlüsselbund,
   nicht in einer Datei.
4. **Token entfernen** löscht ihn mit Bestätigung wieder aus dem Schlüsselbund; RepoCheck
   liest danach nur noch öffentliche Repositories.

Der Eintrag wird „nur auf diesem Gerät“ (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`)
und ohne iCloud-Synchronisierung angelegt: er wandert weder in die iCloud-Keychain noch in
ein Backup auf einen anderen Mac. RepoCheck schreibt den Token ausschließlich in den
Schlüsselbund – nicht in `state.json`, `seen.json`, den LaunchAgent, ein Log oder die
Kommandozeile – und entfernt token-förmige Zeichenketten aus allen Fehlermeldungen
(`Sources/Shared/SecretRedaction.swift`).

## Stündliche Prüfung / Autostart

`./build.sh --install` legt `~/Library/LaunchAgents/com.repocheck.app.agent.plist` an
und lädt ihn. Der Agent startet RepoCheck bei der Anmeldung; die App bleibt nach dem Schließen
des Fensters aktiv und prüft weiter stündlich.

```bash
launchctl print gui/$(id -u)/com.repocheck.app.agent | head   # Status
launchctl kickstart -k gui/$(id -u)/com.repocheck.app.agent   # neu starten
```

Deaktivieren:

```bash
launchctl bootout gui/$(id -u)/com.repocheck.app.agent
rm ~/Library/LaunchAgents/com.repocheck.app.agent.plist
```

## Checks (reproduzierbar)

```bash
./check.sh                    # Secret-Scan + echter GitHub-Abruf + Widget-Offscreen-Render
./check.sh cli/cli            # anderes öffentliches Repository
./secret-scan.sh              # nur prüfen, ob ein Token im Projekt liegt
GITHUB_TOKEN=… ./check.sh     # Token aus der Umgebung statt aus dem Schlüsselbund
```

- **Secret-Scan** (`secret-scan.sh`): durchsucht das Arbeitsverzeichnis nach GitHub-Tokens
  (`ghp_…`, `github_pat_…`) und privaten Schlüsseln; Exit-Code ≠ 0 bei einem Fund. Läuft
  als erster Schritt in `./check.sh`. Ohne `GITHUB_TOKEN` in der Umgebung liest der
  API-Check den Token direkt aus dem Schlüsselbund – so steht er in keinem Skript und in
  keinem Shell-Verlauf.
- **API-Check** (`Checks/APICheck.swift`): ruft die echte GitHub-REST-API über den
  RepoCheck-Client ab, gibt Titel, Autor, Repo und Merge-Status aus und vergleicht die
  gemappten Werte mit der rohen JSON-Antwort derselben Endpunkte. Exit-Code ≠ 0 bei Abweichung.
  Der erste Durchlauf ohne Token verbraucht ca. 16 der 60 anonymen Anfragen.
- **Widget-Render-Check** (`Checks/WidgetRenderCheck.swift`): rendert die echten
  Widget-Views für klein/mittel/groß mit SwiftUI `ImageRenderer`, schreibt PNGs nach
  `build/widget-render/` und prüft Bildgröße, gezeichnete Pixel, Farbanzahl, grüne/blaue
  Akzente und dass sich die Zahlen im Bild ändern. Dazu prüft er die Repo-Zeilen: eine
  Organisation erscheint als einzelne Repositories, das mit den meisten PRs zuerst, und
  ohne offene PRs bleibt die Liste leer.

## Widget hinzufügen

1. App einmal starten, damit macOS die Widget-Extension registriert.
2. Rechtsklick auf den Schreibtisch → **Widgets bearbeiten** → **RepoCheck** auswählen.
3. Größe wählen und platzieren.

Das Widget listet die Repositories mit offenen Pull Requests, das Repository mit den meisten
zuerst. Eine Organisation wird in ihre Repositories aufgeteilt. Ohne offene Pull Requests
bleibt die Liste leer.

Die Extension ist sandboxed (macOS registriert Widgets sonst gar nicht) und liest den
gemeinsamen Stand über eine Lese-Ausnahme aus `~/Library/Application Support/RepoCheck/`.
Das Widget aktualisiert sich, wenn die App neue Daten holt, und zusätzlich alle 30 Minuten.

## Wo die Daten liegen

| Datei | Inhalt |
| --- | --- |
| `~/Library/Application Support/RepoCheck/state.json` | Quellen, PR-Liste, Zählerstände (App und Widget) |
| `~/Library/Application Support/RepoCheck/seen.json` | Bereits gemeldete PRs (für Benachrichtigungen) |
| `~/Library/Logs/RepoCheck.log` | Ausgabe des LaunchAgent |
| macOS-Schlüsselbund | GitHub-Token |

Der Token wird nie in eine Datei geschrieben. `.gitignore` schließt zusätzlich `.env`,
`dev.vars`, `*.token`, Schlüsseldateien, Logs und den lokalen Status aus, damit nichts
davon versehentlich in ein Repository gelangt. Vor dem Veröffentlichen: `./secret-scan.sh`
und – falls der Token doch einmal irgendwo auftauchte – sofort widerrufen unter
<https://github.com/settings/tokens>.

## Veröffentlichen auf GitHub

Im Repository liegt kein Token: er wird ausschließlich im Schlüsselbund des jeweiligen Macs
abgelegt und zur Laufzeit gelesen. Wer das Projekt klont, bringt seinen eigenen Token mit –
der des Autors steht nicht im Code, nicht in `build/` und nicht in der Historie. Auch die
fertige `.app` enthält keinen Token, weil sie ihn erst beim Start aus dem Schlüsselbund liest.

Vor dem ersten Push und vor jeder Veröffentlichung:

```bash
./setup.sh          # aktiviert den pre-commit-Hook (core.hooksPath = .githooks)
./secret-scan.sh    # Arbeitsverzeichnis + komplette Git-Historie
```

`./setup.sh` ist idempotent und wird zusätzlich bei jedem `./build.sh` erneut
ausgeführt – der Hook kann also auch nach einem frischen Klon nicht vergessen werden.

Zusätzlich:

- `.github/workflows/secret-scan.yml` prüft jeden Push und Pull Request automatisch.
- Auf GitHub unter **Settings → Code security** „Secret scanning“ und „Push protection“
  aktivieren – GitHub weist bekannte Token-Formate dann schon beim Push ab.
- Empfohlen: fein granulierten Token mit Leserechten (`Contents: Read`,
  `Pull requests: Read`) und nur für die benötigten Repositories anlegen – dann ist selbst
  ein abgelesener Token weitgehend harmlos.
- Ist ein Token je in einem Commit, Issue oder einer Datei aufgetaucht: **widerrufen**
  (<https://github.com/settings/tokens>). Löschen genügt nicht, die Historie bleibt öffentlich.

## Grenzen

- Merge-Status wird pro Durchlauf für bis zu 120 Pull Requests (ohne Token: 12) einzeln
  abgefragt, weil GitHub `mergeable` nur pro PR liefert. Darüber hinaus bleibt der Status „unklar“.
- Wiederholte anonyme Abrufe sind auf 60 Anfragen/Stunde begrenzt; ein Token erhöht das Limit.
- Organisationen werden bis zu 500 Repositories tief gelesen; Repositories ohne offene
  Issues/PRs werden übersprungen.
- Die Liste der sichtbaren Repositories in den Einstellungen liest bis zu 1.000 Einträge.
- Benachrichtigungen erscheinen nur, wenn macOS die Berechtigung erteilt hat
  (Systemeinstellungen → Mitteilungen → RepoCheck).
- Das Platzieren des Widgets auf dem Schreibtisch und die Anzeige der Benachrichtigung
  sind GUI-Schritte und nicht automatisiert prüfbar.

## Projektstruktur

```
Sources/Shared/   Datenmodell und gemeinsamer JSON-Store (App + Widget)
Sources/App/      SwiftUI-App, GitHub-Client, Keychain, Benachrichtigungen
Sources/Widget/   WidgetKit-Extension und renderbare Widget-Views
Checks/           API-Check und Widget-Offscreen-Render
Resources/        Info.plists und Entitlements
setup.sh          Einrichtung: pre-commit-Hook aktivieren (einmalig)
build.sh          Bundle-Bau, Signierung, Installation, LaunchAgent
check.sh          reproduzierbare Prüfungen
secret-scan.sh    Suche nach Tokens/Schlüsseln in Dateien und Git-Historie
.githooks/        pre-commit-Hook gegen Commits mit Token
.github/          CI-Workflow für den Secret-Scan
```

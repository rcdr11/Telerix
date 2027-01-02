# Entwicklung

[← zurück zur README](../README.md)

## Aufbau

```text
Anrufer ──SIP──> Asterisk (PJSIP, Kontext sip-in, Extension 200)
                   ├─ Playback: Begrüßungsansage (eigene oder mitgelieferte)
                   └─ MusicOnHold "stream": telerix-stream ─> mpg123 ─> Icecast-Stream

Browser ──HTTP (127.0.0.1:8080)──> nginx ──> PHP-FPM (Benutzer telerix)
                                              ├─ schreibt Konfiguration nach /var/lib/telerix
                                              └─ steuert Asterisk per "asterisk -rx" (Control-Socket)
```

| Pfad | Inhalt |
| --- | --- |
| `telerix/public/` | Webroot: die direkt aufrufbaren Seiten, CSS, JavaScript |
| `telerix/lib/` | Login, Session, CSRF, Asterisk-Steuerung, SIP, Stream, Einstellungen, Uploads, Sicherung, Layout (nicht per URL erreichbar) |
| `telerix/bin/` | Hilfsskripte für den Containerstart (Admin-Zugang, erzeugte Asterisk-Dateien, Adressprüfung) |
| `asterisk/` | Asterisk-Konfiguration und `stream.sh` |
| `ansagen/` | mitgelieferte Begrüßungsansage |
| `docker/` | nginx-, PHP-FPM- und supervisord-Konfiguration, Entrypoint |
| `tests/` | automatische Tests gegen den laufenden Container |

Im Container laufen unter supervisord: Asterisk (als `asterisk`), PHP-FPM (als `telerix`) und nginx
(Worker als `nginx`).

## Versionen und Build

- Basis-Image per Tag und Prüfsumme im `Dockerfile` festgelegt. Neue Korrekturversionen (z. B. 3.25.1 → 3.25.2)
  schlägt Dependabot als Pull Request vor (`.github/dependabot.yml`), ein neuer Zweig wie 3.26 bleibt Handarbeit.
- **Etwa alle sechs Monate auf den neuen Alpine-Zweig umstellen.** Alpine pflegt den Bereich `main` (Asterisk, nginx)
  rund zwei Jahre, bei 3.25 bis November 2028. PHP, sox und mbuffer kommen aber aus `community`, und dort gibt es
  Updates nur etwa bis zum nächsten Zweig, bei 3.25 bis Mai 2027. Termine: <https://alpinelinux.org/releases/>
- Pakete sind nur auf ihre **Versionsreihe** festgelegt, z. B. `nginx~1.30` (jede 1.30.x) und `asterisk~22`
  (LTS-Reihe, Sicherheitsupdates bis voraussichtlich 2029). Für PHP gilt eine **Mindestversion**, `php84>=8.4.29`,
  weil ältere Versionen bekannte Sicherheitslücken enthalten (u. a. CVE-2026-109618 und CVE-2026-109619).
- **Warum nicht exakt?** Alpine hält in einem Release-Zweig nur die neueste Version eines Pakets vor. Bis
  0.05-mod waren die Versionen exakt festgelegt; jedes Paket-Update bei Alpine machte Telerix dann unbaubar, bis das
  Dockerfile angepasst und ein Release erstellt war (so geschehen mit nginx `1.30.4-r1` → `1.30.6-r0`). Jetzt
  kommen Korrektur- und Sicherheitsupdates beim nächsten Neubau ohne Cache automatisch mit: bei jedem Update mit
  `./update.sh`, von Hand mit `docker compose build --no-cache && docker compose up -d`. Mit `--build` allein
  verwendet Docker die Pakete vom letzten Bau weiter. Das gilt auch für die Grundpakete des Basis-Images
  (`apk upgrade` im Dockerfile). Größere Sprünge, etwa Asterisk 23 oder PHP 8.5, gibt es nur durch eine Änderung im
  Dockerfile.
- Welche Versionen gerade aktuell sind, zeigt:
  `docker run --rm alpine:3.25 sh -c "apk update -q && apk policy asterisk php84 nginx"`

## Monatliche Prüfung auf GitHub

`.github/workflows/build.yml` baut das Image am 1. jedes Monats ohne Cache, startet es und lässt
`tests/smoke-test.sh` laufen. Schlägt das fehl, schickt GitHub eine Mail an die Person, die den Workflow zuletzt
geändert hat, und das Protokoll steht unter *Actions*. So fällt ein Problem mit den Alpine-Paketen auf, bevor ein
Update oder eine Neuinstallation bei Nutzern scheitert.

- Geplante Läufe prüfen immer den Standard-Branch (`modernisierung`). Die Datei muss dort liegen, damit sie läuft.
- Von Hand starten: *Actions → Build und Rauchtest → Run workflow*, dabei lässt sich auch ein anderer Branch wählen.
- Ohne Aktivität im Repository schaltet GitHub geplante Läufe nach 60 Tagen ab und kündigt das vorher per Mail an.
  Dann unter *Actions* wieder einschalten.

## Sicherheitsprüfung auf GitHub

`.github/workflows/sicherheit.yml` läuft bei jeder Änderung am Standard-Branch, bei Pull Requests und jeden Montag:

- **Semgrep** durchsucht den eigenen Code (vor allem PHP) nach unsicheren Mustern.
- **Trivy** baut das Image und gleicht die installierten Alpine-Pakete mit den bekannten Sicherheitslücken ab.

Funde stehen unter *Security → Code scanning*, sichtbar nur mit Schreibrecht. Fehlalarme dort mit Begründung
schließen (*Dismiss alert*), dann tauchen sie nicht wieder auf. Der Lauf schlägt fehl, wenn ein Paket eine schwere
Lücke hat, für die es schon eine Korrektur gibt. Semgrep-Funde allein lassen ihn nicht fehlschlagen.

## Tests

Bei laufendem Container, im Telerix-Ordner:

```sh
tests/smoke-test.sh    # Login, CSRF, Uploads, Stream, SIP, Ton- und Codec-Einstellungen, Ansage, Sicherung, Neustart, Dateirechte
                       # (startet Telerix einmal neu)
tests/proxy-test.sh    # Betrieb hinter einem Reverse-Proxy (startet Telerix mehrmals neu)
tests/https-test.sh    # mitgelieferter HTTPS-Proxy: Umleitung, Cookie, Adresse des Besuchers, Neustarts
                       # (braucht die Ports 80 und 443, startet Telerix mehrmals neu)
tests/sip-test.sh      # nachgebildeter SIP-Anbieter: Ansage (16/8 kHz), Anrufe, Codec-Wahl, Abmeldung, Tonpegel,
                       # Begrenzer, Präsenz, Eingangspegel, Aussetzer, Umrechnung in Asterisk
tests/ui-test.sh       # Browser (Playwright): Schieberegler, Hauptschalter, Hörprobe mit Ladebalken und Pegeln,
                       # Aktualisierung der Startseite
tests/stream-test.sh   # Wächter der Wartemusik: Server sendet nicht mehr, hält die Verbindung offen; kein Stream;
                       # digitale Stille; Anzeige auf der Startseite (etwa 5 min)
tests/log-test.sh      # Log-Rotation, keine messages.log, Zusammenfassung der SIP-Scanner, Healthcheck nicht im
                       # nginx-Log, Aufräumen beim Start (startet Telerix einmal neu)
tests/update-dienst-test.sh  # Update-Knopf mit nachgebildetem Repository: Update, Baufehler, defekte Version,
                       # Images eigener Dienste (baut Telerix mehrmals neu, nur auf einer Testinstallation)
```

**Achtung:** `smoke-test.sh`, `sip-test.sh`, `ui-test.sh` und `stream-test.sh` überschreiben Stream-Adresse, SIP-Daten, Ansage und Nummernliste
mit Testwerten.
Vorher eine Sicherung herunterladen oder auf einer Testinstallation laufen lassen.

## Neue Version veröffentlichen

1. Änderungen committen.
2. `TELERIX_VERSION` in `telerix/lib/bootstrap.php` und `user_agent` in `asterisk/pjsip.conf` erhöhen
   (z. B. auf `0.06-mod`), ebenso die Versionsangabe oben in der README.
3. Neu bauen (`docker compose up -d --build`) und die Tests laufen lassen.
4. Pushen und Tag setzen. Tags beginnen immer mit `v`:

   ```sh
   git push
   git tag -a v0.06-mod -m "Telerix 0.06-mod"
   git push origin v0.06-mod
   ```

5. Release erstellen. Der Text erscheint im Webinterface als Änderungsliste:
   - im Browser: Repository → *Releases* → *Draft a new release* → Tag wählen → *Publish release*
   - oder: `gh release create v0.06-mod --title "Telerix 0.06-mod" --notes "…"`

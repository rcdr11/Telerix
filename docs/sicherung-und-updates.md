# Sicherung und Updates

[← zurück zur README](../README.md)

## Sicherung im Webinterface

Auf der Seite **Sicherung**, jeweils mit dem aktuellen Admin-Passwort:

- **Herunterladen:** Admin-Zugang, SIP-Zugang, Stream-Adresse, Nummernliste, die eigene Ansage und die
  Einstellungen aus dem Webinterface (Ton samt Klangprofil, Hochpass, Präsenz, Eingangspegel und Codec, Ansage
  an/aus, öffentliche Adresse, Testtelefon, Icecast-Status) werden als eine
  Datei `telerix-backup-….tlxbak` gespeichert. Sie ist mit einem selbst gewählten Backup-Passwort (mindestens
  10 Zeichen) verschlüsselt. **Ohne dieses Passwort lässt sich die Sicherung nicht wieder einspielen.**
- **Einspielen:** ersetzt die komplette Konfiguration, auch den Admin-Zugang. Danach gelten Benutzername und
  Passwort aus der Sicherung. Manipulierte oder fremde Dateien werden abgewiesen.

Die Ansage steht ab 0.06-mod als Quelle in der Sicherung (Mono, 16 kHz, sonst unbearbeitet); beim Einspielen
erzeugt Telerix daraus die Fassungen für HD und Telefonqualität neu. Eine Sicherung kann deshalb bis 32 MB groß
werden. Nicht enthalten sind die hochgeladene Originaldatei (MP3 usw.), die Login-Sperren und
die Dateien `.env`, `docker-compose.override.yml` und `secrets/admin_password.txt` im Telerix-Ordner. Diese bei
Bedarf selbst sichern. Ist eine Einstellung über `.env` festgelegt, enthält die Sicherung den im Webinterface
gespeicherten Wert.

Sicherungen aus 0.05-mod lassen sich weiter einspielen. Sie enthalten noch keine Einstellungen, die aktuellen
bleiben dann unverändert. Sicherungen aus 0.06-mod lassen sich in 0.05-mod nicht einspielen.

## Sicherung des ganzen Datenvolumes

`update.sh` sichert das Volume vor jedem Update automatisch nach `backups/`. Von Hand:

```sh
docker run --rm -v telerix_telerix-data:/data -v "$PWD":/backup alpine:3.25 \
  tar czf /backup/telerix-daten.tgz -C /data .
```

Diese Archive sind **nicht verschlüsselt** und enthalten das SIP-Passwort im Klartext.

## Updates

Die Seite **Updates** zeigt, ob es auf GitHub eine neue Version gibt, und listet die Änderungen auf. Aktualisiert
wird im Telerix-Ordner mit:

```sh
./update.sh
```

Das Skript zeigt die Änderungen, fragt nach und dann:

1. sichert es das Datenvolume nach `backups/`,
2. holt es die neue Version,
3. baut es Telerix neu. Klappt das nicht, bleibt alles beim Alten.
4. lädt es die aktuellen Images des HTTPS-Proxys (falls eingeschaltet) und eigener Dienste aus
   `docker-compose.override.yml`.
   Klappt das nicht, gibt es eine Warnung und der Dienst läuft mit dem bisherigen Image weiter.
5. startet es Telerix neu und dazu die Dienste mit neuem Image. Laufende Anrufe werden dabei getrennt.

Mit `./update.sh -y` läuft es ohne Rückfrage.

Gibt es keine neue Version von Telerix, endet das Skript gleich am Anfang. **Den HTTPS-Proxy zwischendurch
aktualisieren**, am besten einmal im Monat, weil er aus dem Internet erreichbar ist (Telerix läuft weiter):

```sh
docker compose pull https-proxy
docker compose up -d --no-deps https-proxy
```

Bei einem eigenen Proxy dessen Dienstnamen einsetzen. Das bringt dort nur dann etwas, wenn das Image mit einer Versionsreihe eingetragen ist (z. B. `nginx:1.30-alpine`) und nicht
mit einer festen Version oder Prüfsumme.

### Update-Knopf im Webinterface

Auf einem Linux-Server mit systemd lässt sich auf der Seite **Updates** ein Knopf einschalten, einmalig im
Telerix-Ordner:

```sh
sudo ./update-dienst.sh einrichten
```

Bei einer neuen Version erscheint dort dann **Jetzt aktualisieren**. Das Update beginnt, sobald niemand mehr anruft
(höchstens 3 Stunden Wartezeit), und läuft wie `./update.sh`. Bis dahin lässt es sich zurücknehmen. Startet die neue
Version nicht richtig, kehrt Telerix zur vorherigen zurück. Aktualisiert werden nur Telerix, der HTTPS-Proxy und eigene Dienste im selben Compose-Projekt, nicht der
Server.

- Protokoll des letzten Updates: `./update-dienst.sh status`
- Knopf abschalten: `sudo ./update-dienst.sh entfernen`

**Wie ist das abgesichert?** Damit sich Telerix selbst ersetzen könnte, bräuchte der Container Zugriff auf Docker.
Das entspricht Administratorrechten auf dem ganzen Rechner. Deshalb hinterlegt das Webinterface nur den *Wunsch* nach
einem Update. Ein Dienst außerhalb des Containers bemerkt ihn und startet `update.sh`. Er wertet nur aus, *ob* ein
Update gewünscht ist. Wer in das Webinterface eindringt, könnte also höchstens ein Update auf die neueste
veröffentlichte Version auslösen. Der Telerix-Ordner sollte root gehören, weil der Dienst als root läuft.

**Hinweise:**

- `update.sh` bricht ab, wenn Dateien im Repository verändert wurden (z. B. `docker-compose.yml`). Eigene
  Einstellungen deshalb in `.env` bzw. `docker-compose.override.yml`, siehe [Konfiguration](konfiguration.md).
- Die Update-Prüfung braucht `TELERIX_UPDATE_REPO` in `.env`. `install.sh` setzt das automatisch.
- Neue Versionen erscheinen erst, wenn im Repository ein Release veröffentlicht wurde, siehe
  [Entwicklung](entwicklung.md#neue-version-veröffentlichen).

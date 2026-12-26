#!/usr/bin/env bash
# Update-Knopf im Webinterface: führt gewünschte Updates auf dem Rechner aus.
#
#   sudo ./update-dienst.sh einrichten   Knopf einschalten (Linux mit systemd)
#   sudo ./update-dienst.sh entfernen    Knopf wieder abschalten
#   ./update-dienst.sh status            Zustand und Protokoll des letzten Updates
#   ./update-dienst.sh lauf              (von systemd aufgerufen)
#
# Ablauf: Das Webinterface legt im Datenvolume die Datei state/update-wunsch
# an. systemd bemerkt sie und startet "lauf": warten, bis niemand mehr
# anruft, dann ./update.sh -y. Startet die neue Version nicht richtig, wird
# die vorherige wiederhergestellt.
#
# Sicherheit: Der Container bekommt keinen Zugriff auf Docker. Aus dem
# Volume wird nur gelesen, OB die Datei existiert, nie ihr Inhalt. Alle
# Zugriffe auf das Volume laufen im Container als Benutzer "telerix", damit
# ein dort angelegter symbolischer Link nichts auf dem Rechner erreicht.

set -uo pipefail
cd "$(dirname "$0")" || exit 1
DIR="$(pwd)"
UNIT=telerix-update
LOG="$DIR/update-dienst.log"
STATE=/var/lib/telerix/state
# So lange auf das Ende der Anrufe warten
WARTEN_SEKUNDEN="${TELERIX_UPDATE_WARTEN:-10800}"

die() { echo "Fehler: $*" >&2; exit 1; }

container() { docker compose ps -q telerix 2>/dev/null | head -n 1; }
# Befehl im Container ohne Root-Rechte ausführen
im_container() { docker exec -i -u telerix "$(container)" sh -c "$1"; }

version() { git describe --tags --always 2>/dev/null | tr -cd 'A-Za-z0-9._-' | cut -c 1-60; }

# melden STATUS [VON] [NACH]
melden() {
   printf '{"status":"%s","zeit":%s,"von":"%s","nach":"%s"}\n' "$1" "$(date +%s)" "${2:-}" "${3:-}" \
      | im_container "umask 077; cat > $STATE/.tmp-update-stand && mv $STATE/.tmp-update-stand $STATE/update-stand" \
      || echo "Rückmeldung an das Webinterface nicht möglich: $1"
}

gewuenscht() { im_container "test -f $STATE/update-wunsch" 2>/dev/null; }

gesund() {
   local i
   for ((i = 0; i < ${1:-40}; i++)); do
      [ "$(docker inspect -f '{{.State.Health.Status}}' "$(container)" 2>/dev/null)" = healthy ] && return 0
      sleep 3
   done
   return 1
}

lauf() {
   if ! gewuenscht; then
      # Kein Wunsch oder Container gerade nicht erreichbar. Kurz warten,
      # sonst startet systemd sofort wieder.
      sleep 20
      exit 0
   fi

   : > "$LOG"
   exec >> "$LOG" 2>&1
   echo "$(date '+%F %T') Update angefordert"

   # Warten, bis niemand mehr anruft; der Wunsch lässt sich so lange zurücknehmen
   local ende=$((SECONDS + WARTEN_SEKUNDEN)) kanaele gemeldet=0
   while :; do
      if ! gewuenscht; then
         echo "Zurückgenommen"
         melden zurueckgenommen
         exit 0
      fi
      kanaele="$(docker exec "$(container)" asterisk -rx 'core show channels count' 2>/dev/null | awk '/active channel/{print $1}')"
      # Läuft Asterisk nicht, kann auch niemand anrufen
      [ "${kanaele:-0}" = 0 ] && break
      [ "$gemeldet" = 1 ] || { melden wartet; gemeldet=1; }
      if [ "$SECONDS" -ge "$ende" ]; then
         echo "Nicht ausgeführt: Es liefen die ganze Zeit Anrufe"
         im_container "rm -f $STATE/update-wunsch"
         melden abgelaufen
         exit 0
      fi
      sleep 15
   done

   # Ohne das Löschen würde systemd das Update immer wieder starten
   im_container "rm -f $STATE/update-wunsch" || { echo "Wunsch lässt sich nicht löschen"; sleep 60; exit 1; }

   local von nach vorher
   von="$(version)"
   vorher="$(git rev-parse HEAD)" || { melden fehler "$von"; exit 1; }
   melden laeuft "$von"
   docker tag telerix:local telerix:vorher || { melden fehler "$von"; exit 1; }

   if ./update.sh -y; then
      nach="$(version)"
      if [ "$(git rev-parse HEAD)" = "$vorher" ]; then
         melden aktuell "$von" "$nach"
      else
         melden fertig "$von" "$nach"
      fi
      echo "$(date '+%F %T') Fertig: $von -> $nach"
      exit 0
   fi

   nach="$(version)"
   if [ "$(git rev-parse HEAD)" = "$vorher" ]; then
      # Vor dem Neustart gescheitert (Sicherung, Download, Bau): läuft weiter
      melden fehler "$von"
      echo "$(date '+%F %T') Fehlgeschlagen, die bisherige Version läuft weiter"
      exit 1
   fi

   echo "$(date '+%F %T') $nach startet nicht richtig, zurück zu $von"
   git reset --quiet --hard "$vorher" \
      && docker tag telerix:vorher telerix:local \
      && docker compose up -d --no-build telerix
   if gesund 60; then
      melden zurueck "$von" "$nach"
      echo "$(date '+%F %T') $von läuft wieder"
   else
      melden fehler "$von" "$nach"
      echo "$(date '+%F %T') Auch $von startet nicht, bitte nachsehen: docker compose logs --tail 100"
   fi
   exit 1
}

einrichten() {
   [ "$(id -u)" = 0 ] || die "Bitte mit sudo bzw. als root ausführen."
   command -v systemctl >/dev/null && [ -d /run/systemd/system ] || die "Dafür wird Linux mit systemd gebraucht."
   [ -n "$(container)" ] || die "Telerix läuft nicht. Erst ./install.sh oder docker compose up -d ausführen."
   case "$DIR" in *[!A-Za-z0-9/._-]*) die "Der Ordnername enthält Sonderzeichen oder Leerzeichen: $DIR" ;; esac
   # Der Dienst läuft als root: Niemand sonst darf seine Skripte ändern können
   local f
   for f in "$DIR" "$DIR/update-dienst.sh" "$DIR/update.sh"; do
      [ "$(stat -c %u "$f")" = 0 ] || echo "Hinweis: $f gehört nicht root. Wer die Datei ändern kann, kann darüber Befehle als root ausführen."
   done
   local volume
   volume="$(docker inspect -f '{{range .Mounts}}{{if eq .Destination "/var/lib/telerix"}}{{.Source}}{{end}}{{end}}' "$(container)")"
   [ -d "$volume/state" ] || die "Datenvolume nicht gefunden."

   cat > "/etc/systemd/system/$UNIT.service" <<U
[Unit]
Description=Telerix: Update ueber den Knopf im Webinterface
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
WorkingDirectory=$DIR
ExecStart=$DIR/update-dienst.sh lauf
TimeoutStartSec=5h
U
   cat > "/etc/systemd/system/$UNIT.path" <<U
[Unit]
Description=Telerix: wartet auf den Update-Knopf im Webinterface

[Path]
PathExists=$volume/state/update-wunsch

[Install]
WantedBy=multi-user.target
U
   im_container "rm -f $STATE/update-wunsch; umask 077; : > $STATE/update-dienst" || die "Keine Schreibrechte im Datenvolume."
   systemctl daemon-reload
   systemctl enable --now "$UNIT.path" || die "Dienst lässt sich nicht starten."
   echo "Der Update-Knopf ist eingeschaltet. Er erscheint auf der Seite Updates, sobald es eine neue Version gibt."
}

entfernen() {
   [ "$(id -u)" = 0 ] || die "Bitte mit sudo bzw. als root ausführen."
   systemctl disable --now "$UNIT.path" 2>/dev/null
   rm -f "/etc/systemd/system/$UNIT.path" "/etc/systemd/system/$UNIT.service"
   systemctl daemon-reload
   im_container "rm -f $STATE/update-dienst $STATE/update-wunsch $STATE/update-stand"
   echo "Der Update-Knopf ist abgeschaltet."
}

status() {
   echo "Installiert: $(version)"
   echo "Dienst:      $(systemctl is-active "$UNIT.path" 2>/dev/null || true)"
   if [ -s "$LOG" ]; then echo; echo "Letztes Update über den Knopf:"; tail -n 40 "$LOG"; fi
}

case "${1:-}" in
   einrichten|entfernen|status|lauf) "$1" ;;
   *) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac

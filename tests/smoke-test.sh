#!/bin/bash
# Rauchtest für das laufende Telerix-Webinterface.
#
# Aufruf (Container muss laufen, Passwort aus secrets/admin_password.txt):
#   tests/smoke-test.sh [http://127.0.0.1:8080] [admin]
#
# Benötigt: bash, curl, docker (compose) – prüft Login, CSRF, Uploads,
# Stream- und SIP-Konfiguration sowie die Asterisk-Anbindung.
# ACHTUNG: Setzt Stream-Adresse und SIP-Daten auf Testwerte.

set -u
BASE="${1:-http://127.0.0.1:8080}"
USER="${2:-admin}"
cd "$(dirname "$0")/.." || exit 1
PASS="$(tr -d '\r\n' < secrets/admin_password.txt)"
DC="docker compose"
# Unter Git-Bash (Windows) keine Pfadumwandlung für docker-Argumente
export MSYS_NO_PATHCONV=1

TMP="$(mktemp -d)"
# Natives curl unter Windows braucht Windows-Pfade
command -v cygpath >/dev/null && TMP="$(cygpath -m "$TMP")"
trap 'rm -rf "$TMP"' EXIT
JAR="$TMP/cookies"
fails=0

ok()   { echo "  OK   $*"; }
bad()  { echo "  FAIL $*"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else bad "$1"; fi; }

# HTTP-Status einer Anfrage
status() { curl -s -o /dev/null -w '%{http_code}' -b "$JAR" -c "$JAR" "$@"; }
# Seite laden und CSRF-Token daraus lesen
token() { curl -s -b "$JAR" -c "$JAR" "$BASE/$1" | grep -o 'name="csrf" value="[0-9a-f]*"' | head -1 | sed 's/.*value="//;s/"//'; }
page() { curl -s -b "$JAR" -c "$JAR" "$BASE/$1"; }
in_container() { $DC exec -T telerix sh -c "$1"; }

# Login-Drosselung zurücksetzen, damit der Test wiederholbar ist
in_container 'rm -f /var/lib/telerix/state/login_attempts.json'

echo "== Zugriffsschutz"
check "Login-Seite erreichbar" '[ "$(status "$BASE/")" = 200 ]'
check "start.php ohne Login leitet um (303)" '[ "$(status "$BASE/start.php")" = 303 ]'
check "lib/ nicht erreichbar" '[ "$(status "$BASE/lib/auth.php")" = 404 ]'
check "../lib nicht erreichbar" '[ "$(status --path-as-is "$BASE/../lib/auth.php")" = 404 ] || [ "$(status --path-as-is "$BASE/../lib/auth.php")" = 400 ]'
check "Datenverzeichnis nicht erreichbar" '[ "$(status "$BASE/uploads/")" = 404 ]'
check "alte reboot.php entfernt" '[ "$(status "$BASE/reboot.php")" = 404 ]'
check "alte upload.php entfernt" '[ "$(status "$BASE/upload.php")" = 404 ]'
hdr="$(curl -sI "$BASE/")"
check "CSP-Header gesetzt" 'grep -qi "^content-security-policy: default-src" <<<"$hdr"'
check "X-Frame-Options gesetzt" 'grep -qi "^x-frame-options: DENY" <<<"$hdr"'

echo "== Login"
check "Login ohne CSRF-Token abgelehnt (403)" '[ "$(status -d "tuser=$USER&tpass=x" "$BASE/login.php")" = 403 ]'
t="$(token index.php)"
check "Login per GET abgelehnt (405)" '[ "$(status "$BASE/login.php")" = 405 ]'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" --data-urlencode "tuser=$USER" --data-urlencode "tpass=falsch" "$BASE/login.php"
check "Falsches Passwort wird gemeldet" 'page index.php | grep -q "Benutzername oder Passwort falsch"'
sid_before="$(grep TELERIXSID "$JAR" | awk '{print $7}')"
t="$(token index.php)"
login_hdr="$(curl -s -D - -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" --data-urlencode "tuser=$USER" --data-urlencode "tpass=$PASS" "$BASE/login.php")"
check "Login erfolgreich (303 auf start.php)" 'grep -qi "^location: start.php" <<<"$login_hdr"'
check "Session-Cookie HttpOnly + SameSite=Strict" 'grep -i "^set-cookie: TELERIXSID" <<<"$login_hdr" | grep -qi "httponly" && grep -i "^set-cookie: TELERIXSID" <<<"$login_hdr" | grep -qi "samesite=strict"'
sid_after="$(grep TELERIXSID "$JAR" | awk '{print $7}')"
check "Session-ID nach Login erneuert" '[ -n "$sid_after" ] && [ "$sid_before" != "$sid_after" ]'
check "Startseite zeigt laufenden Asterisk" 'page start.php | grep -q "Asterisk: l&auml;uft"'
check "Startseite wird regelmäßig neu geladen (data-refresh)" 'page start.php | grep -q "data-refresh=\"start_status.php\""'
check "Aktualisierung liefert Anrufer-Bereich" 'page start_status.php | grep -q "Aktuelle Zuh&ouml;rer"'

echo "== CSRF bei Aktionen"
check "Auflegen per GET abgelehnt (405)" '[ "$(status "$BASE/hangup_all.php")" = 405 ]'
check "Auflegen ohne Token abgelehnt (403)" '[ "$(status -X POST "$BASE/hangup_all.php")" = 403 ]'
t="$(token start.php)"
check "Auflegen mit Token (303)" '[ "$(status --data-urlencode "csrf=$t" "$BASE/hangup_all.php")" = 303 ]'

echo "== Stream-Adresse"
t="$(token configuration.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" --data-urlencode 'inetstream=x;$(id)' "$BASE/set_stream.php"
check "Ungültige Adresse abgelehnt" 'page configuration.php | grep -q "Ungültige Stream-Adresse"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" --data-urlencode 'inetstream=127.0.0.1:8099/test.mp3' "$BASE/set_stream.php"
check "Adresse gespeichert (http:// ergänzt)" '[ "$(in_container "cat /var/lib/telerix/asterisk/stream.url")" = "http://127.0.0.1:8099/test.mp3" ]'
check "Qualität des Streams: nicht erreichbar wird gemeldet" 'page configuration.php | grep -q "Qualit&auml;t des Streams: <b>Stream nicht abrufbar oder kein MP3.</b>"'

echo "== Icecast-Status"
in_container 'rm -f /var/lib/telerix/state/icecast_status.json'
check "Server nicht erreichbar: Grund auf der Startseite" 'page start.php | grep -q "Icecast-Status nicht abrufbar: Server nicht erreichbar"'
t="$(token configuration.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" --data-urlencode 'icecast_status_url=ftp://radio.example.org' -d icecast_panel=1 "$BASE/set_icecast.php"
check "Ungültige Statusadresse abgelehnt" 'page configuration.php | grep -q "Icecast-Statusadresse: http:// oder https://"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" --data-urlencode 'icecast_status_url=radio.example.org:8000/' -d icecast_panel=1 "$BASE/set_icecast.php"
check "Statusadresse vereinheitlicht" 'page configuration.php | grep -q "value=\"http://radio.example.org:8000/status-json.xsl\""'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d icecast_status_url= "$BASE/set_icecast.php"
check "Ohne Häkchen ausgeblendet" '! page start.php | grep -q "Internetradiostreams"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d icecast_status_url= -d icecast_panel=1 "$BASE/set_icecast.php"
check "Wieder eingeblendet" 'page start.php | grep -q "Internetradiostreams"'
check "Ausblenden ohne Token abgelehnt (403)" '[ "$(status -d action=hide "$BASE/set_icecast.php")" = 403 ]'

echo "== SIP (PJSIP)"
t="$(token configuration.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" --data-urlencode 'sip_id=4711 e0' --data-urlencode 'sip_pw=x' --data-urlencode 'sip_reg=192.0.2.10' "$BASE/set_sipconfig.php"
check "Ungültige SIP-ID abgelehnt" 'page configuration.php | grep -q "SIP-ID: erlaubt"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" --data-urlencode 'sip_id=4711000e0' --data-urlencode 'sip_pw=Geheim;123' --data-urlencode 'sip_reg=192.0.2.10' "$BASE/set_sipconfig.php"
check "SIP-Daten gespeichert und geladen" 'page configuration.php | grep -q "SIP-Konfiguration gespeichert und geladen"'
check "Passwort wird nicht ins Formular zurückgegeben" '! page configuration.php | grep -q "Geheim"'
check "Registrierung in Asterisk vorhanden" 'in_container "asterisk -rx \"pjsip show registrations\"" | grep -q "telerix-trunk-reg/sip:192.0.2.10"'
check "Endpunkt in Asterisk vorhanden" 'in_container "asterisk -rx \"pjsip show endpoint telerix-trunk\"" | grep -q "Endpoint:  telerix-trunk"'
check "Passwort mit ; korrekt übernommen" 'in_container "asterisk -rx \"pjsip show auth telerix-trunk-auth\"" | grep -q "password *: Geheim;123"'
t="$(token configuration.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d sip_id=4711000e0 -d sip_pw= -d sip_reg=192.0.2.20 "$BASE/set_sipconfig.php"
check "Neuer Registrar ohne Passwort abgelehnt" 'page configuration.php | grep -q "Bei einem neuen Registrar bitte auch das SIP-Passwort eingeben"'
check "Bisheriger Registrar bleibt" 'in_container "grep -q sip:192.0.2.10 /var/lib/telerix/asterisk/pjsip_trunk.conf" && ! in_container "grep -q 192.0.2.20 /var/lib/telerix/asterisk/pjsip_trunk.conf"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d sip_id=4711000e0 -d sip_pw= -d sip_reg=192.0.2.10 "$BASE/set_sipconfig.php"
check "Gleicher Registrar: leeres Feld behält das Passwort" 'page configuration.php | grep -q "SIP-Konfiguration gespeichert und geladen" && in_container "asterisk -rx \"pjsip show auth telerix-trunk-auth\"" | grep -q "password *: Geheim;123"'
ep() { in_container "asterisk -rx \"pjsip show endpoint telerix-trunk\""; }
check "QoS: Sprache als EF markiert (tos_audio 184), SIP als CS3 (tos 96)" 'ep | grep -Eq "tos_audio +: 184" && in_container "asterisk -rx \"pjsip show transport transport-udp\"" | grep -Eq " tos +: 96"'
check "Codec HD bevorzugen (Standard): G.722 zuerst" 'ep | grep -Eq "^ allow +: \(g722\|alaw\|ulaw\|gsm\)" && ep | grep -Eq "incoming_call_offer_pref +: local *$"'
t="$(token configuration.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_codec=telefon "$BASE/set_audio.php"
check "Codec Telefonqualität: G.711 zuerst, nur ein Codec in der Antwort, ohne Neustart" 'ep | grep -Eq "^ allow +: \(alaw\|ulaw\|g722\|gsm\)" && ep | grep -Eq "incoming_call_offer_pref +: local_first"'
check "Registrierung nach dem Codec-Wechsel noch da" 'in_container "asterisk -rx \"pjsip show registrations\"" | grep -q "telerix-trunk-reg/sip:192.0.2.10"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_codec=hd "$BASE/set_audio.php"
check "Codec wieder HD" 'ep | grep -Eq "^ allow +: \(g722\|alaw\|ulaw\|gsm\)"'
check "Codec-Diagnose im Dialplan (Log ohne Rufnummer, app_verbose geladen)" 'in_container "asterisk -rx \"dialplan show 200@sip-in\"" | grep -q "Codec: angeboten und unterstützt" && in_container "asterisk -rx \"module show like app_verbose\"" | grep -q "app_verbose.so"'

echo "== Einstellungen (Ton, öffentliche Adresse, Testtelefon)"
aconf() { in_container "cat /var/lib/telerix/asterisk/audio.conf"; }
# Formular einzeilig, damit Attribute über Zeilen hinweg gefunden werden
konf() { page configuration.php | tr -d '\n'; }
# Standardwerte: ohne gespeicherte Einstellungen ist der Ton unbearbeitet
in_container 'rm -f /var/lib/telerix/config/settings.json'
check "Standard: Lautstärke 0 dB, Klangprofil aus, Hochpass aus" 'konf | grep -q "id=\"audio_gain_db\"[^>]*value=\"0\"" && konf | grep -q "value=\"aus\" selected" && konf | grep -q "value=\"0\" selected>aus (Standard)"'
check "Standard: Tonaufbereitung an, Präsenz aus, Eingangspegel 0 dB, Codec HD" 'konf | grep -q "id=\"audio_processing\" name=\"audio_processing\" value=\"1\" checked" && konf | grep -q "<select id=\"audio_presence_db\"[^<]*<option value=\"0\" selected>aus (Standard)" && konf | grep -q "value=\"0\" selected>0 dB (unverändert) (Standard)" && konf | grep -q "value=\"hd\" selected>HD bevorzugen (G.722) (Standard)"'
check "Eingangspegel abgesetzt vom Lautstärke-Regler" 'konf | grep -q "<legend>Nur bei zu lautem Stream</legend>"'
t="$(token configuration.php)"
check "Konfigurationsseite zeigt Toneinstellungen" 'page configuration.php | grep -q "name=\"audio_gain_db\""'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_gain_db=99 -d audio_buffer_s=4 "$BASE/set_audio.php"
check "Ungültige Lautstärke abgelehnt" 'page configuration.php | grep -q "Lautstärke: erlaubt sind ganze Zahlen von -24 bis 24"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_gain_db=-12 "$BASE/set_audio.php"
check "Leiser stellen (-12 dB) gespeichert" 'aconf | grep -qx "ANHEBUNG_DB=-12"'
check "Übrige Werte in audio.conf auf Standard: Aufbereitung an, Eingangspegel 0, Präsenz 0" 'aconf | grep -qx "AUFBEREITUNG=an" && aconf | grep -qx "EINGANG_DB=0" && aconf | grep -qx "PRAESENZ_DB=0"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_gain_db=8 -d audio_buffer_s=6 -d audio_profile=musik -d audio_highpass_hz=50 "$BASE/set_audio.php"
check "Lautstärke und Vorlauf in audio.conf" 'aconf | grep -qx "ANHEBUNG_DB=8" && aconf | grep -qx "PUFFER_SEKUNDEN=6"'
check "Klangprofil und Hochpass in audio.conf" 'aconf | grep -qx "PROFIL=musik" && aconf | grep -qx "HOCHPASS_HZ=50"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_highpass_hz=100 "$BASE/set_audio.php"
check "Ungültiger Hochpass abgelehnt" 'page configuration.php | grep -q "Hochpass: erlaubt sind 0, 50, 80, 120, 180, 250 Hz"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_profile=laut "$BASE/set_audio.php"
check "Ungültiges Klangprofil abgelehnt" 'page configuration.php | grep -q "Klangprofil: ungültige Auswahl"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_presence_db=5 "$BASE/set_audio.php"
check "Ungültige Präsenz abgelehnt" 'page configuration.php | grep -q "Sprachverständlichkeit: erlaubt sind 0, 2, 3, 4 dB"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_input_db=3 "$BASE/set_audio.php"
check "Eingangspegel über 0 dB abgelehnt (nur Absenkung)" 'page configuration.php | grep -q "Eingangspegel: erlaubt sind ganze Zahlen von -12 bis 0"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_codec=opus "$BASE/set_audio.php"
check "Ungültiger Codec abgelehnt" 'page configuration.php | grep -q "Codec: ungültige Auswahl"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_presence_db=3 -d audio_input_db=-4 -d audio_processing=0 "$BASE/set_audio.php"
check "Präsenz, Eingangspegel und Hauptschalter in audio.conf" 'aconf | grep -qx "PRAESENZ_DB=3" && aconf | grep -qx "EINGANG_DB=-4" && aconf | grep -qx "AUFBEREITUNG=aus"'
check "Hauptschalter aus im Formular" 'konf | grep -q "id=\"audio_processing\" name=\"audio_processing\" value=\"1\">"'
# Wie das Formular: verstecktes Feld 0, Häkchen 1 (das letzte gilt)
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_processing=0 -d audio_processing=1 "$BASE/set_audio.php"
check "Hauptschalter wieder an (Formular mit Häkchen)" 'aconf | grep -qx "AUFBEREITUNG=an"'
check "Ungültige Werte für die Hörprobe vom Skript abgelehnt" '! in_container "su -s /bin/sh telerix -c \"/usr/local/bin/telerix-stream --hoerprobe 5 an 0 0 5 aus 0\"" >/dev/null 2>&1 && ! in_container "su -s /bin/sh telerix -c \"/usr/local/bin/telerix-stream --hoerprobe 5 an 3 0 0 aus 0\"" >/dev/null 2>&1'
check "Rohdatei der Hörprobe nur im Arbeitsverzeichnis" '! in_container "su -s /bin/sh telerix -c \"/usr/local/bin/telerix-stream --hoerprobe 5 an 0 0 0 aus 0 /tmp/x.au\"" >/dev/null 2>&1 && ! in_container "su -s /bin/sh telerix -c \"/usr/local/bin/telerix-stream --hoerprobe 5 an 0 0 0 aus 0 /var/lib/telerix/state/.hoerprobe-../../x.au\"" >/dev/null 2>&1'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_gain_db=5 -d audio_profile=sprache -d audio_highpass_hz=180 "$BASE/hoerprobe.php"
check "Hörprobe ohne erreichbaren Stream: Meldung" 'page configuration.php | grep -q "Der Stream liefert gerade keinen Ton"'
probe_json="$(curl -s -D "$TMP/probe.hdr" -b "$JAR" -c "$JAR" -H "Accept: application/json" --data-urlencode "csrf=$t" -d audio_gain_db=0 -d audio_profile=aus -d audio_highpass_hz=0 "$BASE/hoerprobe.php")"
check "Hörprobe im Hintergrund: Antwort als JSON mit Meldung" 'grep -qi "^content-type: application/json" "$TMP/probe.hdr" && grep -q "\"ok\":false" <<<"$probe_json" && grep -q "liefert gerade keinen Ton" <<<"$probe_json"'
check "Hörprobe ohne Token abgelehnt (403)" '[ "$(status -d audio_gain_db=5 "$BASE/hoerprobe.php")" = 403 ]'
check "Unbekannte Hörprobe-Fassung: 404" '[ "$(status "$BASE/hoerprobe.php?f=../config/admin.json")" = 404 ]'
check "Gewählte Lautstärke im Formular (Schieberegler)" 'konf | grep -q "id=\"audio_gain_db\"[^>]*value=\"8\"" && konf | grep -q "<output id=\"audio_gain_wert\" for=\"audio_gain_db\">+8 dB</output>"'
check "Ohne Token abgelehnt (403)" '[ "$(status -d audio_gain_db=3 "$BASE/set_audio.php")" = 403 ]'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" --data-urlencode 'external_address=1.2.3.4;x' "$BASE/set_external.php"
check "Ungültige öffentliche Adresse abgelehnt" 'page configuration.php | grep -q "Öffentliche Adresse: IPv4-Adresse oder Hostname"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d external_address=203.0.113.10 "$BASE/set_external.php"
check "Öffentliche Adresse in pjsip_external.conf" 'in_container "cat /var/lib/telerix/asterisk/pjsip_external.conf" | grep -qx "external_media_address=203.0.113.10"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d testphone_enabled=1 -d testphone_pw=kurz "$BASE/set_testphone.php"
check "Zu kurzes Testtelefon-Passwort abgelehnt" 'page configuration.php | grep -q "Testtelefon-Passwort: 12 bis 128 Zeichen"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d testphone_enabled=1 -d testphone_pw=TestTelefon12345 "$BASE/set_testphone.php"
check "Testtelefon in Asterisk vorhanden" 'in_container "asterisk -rx \"pjsip show endpoint testphone\"" | grep -q "Endpoint:  testphone"'
check "Testtelefon-Passwort nicht im Formular" '! page configuration.php | grep -q "TestTelefon12345"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d testphone_enabled=1 "$BASE/set_testphone.php"
check "Leeres Passwortfeld behält das Passwort" 'in_container "asterisk -rx \"pjsip show auth testphone\"" | grep -q "password *: TestTelefon12345"'
check "settings.json nur für telerix lesbar (600)" '[ "$(in_container "stat -c %a:%U /var/lib/telerix/config/settings.json")" = "600:telerix" ]'

echo "== Begrüßungsansage an/aus"
t="$(token ansage.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d action=disable "$BASE/ansage.php"
check "Ansage abgeschaltet (Markierung für den Dialplan)" 'in_container "test -e /var/lib/telerix/asterisk/ansage_aus" && page ansage.php | grep -q "keine Ansage (abgeschaltet)"'
check "Dialplan überspringt die Ansage" 'in_container "asterisk -rx \"dialplan show 200@sip-in\"" | grep -q "ansage_aus)}?stream"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d action=enable "$BASE/ansage.php"
check "Ansage wieder eingeschaltet" '! in_container "test -e /var/lib/telerix/asterisk/ansage_aus" && page ansage.php | grep -q "Standardansage"'

echo "== Uploads"
printf '<?php system($_GET["c"]); ?>\n' > "$TMP/shell.php"
cp "$TMP/shell.php" "$TMP/shell.mp3"
in_container 'sox -n -r 16000 -c 2 /tmp/ton.wav synth 2 sine 440 && sox /tmp/ton.wav /tmp/ton.mp3' 2>/dev/null
$DC cp telerix:/tmp/ton.wav "$TMP/ton.wav" >/dev/null 2>&1
$DC cp telerix:/tmp/ton.mp3 "$TMP/ton.mp3" >/dev/null 2>&1
t="$(token ansage.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" -F "csrf=$t" -F "ansage=@$TMP/shell.php" "$BASE/ansage.php"
check "PHP-Datei als Ansage abgelehnt (Endung)" 'page ansage.php | grep -q "Dateityp nicht erlaubt"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" -F "csrf=$t" -F "ansage=@$TMP/shell.mp3" "$BASE/ansage.php"
check "PHP-Code mit .mp3-Endung abgelehnt (MIME)" 'page ansage.php | grep -q "Der Inhalt passt nicht"'
check "Ansage-Upload ohne Token abgelehnt (403)" '[ "$(status -F "ansage=@$TMP/ton.wav" "$BASE/ansage.php")" = 403 ]'
curl -s -o /dev/null -b "$JAR" -c "$JAR" -F "csrf=$t" -F "ansage=@$TMP/ton.mp3" "$BASE/ansage.php"
check "MP3-Ansage angenommen" 'page ansage.php | grep -q "eigene Ansage"'
check "Ansage für HD in 16 kHz Mono umgewandelt (ansage.wav16)" 'in_container "soxi /var/lib/telerix/sounds/ansage.wav16" | grep -q "Sample Rate *: 16000" && in_container "soxi /var/lib/telerix/sounds/ansage.wav16" | grep -q "Channels *: 1"'
check "Ansage für G.711 in 8 kHz Mono (ansage.wav)" 'in_container "soxi /var/lib/telerix/sounds/ansage.wav" | grep -q "Sample Rate *: 8000" && in_container "soxi /var/lib/telerix/sounds/ansage.wav" | grep -q "Channels *: 1"'
check "Original unter zufälligem Namen gespeichert, dazu die Quelle" 'in_container "ls /var/lib/telerix/uploads/audio" | grep -Eq "^[0-9a-f]{32}\.mp3$" && in_container "test -f /var/lib/telerix/uploads/audio/quelle.wav"'
check "Dialplan findet ansage.wav16 oder ansage.wav" 'in_container "asterisk -rx \"dialplan show 200@sip-in\"" | grep -q "ansage.wav16)} | \${STAT(e,/var/lib/telerix/sounds/ansage.wav)}"'
# Toneinstellungen ändern: Ansage wird neu erzeugt (andere Datei), Rückgabe: Prüfsumme
summe() { in_container "md5sum /var/lib/telerix/sounds/ansage.wav16" | cut -d" " -f1; }
vorher="$(summe)"
t="$(token configuration.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_presence_db=4 -d audio_highpass_hz=120 "$BASE/set_audio.php"
check "Ansage nach geänderten Toneinstellungen neu erzeugt" '[ -n "$vorher" ] && [ "$(summe)" != "$vorher" ]'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_presence_db=3 -d audio_highpass_hz=50 "$BASE/set_audio.php"
# Installation von vor 0.06-mod: nur ansage.wav (8 kHz) und das Original
# (render-config.php läuft wie beim Start als telerix)
render_config() { in_container "su -s /bin/sh telerix -c 'php84 /opt/telerix/bin/render-config.php' >/dev/null"; }
in_container "rm -f /var/lib/telerix/sounds/ansage.wav16 /var/lib/telerix/sounds/ansage.stand /var/lib/telerix/uploads/audio/quelle.wav"
render_config
check "Update: HD-Ansage beim Start aus dem Original erzeugt (640, Gruppe asterisk)" 'in_container "soxi -r /var/lib/telerix/sounds/ansage.wav16" | grep -qx 16000 && [ "$(in_container "stat -c %a:%G /var/lib/telerix/sounds/ansage.wav16")" = "640:asterisk" ]'
in_container "cp /var/lib/telerix/sounds/ansage.wav /tmp/alt.wav && rm -f /var/lib/telerix/sounds/ansage.wav16 /var/lib/telerix/sounds/ansage.stand /var/lib/telerix/uploads/audio/*"
render_config
check "Update ohne Original: alte 8-kHz-Ansage bleibt in Gebrauch" 'in_container "cmp -s /tmp/alt.wav /var/lib/telerix/sounds/ansage.wav" && ! in_container "test -e /var/lib/telerix/sounds/ansage.wav16" && page ansage.php | grep -q "eigene Ansage"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" -F "csrf=$t" -F "ansage=@$TMP/ton.mp3" "$BASE/ansage.php"
check "Upload nicht über Web erreichbar" '[ "$(status "$BASE/uploads/audio/")" = 404 ]'

printf 'Max Mustermann 06011123\nErika Muster;+49 6011 2345\n<b>Fett</b> 0232142312\n' > "$TMP/liste.txt"
t="$(token listupload.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" -F "csrf=$t" -F "uploaddatei=@$TMP/shell.php" "$BASE/listupload.php"
check "PHP-Datei als Liste abgelehnt" 'page listupload.php | grep -q "Dateityp nicht erlaubt"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" -F "csrf=$t" -F "uploaddatei=@$TMP/liste.txt" "$BASE/listupload.php"
check "Nummernliste angenommen (3 Einträge)" 'page listupload.php | grep -q "3 Einträge übernommen"'
check "Liste angezeigt, HTML maskiert" 'page settings.php | grep -q "&lt;b&gt;Fett&lt;/b&gt;"'
check "+49 normalisiert" 'page settings.php | grep -q "060112345"'

echo "== Sicherung"
# Alle Einstellungen aus dem Webinterface weichen hier vom Standard ab (Ton,
# öffentliche Adresse und Testtelefon aus dem Abschnitt Einstellungen, dazu
# der Icecast-Status); dieser Stand muss nach dem Einspielen exakt zurückkommen
t="$(token configuration.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d icecast_status_url=http://radio.example.org:8000 "$BASE/set_icecast.php"
in_container 'cp /var/lib/telerix/config/settings.json /tmp/settings-vorher.json'
t="$(token backup.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d action=create --data-urlencode "admin_pw=$PASS" -d backup_pw=kurz -d backup_pw2=kurz "$BASE/backup.php"
check "Zu kurzes Backup-Passwort abgelehnt" 'page backup.php | grep -q "mindestens 10 Zeichen"'
check "Sicherung ohne Token abgelehnt (403)" '[ "$(status -d action=create -d backup_pw=TestBackup123 -d backup_pw2=TestBackup123 "$BASE/backup.php")" = 403 ]'
bk_hdr="$(curl -s -D - -o "$TMP/sicherung.tlxbak" -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d action=create --data-urlencode "admin_pw=$PASS" -d backup_pw=TestBackup123 -d backup_pw2=TestBackup123 "$BASE/backup.php")"
check "Sicherung als Download" 'grep -qi "^content-disposition: attachment; filename=\"telerix-backup-" <<<"$bk_hdr"'
check "Sicherung verschlüsselt (kein Klartext)" 'head -c 17 "$TMP/sicherung.tlxbak" | grep -q "TELERIX-BACKUP-1" && ! grep -aq "Geheim;123\|4711000e0\|stream.url" "$TMP/sicherung.tlxbak"'
# Konfiguration ändern, dann Sicherung einspielen
t="$(token configuration.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" --data-urlencode 'inetstream=http://anders.example/x' "$BASE/set_stream.php"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_gain_db=2 -d audio_buffer_s=1 -d audio_profile=aus -d audio_highpass_hz=0 -d audio_presence_db=0 -d audio_input_db=0 -d audio_processing=0 -d audio_codec=telefon "$BASE/set_audio.php"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d icecast_status_url= -d icecast_panel=1 "$BASE/set_icecast.php"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d external_address= "$BASE/set_external.php"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" "$BASE/set_testphone.php"
t="$(token ansage.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d action=disable "$BASE/ansage.php"
t="$(token backup.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" -F "csrf=$t" -F action=restore --form-string "admin_pw=$PASS" -F restore_pw=FalschesPasswort -F "backup=@$TMP/sicherung.tlxbak" "$BASE/backup.php"
check "Falsches Backup-Passwort abgelehnt" 'page backup.php | grep -q "Backup-Passwort falsch"'
head -c 2000 "$TMP/sicherung.tlxbak" > "$TMP/kaputt.tlxbak"; printf 'X' >> "$TMP/kaputt.tlxbak"
curl -s -o /dev/null -b "$JAR" -c "$JAR" -F "csrf=$t" -F action=restore --form-string "admin_pw=$PASS" -F restore_pw=TestBackup123 -F "backup=@$TMP/kaputt.tlxbak" "$BASE/backup.php"
check "Manipulierte Sicherung abgelehnt" 'page backup.php | grep -q "Backup-Passwort falsch oder Datei beschädigt"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" -F "csrf=$t" -F action=restore --form-string "admin_pw=$PASS" -F restore_pw=TestBackup123 -F "backup=@$TMP/shell.php" "$BASE/backup.php"
check "Fremde Datei als Sicherung abgelehnt" 'page backup.php | grep -q "keine Telerix-Sicherungsdatei"'
curl -s -o /dev/null -b "$JAR" -c "$JAR" -F "csrf=$t" -F action=restore --form-string "admin_pw=$PASS" -F restore_pw=TestBackup123 -F "backup=@$TMP/sicherung.tlxbak" "$BASE/backup.php"
check "Sicherung eingespielt" 'page backup.php | grep -q "Sicherung eingespielt"'
check "Stream-Adresse wiederhergestellt" '[ "$(in_container "cat /var/lib/telerix/asterisk/stream.url")" = "http://127.0.0.1:8099/test.mp3" ]'
check "SIP-Zugang wiederhergestellt" 'in_container "asterisk -rx \"pjsip show auth telerix-trunk-auth\"" | grep -q "password *: Geheim;123"'
check "Ansage und Nummernliste wiederhergestellt" 'page ansage.php | grep -q "eigene Ansage" && page settings.php | grep -q "Max Mustermann"'
check "Ansage in 16 und 8 kHz neu erzeugt" 'in_container "soxi -r /var/lib/telerix/sounds/ansage.wav16" | grep -qx 16000 && in_container "soxi -r /var/lib/telerix/sounds/ansage.wav" | grep -qx 8000'
check "Einstellungen wiederhergestellt (Ton, Adresse, Ansage an)" 'aconf | grep -qx "ANHEBUNG_DB=8" && aconf | grep -qx "PROFIL=musik" && aconf | grep -qx "PRAESENZ_DB=3" && aconf | grep -qx "AUFBEREITUNG=an" && in_container "grep -q 203.0.113.10 /var/lib/telerix/asterisk/pjsip_external.conf" && ! in_container "test -e /var/lib/telerix/asterisk/ansage_aus"'
check "Codec wiederhergestellt (HD, in der Trunk-Datei)" 'in_container "grep -qx allow=g722,alaw,ulaw,gsm /var/lib/telerix/asterisk/pjsip_trunk.conf"'
check "Testtelefon wiederhergestellt" 'in_container "asterisk -rx \"pjsip show auth testphone\"" | grep -q "password *: TestTelefon12345"'
check "Alle Einstellungen aus dem Webinterface wiederhergestellt (settings.json wie vorher)" 'in_container "cmp -s /tmp/settings-vorher.json /var/lib/telerix/config/settings.json"'
check "Sicherung enthält jede Einstellung" 'in_container "php84 -r '"'"'require \"/opt/telerix/lib/backup.php\"; exit(array_keys(backup_collect()[\"settings\"]) === array_keys(SETTINGS) ? 0 : 1);'"'"'"'
# Ohne das aktuelle Admin-Passwort: kein Download, kein Einspielen, Fehlversuche
# zählen zusammen mit denen beim Ändern der Zugangsdaten zur Login-Sperre
t="$(token backup.php)"
in_container 'rm -f /var/lib/telerix/state/login_attempts.json'
curl -s -o "$TMP/ohne.tlxbak" -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d action=create -d backup_pw=TestBackup123 -d backup_pw2=TestBackup123 "$BASE/backup.php"
check "Sicherung ohne Admin-Passwort abgelehnt" '! grep -aq "TELERIX-BACKUP" "$TMP/ohne.tlxbak" && page backup.php | grep -q "Das aktuelle Passwort ist falsch"'
curl -s -o "$TMP/ohne.tlxbak" -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d action=create -d admin_pw=falsch -d backup_pw=TestBackup123 -d backup_pw2=TestBackup123 "$BASE/backup.php"
check "Sicherung mit falschem Admin-Passwort abgelehnt" '! grep -aq "TELERIX-BACKUP" "$TMP/ohne.tlxbak" && page backup.php | grep -q "Das aktuelle Passwort ist falsch"'
in_container 'echo unveraendert > /var/lib/telerix/asterisk/stream.url'
for i in 1 2; do
   curl -s -o /dev/null -b "$JAR" -c "$JAR" -F "csrf=$t" -F action=restore -F admin_pw=falsch -F restore_pw=TestBackup123 -F "backup=@$TMP/sicherung.tlxbak" "$BASE/backup.php"
done
check "Einspielen mit falschem Admin-Passwort abgelehnt" 'page backup.php | grep -q "Das aktuelle Passwort ist falsch" && [ "$(in_container "cat /var/lib/telerix/asterisk/stream.url")" = unveraendert ]'
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d "telerix_user=$USER" -d telerix_old_pw=falsch -d telerix_new_pw_a=NeuesPasswort1 -d telerix_new_pw_b=NeuesPasswort1 "$BASE/action_change_pass.php"
check "Ändern der Zugangsdaten mit falschem Passwort abgelehnt" 'page configuration.php | grep -q "Das aktuelle Passwort ist falsch"'
curl -s -o "$TMP/ohne.tlxbak" -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d action=create --data-urlencode "admin_pw=$PASS" -d backup_pw=TestBackup123 -d backup_pw2=TestBackup123 "$BASE/backup.php"
check "Nach 5 Fehlversuchen gesperrt, auch mit richtigem Passwort" '! grep -aq "TELERIX-BACKUP" "$TMP/ohne.tlxbak" && page backup.php | grep -q "Zu viele Fehlversuche"'
in_container 'rm -f /var/lib/telerix/state/login_attempts.json'
curl -s -o /dev/null -b "$JAR" -c "$JAR" -F "csrf=$t" -F action=restore --form-string "admin_pw=$PASS" -F restore_pw=TestBackup123 -F "backup=@$TMP/sicherung.tlxbak" "$BASE/backup.php"
check "Danach mit richtigem Passwort wieder möglich" 'page backup.php | grep -q "Sicherung eingespielt" && [ "$(in_container "cat /var/lib/telerix/asterisk/stream.url")" = "http://127.0.0.1:8099/test.mp3" ]'
# Testwerte zurücksetzen
t="$(token configuration.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d audio_gain_db=5 -d audio_buffer_s=4 -d audio_profile=sprache -d audio_highpass_hz=180 -d audio_presence_db=0 -d audio_input_db=0 -d audio_processing=1 -d audio_codec=hd "$BASE/set_audio.php"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d external_address= "$BASE/set_external.php"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" "$BASE/set_testphone.php"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" -d icecast_status_url= -d icecast_panel=1 "$BASE/set_icecast.php"
check "Testtelefon abgeschaltet" '! in_container "asterisk -rx \"pjsip show endpoints\"" | grep -q "Endpoint:  testphone"'
check "Nach dem Einspielen weiter angemeldet" 'page start.php | grep -q "Asterisk: l&auml;uft"'

echo "== Updates"
check "Update-Seite erreichbar" 'page update.php | grep -q "Installierte Version"'
S=/var/lib/telerix/state
in_container "rm -f $S/update-dienst $S/update-wunsch $S/update-stand"
check "Update-Knopf ohne Token abgelehnt (403)" '[ "$(status -X POST "$BASE/update_now.php")" = 403 ]'
check "Update-Knopf per GET abgelehnt (405)" '[ "$(status "$BASE/update_now.php")" = 405 ]'
check "Update-Knopf ohne Anmeldung: Weiterleitung" '[ "$(curl -s -o /dev/null -w "%{http_code}" -X POST "$BASE/update_now.php")" = 303 ]'
t="$(token update.php)"
status --data-urlencode "csrf=$t" "$BASE/update_now.php" >/dev/null
check "Ohne Dienst wird kein Wunsch hinterlegt" '! in_container "test -e $S/update-wunsch"'
check "Ohne Dienst kommt ein Hinweis" 'page update.php | grep -q "Update-Dienst ist auf dem Rechner nicht eingerichtet"'
in_container "su -s /bin/sh telerix -c ': > $S/update-dienst'"
status --data-urlencode "csrf=$t" "$BASE/update_now.php" >/dev/null
check "Wunsch hinterlegt (600 telerix)" '[ "$(in_container "stat -c %a:%U $S/update-wunsch" | tr -d "\r")" = 600:telerix ]'
check "Wunsch wird angezeigt" 'page update_progress.php | grep -q "beginnt gleich"'
status --data-urlencode "csrf=$t" "$BASE/update_cancel.php" >/dev/null
check "Wunsch zurückgenommen" '! in_container "test -e $S/update-wunsch"'
in_container "printf '{\"status\":\"fertig\",\"zeit\":1700000000,\"von\":\"<b>x\",\"nach\":\"v2\"}' > $S/update-stand; chown telerix $S/update-stand"
check "Rückmeldung angezeigt, HTML maskiert" 'page update.php | grep -q "erfolgreich: &lt;b&gt;x"'
in_container "rm -f $S/update-dienst $S/update-wunsch $S/update-stand"

echo "== Ansage beim Containerstart"
# sox vorübergehend durch ein Skript ersetzen, das den Benutzer festhält
in_container 'rm -f /tmp/sox-als-* /var/lib/telerix/sounds/ansage.stand && mv /usr/bin/sox /usr/bin/sox.echt \
   && printf "#!/bin/sh\n: > /tmp/sox-als-\$(id -un)\nexec /usr/bin/sox.echt \"\$@\"\n" > /usr/bin/sox && chmod 755 /usr/bin/sox'
$DC restart telerix >/dev/null 2>&1
healthy=0
for _ in $(seq 1 40); do
   if [ "$(docker inspect -f '{{.State.Health.Status}}' "$($DC ps -q telerix)")" = healthy ]; then healthy=1; break; fi
   sleep 3
done
check "Container nach Neustart healthy" '[ "$healthy" = 1 ]'
# Die Wartemusik (telerix-stream) startet sox dazu als asterisk
check "Ansage beim Start als telerix verarbeitet, nicht als root" 'in_container "test -e /tmp/sox-als-telerix && ! test -e /tmp/sox-als-root"'
check "Ansage dabei neu erzeugt (640 telerix:asterisk)" '[ "$(in_container "stat -c %a:%U:%G /var/lib/telerix/sounds/ansage.wav16 /var/lib/telerix/sounds/ansage.stand" | sort -u)" = "640:telerix:asterisk" ]'
in_container 'mv /usr/bin/sox.echt /usr/bin/sox; rm -f /tmp/sox-als-*'

echo "== Asterisk-Neustart über das Webinterface"
t="$(token start.php)"
check "Neustart angestoßen" '[ "$(status --data-urlencode "csrf=$t" "$BASE/asterisk_restart.php")" = 303 ]'
up=0
for i in $(seq 1 15); do
   sleep 2
   if page start.php | grep -q "Asterisk: l&auml;uft"; then up=1; break; fi
done
check "Asterisk nach Neustart wieder erreichbar" '[ "$up" = 1 ]'
reg=0
for i in $(seq 1 10); do
   if in_container "asterisk -rx \"pjsip show registrations\"" | grep -q "telerix-trunk-reg"; then reg=1; break; fi
   sleep 2
done
check "PJSIP-Konfiguration nach Neustart geladen" '[ "$reg" = 1 ]'

echo "== Andere Sitzungen enden nach Änderung der Zugangsdaten"
JAR2="$TMP/cookies2"
status2() { curl -s -o /dev/null -w '%{http_code}' -b "$JAR2" -c "$JAR2" "$@"; }
t="$(curl -s -b "$JAR2" -c "$JAR2" "$BASE/index.php" | grep -o 'name="csrf" value="[0-9a-f]*"' | head -1 | sed 's/.*value="//;s/"//')"
status2 --data-urlencode "csrf=$t" --data-urlencode "tuser=$USER" --data-urlencode "tpass=$PASS" "$BASE/login.php" >/dev/null
check "Zweite Sitzung angemeldet" '[ "$(status2 "$BASE/start.php")" = 200 ]'
t="$(token configuration.php)"
# Dasselbe Passwort neu setzen: Der Hash ändert sich, das Passwort nicht
status --data-urlencode "csrf=$t" --data-urlencode "telerix_user=$USER" --data-urlencode "telerix_old_pw=$PASS" \
   --data-urlencode "telerix_new_pw_a=$PASS" --data-urlencode "telerix_new_pw_b=$PASS" "$BASE/action_change_pass.php" >/dev/null
check "Eigene Sitzung bleibt angemeldet" '[ "$(status "$BASE/start.php")" = 200 ]'
check "Zweite Sitzung ist abgemeldet" '[ "$(status2 "$BASE/start.php")" = 303 ]'

echo "== Zugangsdaten ändern sich während einer Anmeldung"
# Ein absichtlich langsamer Hash desselben Passworts hält die Anmeldung einige
# Sekunden in der Prüfung. Währenddessen kommen die bisherigen Zugangsdaten zurück.
ADMIN=/var/lib/telerix/config/admin.json
JAR3="$TMP/cookies3"
t="$(curl -s -b "$JAR3" -c "$JAR3" "$BASE/index.php" | grep -o 'name="csrf" value="[0-9a-f]*"' | head -1 | sed 's/.*value="//;s/"//')"
in_container "cp -p $ADMIN $ADMIN.test && php84 -r '\$a = json_decode(file_get_contents(\$argv[1]), true); \$a[\"hash\"] = password_hash(\$argv[2], PASSWORD_BCRYPT, [\"cost\" => 16]); file_put_contents(\$argv[1], json_encode(\$a));' $ADMIN '$PASS'"
curl -s -o /dev/null -w '%{redirect_url}' -b "$JAR3" -c "$JAR3" --data-urlencode "csrf=$t" --data-urlencode "tuser=$USER" \
   --data-urlencode "tpass=$PASS" "$BASE/login.php" > "$TMP/login3" &
login=$!
sleep 0.5
in_container "mv $ADMIN.test $ADMIN"
during=0; kill -0 "$login" 2>/dev/null && during=1
wait "$login"
check "Änderung fiel in die laufende Anmeldung" '[ "$during" = 1 ]'
check "Passwort wurde dabei als richtig erkannt" 'grep -q "/start.php$" "$TMP/login3"'
check "Diese Anmeldung gilt nicht" '[ "$(curl -s -o /dev/null -w "%{http_code}" -b "$JAR3" "$BASE/start.php")" = 303 ]'
check "Bestehende Sitzung gilt weiter" '[ "$(status "$BASE/start.php")" = 200 ]'

echo "== Logout und Drosselung"
t="$(token start.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" "$BASE/logout.php"
check "Nach Logout kein Zugriff" '[ "$(status "$BASE/start.php")" = 303 ]'
check "Aktualisierung nach Logout: Weiterleitung zum Login" '[ "$(status "$BASE/start_status.php")" = 303 ]'
for i in 1 2 3 4 5; do
   t="$(token index.php)"
   curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" --data-urlencode "tuser=$USER" --data-urlencode "tpass=falsch$i" "$BASE/login.php"
done
t="$(token index.php)"
curl -s -o /dev/null -b "$JAR" -c "$JAR" --data-urlencode "csrf=$t" --data-urlencode "tuser=$USER" --data-urlencode "tpass=$PASS" "$BASE/login.php"
check "Nach 5 Fehlversuchen gesperrt, auch mit richtigem Passwort" 'page index.php | grep -q "Zu viele Fehlversuche"'
in_container 'rm -f /var/lib/telerix/state/login_attempts.json'

echo "== Drosselung: IPv6 je /64-Netz, IPv4 einzeln"
throttle_client() { in_container "php84 -r 'require \"/opt/telerix/lib/auth.php\"; echo throttle_client(\"$1\");'"; }
check "Zwei IPv6-Adressen im selben /64 zählen zusammen" '[ "$(throttle_client 2001:db8:1:2::1)" = "2001:db8:1:2::/64" ] && [ "$(throttle_client 2001:db8:1:2:a:b:c:d)" = "2001:db8:1:2::/64" ]'
check "Anderes /64 zählt getrennt" '[ "$(throttle_client 2001:db8:1:3::1)" = "2001:db8:1:3::/64" ]'
check "IPv4 zählt je Adresse" '[ "$(throttle_client 192.0.2.7)" = 192.0.2.7 ] && [ "$(throttle_client ::ffff:192.0.2.7)" = ::ffff:192.0.2.7 ]'

echo "== Rechte im Container"
check "Kein sudo installiert" '! in_container "command -v sudo" >/dev/null'
check "Keine Dateien mit 777" '[ -z "$(in_container "find /etc/asterisk /var/lib/telerix /opt/telerix -perm -o+w 2>/dev/null")" ]'
check "Asterisk-Datenverzeichnisse mit setgid (2750)" '[ "$(in_container "stat -c %a /var/lib/telerix/asterisk /var/lib/telerix/sounds" | tr "\n" " ")" = "2750 2750 " ]'
check "Vom Webinterface geschriebene Dateien für Asterisk lesbar" '[ -z "$(in_container "find /var/lib/telerix/asterisk /var/lib/telerix/sounds -type f ! -group asterisk")" ]'
check "pjsip_external.conf vorhanden (640 telerix:asterisk)" '[ "$(in_container "stat -c %a:%U:%G /var/lib/telerix/asterisk/pjsip_external.conf")" = "640:telerix:asterisk" ]'
check "Transport transport-udp geladen" 'in_container "asterisk -rx \"pjsip show transport transport-udp\"" | grep -q "external_media_address"'
check "Ohne TELERIX_SIP_ALLOW keine SIP-ACL (pjsip_acl.conf nur Kommentar)" 'in_container "cat /var/lib/telerix/asterisk/pjsip_acl.conf" | grep -q "Keine ACL" && ! in_container "asterisk -rx \"pjsip show acls\" 2>/dev/null" | grep -q "telerix-acl"'
check "Module für ACL und Anrufstatistik geladen" '[ "$(in_container "asterisk -rx \"module show like res_pjsip_acl\"; asterisk -rx \"module show like func_db\"" | grep -c "Running")" = 2 ]'
check "Statusverzeichnis der Wartemusik für PHP lesbar" 'in_container "su -s /bin/sh telerix -c \"ls /run/telerix-stream\"" >/dev/null'
check "admin.json nur für telerix lesbar (600)" '[ "$(in_container "stat -c %a:%U /var/lib/telerix/config/admin.json")" = "600:telerix" ]'
php_version() { in_container 'php84 -r "echo PHP_VERSION;"'; }
check "PHP mit Sicherheitskorrekturen bis 8.4.29" 'printf "%s\n" 8.4.29 "$(php_version)" | sort -V -C'
check "session.upload_progress im FPM-Pool aus" 'in_container "php-fpm84 -tt 2>&1" | grep -q "session.upload_progress.enabled\] = 0"'
check "PHP läuft als telerix" 'in_container "ps -o user,args" | grep "php-fpm: pool" | grep -q "^telerix"'
check "Asterisk läuft als asterisk" 'in_container "ps -o user,args" | grep "asterisk -f" | grep -vq "^root"'

echo
if [ "$fails" -eq 0 ]; then echo "Alle Tests bestanden."; else echo "$fails Test(s) fehlgeschlagen."; fi
exit $((fails > 0))

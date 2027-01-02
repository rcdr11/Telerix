#!/bin/bash
# Test des mitgelieferten HTTPS-Proxys (Profil "https").
#
# Startet ihn mit der Domain telerix.localhost. Dafür stellt Caddy selbst ein
# Zertifikat aus; das Holen eines echten Zertifikats prüft der Test nicht.
#
# Aufruf: tests/https-test.sh   (Container muss laufen, Ports 80 und 443
# müssen frei sein; startet Telerix mehrmals neu)

set -u
cd "$(dirname "$0")/.." || exit 1
export MSYS_NO_PATHCONV=1
DOMAIN=telerix.localhost
URL="https://$DOMAIN"
PASS="$(tr -d '\r\n' < secrets/admin_password.txt)"
TMP="$(mktemp -d)"
command -v cygpath >/dev/null && TMP="$(cygpath -m "$TMP")"
JAR="$TMP/cookies"
fails=0
check() { if eval "$2"; then echo "  OK   $1"; else echo "  FAIL $1"; fails=$((fails + 1)); fi; }

mit_proxy() { COMPOSE_PROFILES=https TELERIX_DOMAIN="${1-$DOMAIN}" docker compose up -d >/dev/null 2>&1; }
P() { COMPOSE_PROFILES=https docker compose "$@"; }
web() { curl -sk --resolve "$DOMAIN:443:127.0.0.1" --resolve "$DOMAIN:80:127.0.0.1" -b "$JAR" -c "$JAR" "$@"; }
code() { web -o /dev/null -w '%{http_code}' "$@"; }
token() { web "$URL/$1" | grep -o 'name="csrf" value="[0-9a-f]*"' | head -1 | sed 's/.*value="//;s/"//'; }
# Ohne Cookies: Angemeldete leitet die Login-Seite weiter
erreichbar() {
   for _ in $(seq 1 30); do
      [ "$(curl -sk --resolve "$DOMAIN:443:127.0.0.1" -o /dev/null -w '%{http_code}' "$URL/index.php")" = 200 ] && return 0
      sleep 2
   done
   return 1
}
# Absenderadresse der Anfrage mit dieser Browserkennung im Telerix-Protokoll
absender() { sleep 1; docker compose logs --no-log-prefix --tail 200 telerix | grep "\"$1\"" | tail -1 | cut -d' ' -f1; }

cleanup() {
   P rm -sf https-proxy >/dev/null 2>&1
   docker compose up -d >/dev/null 2>&1
   rm -rf "$TMP"
}
trap cleanup EXIT

echo "== Ausgeschaltet (Standard)"
check "Ohne Profil kein HTTPS-Proxy" '[ "$(env -u COMPOSE_PROFILES docker compose config --services)" = telerix ]'

echo "== Eingeschaltet"
docker compose exec -T telerix rm -f /var/lib/telerix/state/login_attempts.json
mit_proxy
check "Webinterface über HTTPS erreichbar" erreichbar
hdr="$(web -o /dev/null -D - "http://$DOMAIN/start.php")"
check "HTTP wird auf HTTPS umgeleitet" 'grep -qi "^location: https://$DOMAIN/start.php" <<<"$hdr"'
hdr="$(web -o /dev/null -D - "$URL/index.php")"
check "HSTS gesetzt, Sicherheits-Header von Telerix erhalten" 'grep -qi "^strict-transport-security: max-age=" <<<"$hdr" && grep -qi "^content-security-policy: default-src" <<<"$hdr"'
t="$(token index.php)"
hdr="$(web -o /dev/null -D - --data-urlencode "csrf=$t" -d tuser=admin --data-urlencode "tpass=$PASS" "$URL/login.php")"
check "Session-Cookie nur über HTTPS (Secure, __Host-)" 'grep -i "^set-cookie: __Host-TELERIXSID" <<<"$hdr" | grep -qi "; *secure"'
check "Anmeldung über HTTPS" '[ "$(code "$URL/start.php")" = 200 ]'
hdr="$(curl -s -o /dev/null -D - http://127.0.0.1:8080/index.php)"
check "Lokaler Zugang über Port 8080 bleibt möglich" 'grep -qi "^set-cookie: TELERIXSID" <<<"$hdr"'

echo "== Adresse des Besuchers (Login-Sperre)"
# Anfragen vom Rechner selbst kommen beim Proxy vom Gateway seines Netzes an
GATEWAY="$(docker network inspect -f '{{(index .IPAM.Config 0).Gateway}}' telerix_https)"
web -o /dev/null -A test-normal "$URL/index.php"
check "Telerix sieht die Adresse des Besuchers ($GATEWAY)" '[ -n "$GATEWAY" ] && [ "$(absender test-normal)" = "$GATEWAY" ]'
web -o /dev/null -A test-proxy -H "X-Forwarded-For: 198.51.100.77" "$URL/index.php"
check "Gefälschtes X-Forwarded-For über den Proxy wirkungslos" '[ "$(absender test-proxy)" = "$GATEWAY" ]'
curl -s -o /dev/null -A test-direkt -H "X-Forwarded-For: 198.51.100.77" http://127.0.0.1:8080/index.php
check "Gefälschtes X-Forwarded-For über Port 8080 wirkungslos" 'a="$(absender test-direkt)"; [ -n "$a" ] && [ "$a" != 198.51.100.77 ]'

echo "== Abschottung und Neustarts"
check "Proxy ist nicht im Netz von Telerix" '! P exec -T https-proxy wget -q -T 3 -O /dev/null http://telerix:8080/index.php 2>/dev/null'
check "Proxy kann den Socket-Ordner nicht beschreiben" '! P exec -T https-proxy touch /run/telerix-web/x 2>/dev/null'
docker compose exec -T telerix sh -c 'kill -9 $(cat /run/nginx.pid)'
sleep 2
check "Nach einem Absturz von nginx wieder erreichbar" 'erreichbar || { docker compose logs --tail 30 telerix; docker compose exec -T telerix ps -o pid,ppid,user,args; false; }'
check "Dabei hat supervisord nginx neu gestartet" 'docker compose exec -T telerix sh -c "kill -0 \$(cat /run/nginx.pid)"'
docker compose up -d --force-recreate telerix >/dev/null 2>&1
check "Nach dem Neuerzeugen von Telerix wieder erreichbar" erreichbar

echo "== Ungültige Domain"
for d in "" "https://telerix.example.org" "a b"; do
   mit_proxy "$d"
   sleep 3
   check "'$d' wird mit Meldung abgelehnt" 'P logs --tail 5 https-proxy 2>&1 | grep -q "TELERIX_DOMAIN in .env fehlt oder ist ungültig"'
done

echo
if [ "$fails" -eq 0 ]; then echo "Alle HTTPS-Tests bestanden."; else echo "$fails HTTPS-Test(s) fehlgeschlagen."; P logs --tail 40 https-proxy; fi
exit $((fails > 0))

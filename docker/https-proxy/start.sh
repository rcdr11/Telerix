#!/bin/sh
# Start des HTTPS-Proxys: Domain prüfen, damit ein Tippfehler in .env eine
# verständliche Meldung gibt und nichts in das Caddyfile eingeschleust wird.
case "${TELERIX_DOMAIN:-}" in
   '' | *[!A-Za-z0-9.-]* | [.-]* | *[.-])
      echo "telerix: TELERIX_DOMAIN in .env fehlt oder ist ungültig. Nur der Name, ohne https:// (z. B. telerix.example.org)." >&2
      exit 1
      ;;
esac
# --watch: Ein Update von Telerix kann das Caddyfile ändern
exec caddy run --config /etc/caddy/Caddyfile --adapter caddyfile --watch

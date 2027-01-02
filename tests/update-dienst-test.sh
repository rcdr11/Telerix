#!/bin/bash
# Test des Update-Knopfs (update-dienst.sh lauf) mit einem nachgebildeten
# Repository: echtes Update, fehlgeschlagener Bau, Version, die nicht startet.
#
# ACHTUNG: Ersetzt die laufende Telerix-Installation (Compose-Projekt
# "telerix") durch Testversionen. Nur auf einer Testinstallation ausführen.
# systemd wird nicht gebraucht, der Test ruft den Dienst direkt auf.
set -u
SRC="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
aufraeumen() {
   docker rm -f telerix-test-eigener telerix-test-lokal >/dev/null 2>&1
   docker rmi "$EIGEN" "$LOKAL" >/dev/null 2>&1
   rm -rf "$T"
}
# Eigene Dienste neben Telerix: einer mit veraltetem Image, das es neuer gibt,
# und einer, dessen Image sich nicht laden lässt
EIGEN=busybox:1.37
LOKAL=telerix.invalid/lokal:1
trap aufraeumen EXIT
S=/var/lib/telerix/state
fails=0
check() { if eval "$2"; then echo "  OK   $1"; else echo "  FAIL $1"; fails=$((fails + 1)); fi; }
git_t() { git -c user.name=Test -c user.email=test@example.invalid -c init.defaultBranch=master "$@"; }

# Kopie des aktuellen Stands als eigenes Repository mit Test-Versionen
mkdir "$T/quelle"
(cd "$SRC" && git ls-files -z | tar czf - --null -T -) | tar xzf - -C "$T/quelle"
cd "$T/quelle" || exit 1
git_t init -q && git_t add -A && git_t commit -qm "Teststand" && git_t tag v90.0-test
git clone -q "$T/quelle" "$T/telerix"
cp -R "$SRC/secrets" "$T/telerix/secrets"

# neue_version TAG BEFEHL: Änderung in der Quelle veröffentlichen
neue_version() { (cd "$T/quelle" && eval "$2" && git_t commit -qam "$1" && git_t tag "$1"); }

cd "$T/telerix" || exit 1
C() { docker compose ps -q telerix; }
stand() { docker exec "$(C)" cat $S/update-stand 2>/dev/null; }
wunsch() { docker exec -u telerix "$(C)" sh -c ": > $S/update-wunsch"; }
gesund() { [ "$(docker inspect -f '{{.State.Health.Status}}' "$(C)")" = healthy ]; }
versionstext() { docker exec "$(C)" php84 -r 'require "/opt/telerix/lib/bootstrap.php"; echo TELERIX_VERSION;'; }

cat > docker-compose.override.yml <<EOF
services:
  eigener:
    image: $EIGEN
    container_name: telerix-test-eigener
    entrypoint: ["sleep", "86400"]
    stop_grace_period: 1s
  lokal:
    image: $LOKAL
    container_name: telerix-test-lokal
    entrypoint: ["sleep", "86400"]
    stop_grace_period: 1s
EOF
docker compose build >/dev/null 2>&1
# "Veraltet": Unter beiden Namen liegt zunächst das Telerix-Image
docker tag telerix:local "$EIGEN"
docker tag telerix:local "$LOKAL"
docker compose up -d >/dev/null 2>&1
for _ in $(seq 1 40); do gesund && break; sleep 3; done
check "Ausgangsversion läuft" gesund
check "Eigene Dienste laufen mit dem alten Image" 'docker exec telerix-test-eigener test -d /opt/telerix && docker exec telerix-test-lokal test -d /opt/telerix'

echo "== Bereits aktuell"
wunsch; ./update-dienst.sh lauf
check "Rückmeldung: aktuell" 'grep -q "\"status\":\"aktuell\"" <<<"$(stand)"'
check "Wunsch gelöscht" '! docker exec "$(C)" test -e $S/update-wunsch'

echo "== Echtes Update"
neue_version v90.1-test "sed -i \"s/^const TELERIX_VERSION = .*/const TELERIX_VERSION = '90.1-test';/\" telerix/lib/bootstrap.php"
wunsch; ./update-dienst.sh lauf
check "Rückmeldung: fertig, von und nach" 'grep -q "\"status\":\"fertig\".*\"von\":\"v90.0-test\",\"nach\":\"v90.1-test\"" <<<"$(stand)"'
check "Neue Version läuft" 'gesund && [ "$(versionstext)" = 90.1-test ]'
check "Datensicherung angelegt" 'ls backups/*.tgz >/dev/null 2>&1'
check "Eigener Dienst läuft mit dem neuen Image" 'docker exec telerix-test-eigener true && ! docker exec telerix-test-eigener test -d /opt/telerix'
check "Image nicht ladbar: Warnung, Dienst läuft weiter" 'grep -q "Warnung: Image für .lokal. nicht aktualisiert" update-dienst.log && docker exec telerix-test-lokal test -d /opt/telerix'

echo "== Symbolischer Link statt Rückmeldung"
echo unberuehrt > "$T/ziel"
docker exec -u telerix "$(C)" sh -c "rm -f $S/update-stand; ln -s $T/ziel $S/update-stand"
wunsch; ./update-dienst.sh lauf
check "Datei auf dem Rechner unverändert" '[ "$(cat "$T/ziel")" = unberuehrt ]'

echo "== Bau schlägt fehl"
neue_version v90.2-test "echo 'RUN false' >> Dockerfile"
wunsch; ./update-dienst.sh lauf
check "Rückmeldung: fehler" 'grep -q "\"status\":\"fehler\"" <<<"$(stand)"'
check "Bisherige Version läuft weiter" 'gesund && [ "$(versionstext)" = 90.1-test ] && [ "$(git describe --tags)" = v90.1-test ]'

echo "== Neue Version startet nicht richtig"
neue_version v90.3-test "sed -i '/^RUN false/d' Dockerfile && sed -i '2a exit 1' docker/entrypoint.sh"
wunsch; ./update-dienst.sh lauf
check "Rückmeldung: zurück" 'grep -q "\"status\":\"zurueck\"" <<<"$(stand)"'
check "Vorherige Version läuft wieder" 'gesund && [ "$(versionstext)" = 90.1-test ] && [ "$(git describe --tags)" = v90.1-test ]'

echo "== Gleichzeitige Updates"
( exec 9> .update.lock; flock 9; sleep 5 ) & sleep 1
check "Zweites Update wird abgelehnt" '! ./update.sh -y >/dev/null 2>&1'
wait

echo
if [ "$fails" -eq 0 ]; then echo "Alle Tests bestanden."; else echo "$fails Test(s) fehlgeschlagen."; tail -n 30 update-dienst.log; exit 1; fi

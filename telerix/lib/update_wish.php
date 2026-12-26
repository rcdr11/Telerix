<?php
/*
 * Update-Knopf: Das Webinterface hinterlegt nur den Wunsch nach einem
 * Update. Ausgeführt wird er von update-dienst.sh auf dem Rechner, außerhalb
 * des Containers. So braucht der Container keinen Zugriff auf Docker.
 *
 * Dateien in state/:
 *   update-dienst    vorhanden = der Dienst ist auf dem Rechner eingerichtet
 *   update-wunsch    vorhanden = Update gewünscht (Inhalt ohne Bedeutung)
 *   update-stand     Rückmeldung des Dienstes (JSON)
 *
 * Der Dienst wertet nur aus, ob update-wunsch existiert. Welche Version
 * woher kommt, legt allein update.sh auf dem Rechner fest.
 */
declare(strict_types=1);

require_once __DIR__ . '/bootstrap.php';

/* Meldet der Dienst so lange nichts Neues, gilt das Update als hängen
   geblieben. */
const UPDATE_STALE_SECONDS = 3600;

function update_service_installed(): bool
{
   return is_file(data_path('state/update-dienst'));
}

function update_wish_file(): string
{
   return data_path('state/update-wunsch');
}

function update_wish_pending(): bool
{
   return is_file(update_wish_file());
}

/* Rückmeldung des Dienstes: ['status', 'zeit', 'von', 'nach'] oder null */
function update_progress(): ?array
{
   $p = json_decode((string)@file_get_contents(data_path('state/update-stand')), true);
   if (!is_array($p) || !is_string($p['status'] ?? null) || !is_int($p['zeit'] ?? null)) {
      return null;
   }
   return [
      'status' => $p['status'],
      'zeit'   => $p['zeit'],
      'von'    => is_string($p['von'] ?? null) ? $p['von'] : '',
      'nach'   => is_string($p['nach'] ?? null) ? $p['nach'] : '',
   ];
}

/* Läuft gerade ein Update (kein Warten, kein Hängenbleiben)? */
function update_running(): bool
{
   $p = update_progress();
   return $p !== null && $p['status'] === 'laeuft' && time() - $p['zeit'] < UPDATE_STALE_SECONDS;
}

/* Wunsch hinterlegen. Liefert null oder eine anzeigbare Fehlermeldung. */
function update_wish_set(): ?string
{
   if (!update_service_installed()) {
      return 'Der Update-Dienst ist auf dem Rechner nicht eingerichtet.';
   }
   if (update_running()) {
      return 'Es läuft bereits ein Update.';
   }
   if (!update_wish_pending()) {
      atomic_write(update_wish_file(), "1\n", 0600);
   }
   return null;
}

/* Wunsch zurücknehmen, solange das Update noch nicht begonnen hat. */
function update_wish_cancel(): bool
{
   return @unlink(update_wish_file());
}

/*
 * Anzeige: ['text', 'art' (ok, error, info), 'aktiv' (weiter beobachten)]
 * oder null, wenn es nichts zu zeigen gibt.
 */
function update_progress_text(?array $p, bool $pending, int $now): ?array
{
   $zeit = $p !== null ? date('d.m.Y H:i', $p['zeit']) . ' UTC' : '';
   if ($p !== null && $p['status'] === 'laeuft') {
      if ($now - $p['zeit'] >= UPDATE_STALE_SECONDS) {
         return ['text' => "Das Update vom $zeit hat sich nicht zurückgemeldet. Bitte auf dem Rechner nachsehen: ./update-dienst.sh status", 'art' => 'error', 'aktiv' => false];
      }
      return ['text' => 'Das Update läuft. Das dauert einige Minuten. Telerix startet dabei neu, danach bitte neu anmelden.', 'art' => 'info', 'aktiv' => true];
   }
   if ($pending) {
      if ($p !== null && $p['status'] === 'wartet') {
         return ['text' => 'Das Update beginnt, sobald niemand mehr anruft.', 'art' => 'info', 'aktiv' => true];
      }
      return ['text' => 'Das Update ist angefordert und beginnt gleich.', 'art' => 'info', 'aktiv' => true];
   }
   if ($p === null) {
      return null;
   }
   return match ($p['status']) {
      'fertig'     => ['text' => "Update am $zeit erfolgreich: {$p['von']} → {$p['nach']}", 'art' => 'ok', 'aktiv' => false],
      'aktuell'    => ['text' => "Am $zeit war Telerix bereits auf dem neuesten Stand.", 'art' => 'ok', 'aktiv' => false],
      'abgelaufen' => ['text' => "Das Update vom $zeit wurde nicht ausgeführt, weil die ganze Zeit Anrufe liefen.", 'art' => 'error', 'aktiv' => false],
      'zurueck'    => ['text' => "Update am $zeit fehlgeschlagen. Die neue Version startete nicht richtig, die vorherige ({$p['von']}) läuft wieder.", 'art' => 'error', 'aktiv' => false],
      'fehler'     => ['text' => "Update am $zeit fehlgeschlagen. Einzelheiten auf dem Rechner: ./update-dienst.sh status", 'art' => 'error', 'aktiv' => false],
      default      => null,
   };
}

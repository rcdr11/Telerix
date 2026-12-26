<?php
   require(__DIR__ . '/../lib/checklogin.php');
   require_once __DIR__ . '/../lib/update.php';
   require_once __DIR__ . '/../lib/update_wish.php';

   if ($_SERVER['REQUEST_METHOD'] === 'POST') {
      require_post_csrf();
      /* Fehler zeigt die Seite selbst an, daher nur Erfolg als Hinweis. */
      $s = update_status(true);
      if ($s['error'] === null && $s['latest'] !== null) {
         flash('ok', $s['update'] ? 'Eine neue Version ist verfügbar.' : 'Telerix ist auf dem neuesten Stand.');
      }
      redirect('update.php');
   }

   $s = update_status();
   $dienst = update_service_installed();
   $laeuft = update_wish_pending() || update_running();
   $stand = update_progress_text(update_progress(), update_wish_pending(), time());
   include(__DIR__ . '/../lib/layout/navbar.php');
?>
<div class="w3-container w3-padding-32 page-bg">
  <div class="w3-content" style="max-width:980px">

 <div class="w3-panel w3-card-4 w3-blue">
  <h3 style="color: #ffffff">Updates</h3>
  <div class="w3-panel w3-light-gray" style="border-radius:5px">
   <p>Installierte Version: <b><?= h(TELERIX_VERSION) ?></b></p>
<?php if ($s['repo'] === ''): ?>
   <p>Die Update-Pr&uuml;fung ist nicht eingerichtet. Dazu in der Datei <i>.env</i> im Telerix-Ordner die Zeile
      <b>TELERIX_UPDATE_REPO=besitzer/repository</b> eintragen (z. B. <i>rcdr11/Telerix</i>)
      und <i>docker compose up -d</i> ausf&uuml;hren.</p>
<?php else: ?>
   <p>Repository: <a href="https://github.com/<?= h($s['repo']) ?>/releases" target="_blank" rel="noopener noreferrer"><?= h($s['repo']) ?></a></p>
<?php if ($s['latest'] !== null): ?>
   <p>Neueste Version: <b><?= h($s['latest']['version']) ?></b>
      <?php if ($s['latest']['published'] !== ''): ?>(ver&ouml;ffentlicht <?= h(substr($s['latest']['published'], 0, 10)) ?>)<?php endif; ?></p>
<?php endif; ?>
<?php if ($s['error'] !== null): ?>
   <p class="flash flash-error"><?= h($s['error']) ?></p>
<?php endif; ?>
   <p class="hint">Zuletzt gepr&uuml;ft: <?= $s['checked'] ? h(date('d.m.Y H:i', $s['checked'])) . ' UTC' : 'noch nie' ?></p>
   <form action="update.php" method="POST">
     <?= csrf_field() ?>
     <button type="submit" class="w3-button w3-dark-gray">Jetzt pr&uuml;fen</button>
   </form>
<?php endif; ?>
   <br />
  </div>
 </div>

<?php if ($dienst && $stand !== null): ?>
 <div class="w3-panel w3-card-4 w3-blue">
  <h3 style="color: #ffffff">Update &uuml;ber den Knopf</h3>
  <div class="w3-panel w3-light-gray" style="border-radius:5px">
   <div <?= $laeuft ? 'data-refresh="update_progress.php" data-refresh-seconds="5"' : '' ?>>
<?php include __DIR__ . '/../lib/panels/update_progress.php'; ?>
   </div>
   <br />
  </div>
 </div>
<?php endif; ?>

<?php if ($s['update']): ?>
 <div class="w3-panel w3-card-4 w3-blue">
  <h3 style="color: #ffffff">Neue Version <?= h($s['latest']['version']) ?><?= $s['latest']['name'] !== '' ? ' &ndash; ' . h($s['latest']['name']) : '' ?></h3>
  <div class="w3-panel w3-light-gray" style="border-radius:5px">
<?php if ($s['latest']['notes'] !== ''): ?>
   <h5>&Auml;nderungen</h5>
   <pre style="white-space: pre-wrap"><?= h($s['latest']['notes']) ?></pre>
<?php endif; ?>
<?php if ($s['latest']['url'] !== ''): ?>
   <p><a href="<?= h($s['latest']['url']) ?>" target="_blank" rel="noopener noreferrer">Release auf GitHub ansehen</a></p>
<?php endif; ?>
<?php if ($dienst && !$laeuft): ?>
   <h5>Aktualisieren</h5>
   <form action="update_now.php" method="POST"
         data-confirm="Telerix jetzt aktualisieren? Das Update beginnt, sobald niemand mehr anruft. Telerix startet dabei neu.">
     <?= csrf_field() ?>
     <button type="submit" class="w3-button w3-dark-gray">Jetzt aktualisieren</button>
   </form>
   <p class="hint">Das Update beginnt erst, wenn niemand mehr anruft. Vorher werden die Daten gesichert. Startet die neue Version nicht richtig,
      kehrt Telerix zur vorherigen zur&uuml;ck.</p>
<?php elseif (!$dienst): ?>
   <h5>So wird aktualisiert</h5>
   <p>Auf dem Rechner, auf dem Telerix l&auml;uft, im Telerix-Ordner ausf&uuml;hren (unter Windows in Git Bash):</p>
   <pre>./update.sh</pre>
   <p class="hint">Das Skript legt vorher eine Sicherung des Datenvolumes an, holt die neue Version,
      baut das Image neu und startet den Container. Laufende Anrufe werden dabei getrennt.</p>
   <p class="hint">Auf einem Linux-Server l&auml;sst sich hier auch ein Update-Knopf einschalten. Dazu dort einmal
      <i>sudo ./update-dienst.sh einrichten</i> ausf&uuml;hren.</p>
<?php endif; ?>
  </div>
 </div>
<?php endif; ?>

  </div>
</div>

<?php
   include(__DIR__ . '/../lib/layout/footer.php');
?>

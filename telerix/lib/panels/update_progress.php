<?php
/* Stand des Updates über den Knopf (Seite "Updates", wird nachgeladen) */
require_once __DIR__ . '/../update_wish.php';

$up = update_progress_text(update_progress(), update_wish_pending(), time());
?>
<?php if ($up !== null): ?>
   <p class="<?= $up['art'] === 'info' ? 'hint' : 'flash flash-' . h($up['art']) ?>"><?= h($up['text']) ?></p>
<?php if (update_wish_pending() && !update_running()): ?>
   <form action="update_cancel.php" method="POST">
     <?= csrf_field() ?>
     <button type="submit" class="w3-button w3-dark-gray">Update zur&uuml;cknehmen</button>
   </form>
<?php endif; ?>
<?php endif; ?>

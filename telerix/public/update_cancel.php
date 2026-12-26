<?php
   require(__DIR__ . '/../lib/checklogin.php');
   require_post_csrf();
   require_once __DIR__ . '/../lib/update_wish.php';

   if (update_wish_cancel()) {
      flash('ok', 'Das Update wurde zurückgenommen.');
   } else {
      flash('error', 'Das Update hat schon begonnen oder war nicht angefordert.');
   }
   redirect('update.php');

<?php
   /* Update-Knopf: hinterlegt nur den Wunsch, siehe lib/update_wish.php */
   require(__DIR__ . '/../lib/checklogin.php');
   require_post_csrf();
   require_once __DIR__ . '/../lib/update_wish.php';

   $error = update_wish_set();
   if ($error !== null) {
      flash('error', $error);
   }
   redirect('update.php');

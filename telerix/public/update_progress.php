<?php
   /* Stand des Updates für die regelmäßige Aktualisierung durch telerix.js.
      Zählt nicht als Bedienung (keine Verlängerung der Anmeldung). */
   require_once __DIR__ . '/../lib/auth.php';
   require_login(false);
   csrf_token();
   session_write_close();

   header('Content-Type: text/html; charset=UTF-8');
   header('Cache-Control: no-store');
   include __DIR__ . '/../lib/panels/update_progress.php';

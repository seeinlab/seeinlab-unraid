<?php
// POST handler for the settings form. Validates everything, then writes nix.cfg atomically.
require_once __DIR__ . '/nix.php';
header('Content-Type: text/html; charset=utf-8');
function nix_page($title, $body) {
  echo "<!doctype html><meta charset=utf-8><title>$title</title><body style='font-family:sans-serif'>$body</body>";
}
if ($_SERVER['REQUEST_METHOD'] !== 'POST') { http_response_code(405); exit; }
if (!nix_csrf_ok()) { http_response_code(403); nix_page('nix', 'Refused: bad CSRF token.'); exit; }
[$clean, $errors] = nix_validate($_POST);
if ($errors) {
  $items = '';
  foreach ($errors as $k => $msg) $items .= '<li><b>' . htmlspecialchars($k) . '</b>: ' . htmlspecialchars($msg) . '</li>';
  nix_page('nix', "<h3>Not saved</h3><ul>$items</ul><p><a href='/Settings/nix'>Back</a></p>");
  exit;
}
if (!nix_save($clean)) { http_response_code(500); nix_page('nix', 'Could not write the settings file.'); exit; }
header('Location: /Settings/nix?saved=1', true, 303);

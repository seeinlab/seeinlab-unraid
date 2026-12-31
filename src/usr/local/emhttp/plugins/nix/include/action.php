<?php
// POST handler for Start and Stop. Runs the scripts in the background and returns at once.
require_once __DIR__ . '/nix.php';
header('Content-Type: text/html; charset=utf-8');
if ($_SERVER['REQUEST_METHOD'] !== 'POST') { http_response_code(405); exit; }
if (!nix_csrf_ok()) { http_response_code(403); echo 'Refused: bad CSRF token.'; exit; }
$action = $_POST['action'] ?? '';
if (!in_array($action, ['start', 'stop'], true)) { http_response_code(400); echo 'Unknown action.'; exit; }
// The plugin's scripts live on the share at a fixed path. cfg BIN is not used here: it contains shell
// variables (BIN=$NIX_HOME/bin) that PHP does not expand.
$bin = '/mnt/user/system/nix/bin';
$script = $action === 'start' ? 'nix-up.sh' : 'nix-down.sh';
if (!is_executable("$bin/$script")) { http_response_code(500); echo "Not found: $bin/$script (reinstall the plugin)."; exit; }
$log = '/mnt/user/system/nix/log/ui.log';
$cmd = 'setsid nohup ' . escapeshellarg("$bin/$script") . ' >> ' . escapeshellarg($log) . ' 2>&1 < /dev/null &';
exec($cmd);
header('Location: /Settings/nix?' . ($action === 'start' ? 'started=1' : 'stopped=1'), true, 303);

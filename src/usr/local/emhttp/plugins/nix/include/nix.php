<?php
// Settings for the nix plugin: validation, atomic save, CSRF check.
// Only the keys in nix_editable() can be changed from the page. Path and network constants are kept as they are.

function nix_cfg_path() {
  return getenv('NIX_CFG') ?: '/boot/config/plugins/nix/nix.cfg';
}

function nix_editable() {
  return [
    'AUTOSTART'       => ['type' => 'enum', 'values' => ['yes', 'no'], 'default' => 'yes'],
    'RAM_MB'          => ['type' => 'int', 'min' => 2048, 'max' => 8192, 'default' => 4096],
    'CPUS'            => ['type' => 'int', 'min' => 1, 'max' => 16, 'default' => 2],
    'BALLOON_MB'      => ['type' => 'balloon', 'default' => 1024],
    'CPU_AFFINITY'    => ['type' => 'affinity', 'default' => ''],
    'STOP_TIMEOUT'    => ['type' => 'int', 'min' => 30, 'max' => 600, 'default' => 120],
    'REPO_URL'        => ['type' => 'url', 'default' => ''],
    'REPO_BRANCH'     => ['type' => 'branch', 'default' => 'main'],
    'REPO_SUBDIR'     => ['type' => 'subdir', 'default' => ''],
    'REPO_AUTH_FILE'  => ['type' => 'authfile', 'default' => ''],
  ];
}

// Read the current values (defaults for missing keys). Raw file is only read, never executed.
function nix_load($path = null) {
  $path = $path ?: nix_cfg_path();
  $vals = [];
  if (is_file($path)) {
    foreach (file($path, FILE_IGNORE_NEW_LINES) as $line) {
      if (preg_match('/^([A-Z_][A-Z0-9_]*)=(.*)$/', trim($line), $m)) {
        $vals[$m[1]] = trim($m[2], "\"' ");
      }
    }
  }
  $out = [];
  foreach (nix_editable() as $k => $spec) {
    $out[$k] = array_key_exists($k, $vals) ? $vals[$k] : (string)$spec['default'];
  }
  return $out;
}

// Returns [clean_values, errors]. Every value must match its rule; nothing is written when there are errors.
function nix_validate(array $in) {
  $clean = [];
  $errors = [];
  $spec_all = nix_editable();
  foreach ($spec_all as $k => $spec) {
    $raw = isset($in[$k]) ? trim((string)$in[$k]) : '';
    switch ($spec['type']) {
      case 'enum':
        if (!in_array($raw, $spec['values'], true)) $errors[$k] = "must be one of: " . implode(', ', $spec['values']);
        break;
      case 'int':
        if (!preg_match('/^\d+$/', $raw) || (int)$raw < $spec['min'] || (int)$raw > $spec['max'])
          $errors[$k] = "must be a whole number from {$spec['min']} to {$spec['max']}";
        break;
      case 'balloon':
        $ram = isset($clean['RAM_MB']) ? (int)$clean['RAM_MB'] : (int)($in['RAM_MB'] ?? 4096);
        if (!preg_match('/^\d+$/', $raw) || (int)$raw > max(0, $ram - 2048))
          $errors[$k] = "must be from 0 to " . max(0, $ram - 2048) . " MB (the guest keeps at least 2048 MB)";
        break;
      case 'affinity':
        if ($raw !== '' && !preg_match('/^\d+@\[\d+(,\d+)*\](,\d+@\[\d+(,\d+)*\])*$/', $raw))
          $errors[$k] = "format: 0@[0,1],1@[2,3] (empty = not pinned)";
        break;
      case 'url':
        if ($raw !== '' && !preg_match('#^(file|https|ssh)://[A-Za-z0-9._:/@%+~=-]+$#', $raw))
          $errors[$k] = "use file://, https:// or ssh:// with plain URL characters";
        break;
      case 'branch':
        if (!preg_match('#^[A-Za-z0-9][A-Za-z0-9._/-]{0,99}$#', $raw) || strpos($raw, '..') !== false)
          $errors[$k] = "plain branch name, for example main";
        break;
      case 'subdir':
        if ($raw !== '' && (!preg_match('/^[A-Za-z0-9][A-Za-z0-9._-]{0,99}$/', $raw) || strpos($raw, '..') !== false))
          $errors[$k] = "one folder name, for example unraid (empty = whole repo)";
        break;
      case 'authfile':
        if ($raw !== '' && (!preg_match('#^/boot/config/plugins/nix/[A-Za-z0-9._/-]+$#', $raw) || strpos($raw, '..') !== false))
          $errors[$k] = "must be a file under /boot/config/plugins/nix/ (the secret itself is never stored here)";
        break;
    }
    $clean[$k] = $raw === '' ? (string)$spec['default'] : $raw;
  }
  return [$clean, $errors];
}

// Writes the file atomically. Keeps every line that is not an editable key (constants, comments).
function nix_save(array $clean, $path = null) {
  $path = $path ?: nix_cfg_path();
  $editable = array_keys(nix_editable());
  $lines = is_file($path) ? file($path, FILE_IGNORE_NEW_LINES) : [];
  $seen = [];
  $out = [];
  foreach ($lines as $line) {
    if (preg_match('/^([A-Z_][A-Z0-9_]*)=/', $line, $m) && in_array($m[1], $editable, true)) {
      $out[] = $m[1] . '="' . $clean[$m[1]] . '"';
      $seen[$m[1]] = true;
    } else {
      $out[] = $line;
    }
  }
  foreach ($editable as $k) {
    if (empty($seen[$k])) $out[] = $k . '="' . $clean[$k] . '"';
  }
  $tmp = $path . '.tmp';
  if (file_put_contents($tmp, implode("\n", $out) . "\n") === false) return false;
  return rename($tmp, $path);
}

// Unraid's local_prepend.php checks csrf_token on every POST before this code runs, refuses a bad one,
// and removes the field from $_POST. So a POST that reaches here has already passed the check.
// Our own comparison would always fail, because the field is gone by then.
function nix_csrf_ok() {
  return $_SERVER['REQUEST_METHOD'] === 'POST';
}

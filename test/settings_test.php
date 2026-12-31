<?php
// Tests for the settings validation and the atomic save. Run: php test/settings_test.php
require_once __DIR__ . '/../src/usr/local/emhttp/plugins/nix/include/nix.php';

$pass = 0; $fail = 0;
function check($name, $cond) {
  global $pass, $fail;
  if ($cond) { $pass++; echo "PASS  $name\n"; } else { $fail++; echo "FAIL  $name\n"; }
}
function ok_input(array $over = []) {
  return array_merge(['AUTOSTART' => 'no', 'RAM_MB' => '4096', 'CPUS' => '2', 'BALLOON_MB' => '1024',
    'CPU_AFFINITY' => '', 'STOP_TIMEOUT' => '120', 'REPO_URL' => 'file:///mnt/user/system/nix/mirror/unraid-nix.git',
    'REPO_BRANCH' => 'main', 'REPO_AUTH_FILE' => ''], $over);
}

[$c, $e] = nix_validate(ok_input());
check('V1 defaults-like input passes', $e === [] && $c['RAM_MB'] === '4096');
[, $e] = nix_validate(ok_input(['RAM_MB' => '1024']));
check('V2 RAM below 2048 refused', isset($e['RAM_MB']));
[, $e] = nix_validate(ok_input(['RAM_MB' => '9000']));
check('V3 RAM above 8192 refused', isset($e['RAM_MB']));
[, $e] = nix_validate(ok_input(['RAM_MB' => '4096', 'BALLOON_MB' => '3000']));
check('V4 balloon may not leave the guest under 2048 MB', isset($e['BALLOON_MB']));
[, $e] = nix_validate(ok_input(['RAM_MB' => '4096', 'BALLOON_MB' => '2048']));
check('V5 balloon at RAM-2048 is allowed', $e === []);
[, $e] = nix_validate(ok_input(['CPUS' => '0']));
check('V6 zero vCPUs refused', isset($e['CPUS']));
[, $e] = nix_validate(ok_input(['CPU_AFFINITY' => '0@[0,1],1@[2,3]']));
check('V7 valid CPU affinity accepted', $e === []);
[, $e] = nix_validate(ok_input(['CPU_AFFINITY' => '0@[0,1]; rm -rf /']));
check('V8 CPU affinity with shell characters refused', isset($e['CPU_AFFINITY']));
[, $e] = nix_validate(ok_input(['REPO_URL' => 'https://x.example/repo.git; reboot']));
check('V9 repo URL with ; refused (it is sourced by bash)', isset($e['REPO_URL']));
[, $e] = nix_validate(ok_input(['REPO_URL' => 'git@example.com:repo.git']));
check('V10 scp-style URL refused (only file, https, ssh schemes)', isset($e['REPO_URL']));
[, $e] = nix_validate(ok_input(['REPO_BRANCH' => 'feat/../etc']));
check('V11 branch with .. refused', isset($e['REPO_BRANCH']));
[, $e] = nix_validate(ok_input(['REPO_AUTH_FILE' => '/boot/config/plugins/nix/../../etc/shadow']));
check('V12 auth file path traversal refused', isset($e['REPO_AUTH_FILE']));
[, $e] = nix_validate(ok_input(['REPO_AUTH_FILE' => '/etc/shadow']));
check('V13 auth file outside the plugin folder refused', isset($e['REPO_AUTH_FILE']));
[, $e] = nix_validate(ok_input(['REPO_AUTH_FILE' => '/boot/config/plugins/nix/repo.key']));
check('V14 auth file inside the plugin folder accepted', $e === []);
[, $e] = nix_validate(ok_input(['AUTOSTART' => 'maybe']));
check('V15 autostart must be yes or no', isset($e['AUTOSTART']));

// Save: constants and comments survive, edited keys are replaced, nothing is left half-written.
$dir = sys_get_temp_dir() . '/nix-settings-test-' . getmypid();
@mkdir($dir);
$path = "$dir/nix.cfg";
file_put_contents($path, "# keep me\nNIX_HOME=/mnt/user/system/nix\nBIN=\$NIX_HOME/bin\nRAM_MB=4096\nAUTOSTART=no\nTAP=nixtap0\n");
[$c, $e] = nix_validate(ok_input(['AUTOSTART' => 'yes', 'RAM_MB' => '6144', 'BALLOON_MB' => '1024']));
check('S1 validated input for save', $e === []);
check('S2 save returns true', nix_save($c, $path) === true);
$txt = file_get_contents($path);
check('S3 constants kept as written (BIN uses $NIX_HOME)', strpos($txt, 'BIN=$NIX_HOME/bin') !== false);
check('S4 comment kept', strpos($txt, '# keep me') !== false);
check('S5 edited key replaced', strpos($txt, 'AUTOSTART="yes"') !== false && strpos($txt, 'AUTOSTART=no') === false);
check('S6 new editable key appended', strpos($txt, 'STOP_TIMEOUT="120"') !== false);
check('S7 no temp file left behind', !file_exists("$path.tmp"));
$back = nix_load($path);
check('S8 reload gives the saved values', $back['RAM_MB'] === '6144' && $back['AUTOSTART'] === 'yes');
check('S9 saved file is valid bash that sets the same values',
  (int)trim(shell_exec('bash -c ' . escapeshellarg('. ' . escapeshellarg($path) . '; echo "$RAM_MB"'))) === 6144);
array_map('unlink', glob("$dir/*")); @rmdir($dir);

[, $e] = nix_validate(ok_input(['REPO_SUBDIR' => 'unraid']));
check('V16 REPO_SUBDIR unraid accepted', !isset($e['REPO_SUBDIR']));
[, $e] = nix_validate(ok_input(['REPO_SUBDIR' => '../etc']));
check('V17 REPO_SUBDIR with .. refused', isset($e['REPO_SUBDIR']));
[, $e] = nix_validate(ok_input(['REPO_SUBDIR' => 'a/b']));
check('V18 REPO_SUBDIR with a slash refused', isset($e['REPO_SUBDIR']));

echo "---\npassed: $pass  failed: $fail\n";
exit($fail ? 1 : 0);

// Live stop/start cycle of the Unraid array through the browser, then checks that the VM follows the array.
// Needs a logged-in Chromium on CDP (owner logs in once). Run only with the owner's go-ahead: it stops Docker and the containers on the host.
//   CDP=http://127.0.0.1:9333 HOST=root@unraid.example KEY=~/.ssh/unraid_key node test/live/cycle.js
const { chromium } = require('playwright-core');
const { execFileSync } = require('child_process');
const CDP = process.env.CDP || 'http://127.0.0.1:9333';
const HOST = process.env.HOST || 'root@unraid.example';
const KEY = process.env.KEY;
const ssh = (cmd) => execFileSync('ssh', ['-o', 'BatchMode=yes', '-i', KEY, HOST, cmd], { encoding: 'utf8' }).trim();
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
let pass = 0, fail = 0;
const check = (name, cond) => { cond ? pass++ : fail++; console.log(`${cond ? 'PASS' : 'FAIL'}  ${name}`); };
const state = () => ssh('echo "$(mdcmd status | sed -n s/^mdState=//p) $(ps -eo args | grep -c "[c]loud-hypervisor --kernel")"').split(' ');
async function waitFor(pred, ms) {
  const end = Date.now() + ms;
  while (Date.now() < end) { if (pred(state())) return true; await sleep(15000); }
  return false;
}
(async () => {
  if (!KEY) throw new Error('set KEY');
  const browser = await chromium.connectOverCDP(CDP);
  const page = browser.contexts()[0].pages().find((p) => p.url().includes(HOST.split('@')[1])) || await browser.contexts()[0].newPage();
  page.on('dialog', (d) => d.accept());
  await page.goto(`https://${HOST.split('@')[1]}/Main`, { waitUntil: 'domcontentloaded', timeout: 60000 });
  await sleep(3000);
  await page.locator('#stop-button').click({ timeout: 20000 });
  await sleep(3000);
  await page.evaluate(() => { const b = [...document.querySelectorAll('button, input[type=button]')].find((x) => x.offsetParent && /^proceed$/i.test((x.value || x.innerText || '').trim())); if (b) b.click(); });
  const stopped = await waitFor(([a, vm]) => a === 'STOPPED', 15 * 60 * 1000);
  check('array stops', stopped);
  check('VM off when the array is stopped', state()[1] === '0');
  await sleep(3000);
  await page.goto(`https://${HOST.split('@')[1]}/Main`, { waitUntil: 'domcontentloaded', timeout: 60000 });
  await sleep(3000);
  await page.locator('#cmdStart').click({ timeout: 20000 });
  const started = await waitFor(([a]) => a === 'STARTED', 15 * 60 * 1000);
  check('array starts', started);
  const vmUp = await waitFor(([a, vm]) => a === 'STARTED' && vm === '1', 10 * 60 * 1000);
  check('VM starts by itself with the array (AUTOSTART)', vmUp);
  if (process.env.CONTAINER) {
    const n = ssh(`docker ps --format "{{.Names}}" | grep -cx ${process.env.CONTAINER}`).trim();
    check(`container ${process.env.CONTAINER} up after the array start`, n === '1');
  }
  console.log(`---\npassed: ${pass}  failed: ${fail}`);
  await browser.close().catch(() => {});
  process.exit(fail ? 1 : 0);
})().catch((e) => { console.error('ERR', e.message); process.exit(1); });

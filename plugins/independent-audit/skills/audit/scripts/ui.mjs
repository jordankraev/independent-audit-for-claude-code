#!/usr/bin/env node
// audit/ui.mjs - part of /audit for Claude Code (audit-for-claude-code).
//
// The UI check: starts the app (or uses one already running), opens its pages in
// a headless Chrome, Edge, Brave or Chromium at desktop and phone size, and lists
// what's broken: pages that don't load, script and console errors, failed
// requests, broken images and links, blank pages and pages wider than a phone.
// It only looks: it never clicks, types or submits anything, and it doesn't
// follow links that look like they change something (log out, delete...).
// No packages needed: Node 18+ and a Chromium-based browser.
//
// Usage: node ui.mjs [--url <address>] [--pages /a,/b] [--max <n>]
//        node ui.mjs --install-browser    download a headless Chrome (~100 MB, once)
//        node ui.mjs --which              print the browser it would use
// Settings (optional), .claude/audit-ui.json:
//   { "start": "npm run dev", "url": "http://localhost:3000/", "pages": ["/pricing"],
//     "static": "public", "wait": 90, "max": 12 }
// Env:   AUDIT_BROWSER=<path>    use this browser
//        AUDIT_UI_TIMEOUT=300    seconds for the whole check
import { spawn, spawnSync, execFileSync } from 'node:child_process';
import fs from 'node:fs'; import os from 'node:os'; import path from 'node:path';
import http from 'node:http'; import net from 'node:net'; import { fileURLToPath } from 'node:url';

const say = s => process.stdout.write(s + '\n');
const sleep = ms => new Promise(r => setTimeout(r, ms));
const str = v => (typeof v === 'string' && v.trim() ? v.trim() : '');
// The last few lines of a program's output, without package-manager noise.
const tail = s => {
  const all = String(s).replace(/\x1b\[[0-9;]*[A-Za-z]/g, '').split('\n').map(l => l.trim()).filter(Boolean);
  const useful = all.filter(l => !/^(> |npm (ERR!|error|warn)|ELIFECYCLE|error Command failed|info Visit|\$ )/.test(l));
  return (useful.length ? useful : all).slice(-3).join(' / ').slice(0, 300);
};
const ARGS = {};
for (let i = 2; i < process.argv.length; i++) {
  const k = process.argv[i];
  if (k === '--install-browser') ARGS.install = true;
  else if (k === '--which') ARGS.which = true;
  else if (k.startsWith('--')) ARGS[k.slice(2)] = process.argv[++i] ?? '';
}
const HOME = os.homedir();
const CACHE = path.join(HOME, '.cache', 'audit-browser');
const SELF = fileURLToPath(import.meta.url);

if (ARGS.install) {
  say(`Downloading a headless Chrome into ${CACHE} (about 100 MB, once)...`);
  const win = process.platform === 'win32';
  const r = spawnSync(win ? 'npx.cmd' : 'npx', ['-y', '@puppeteer/browsers', 'install', 'chrome-headless-shell@stable', '--path', CACHE], { stdio: 'inherit', shell: win });
  process.exit(r.status === null ? 1 : r.status);
}

// --which: print the browser the check would use (nothing if none), and stop.
if (ARGS.which) { const b = findBrowser(); if (b) say(b); process.exit(b ? 0 : 1); }

// ---------- cleanup: whatever happens, stop what we started ----------
const cleanups = [];
let cleaned = false;
function cleanup() { if (cleaned) return; cleaned = true; for (const f of cleanups.reverse()) { try { f(); } catch {} } }
process.on('exit', cleanup);
for (const sig of ['SIGINT', 'SIGTERM', 'SIGHUP']) process.on(sig, () => { cleanup(); process.exit(130); });
// Signals the whole process group, even when the program we started has already
// exited: what it started (a server, a watcher) may still be running.
function killTree(child, signal = 'SIGKILL') {
  if (!child) return;
  if (process.platform === 'win32') {
    if (child.exitCode === null && !child.signalCode) try { spawnSync('taskkill', ['/pid', String(child.pid), '/T', '/F']); } catch {}
    return;
  }
  try { process.kill(-child.pid, signal); } catch {}
}
async function stopTree(child) {
  if (!child) return;
  if (child.exitCode === null && !child.signalCode) {
    const gone = new Promise(r => child.once('exit', r));
    killTree(child, 'SIGTERM');
    await Promise.race([gone, sleep(3000)]);
  }
  killTree(child, 'SIGKILL');
}
function skip(reason) { say(`STATUS: UI_SKIPPED (${reason})`); process.exit(0); }

if (typeof fetch !== 'function' || typeof AbortSignal.timeout !== 'function') skip('needs Node 18 or newer');
let ROOT;
try { ROOT = execFileSync('git', ['rev-parse', '--show-toplevel'], { encoding: 'utf8', stdio: ['ignore', 'pipe', 'ignore'] }).trim(); }
catch { say('STATUS: NOT_A_GIT_REPO'); process.exit(2); }
process.chdir(ROOT);
const OUT = path.resolve(execFileSync('git', ['rev-parse', '--git-path', 'audit-ui'], { encoding: 'utf8' }).trim());
fs.rmSync(OUT, { recursive: true, force: true });
fs.mkdirSync(OUT, { recursive: true });
fs.writeFileSync(path.join(OUT, 'problems.txt'), '');
fs.writeFileSync(path.join(OUT, 'checked.txt'), '');
const DEADLINE = Date.now() + (Number(process.env.AUDIT_UI_TIMEOUT) || 300) * 1000;

let CFG = {};
if (fs.existsSync('.claude/audit-ui.json')) {
  try { CFG = JSON.parse(fs.readFileSync('.claude/audit-ui.json', 'utf8')) || {}; }
  catch (e) { skip(`.claude/audit-ui.json isn't valid JSON: ${e.message}`); }
}

// ---------- the browser ----------
function isExe(p) { try { return fs.statSync(p).isFile() && (fs.accessSync(p, fs.constants.X_OK), true); } catch { return false; } }
function findIn(dir, names, depth) {
  let ents; try { ents = fs.readdirSync(dir, { withFileTypes: true }); } catch { return ''; }
  for (const e of ents) { const p = path.join(dir, e.name); if (!e.isDirectory() && names.includes(e.name) && isExe(p)) return p; }
  if (depth > 0) for (const e of ents) if (e.isDirectory()) { const f = findIn(path.join(dir, e.name), names, depth - 1); if (f) return f; }
  return '';
}
function findBrowser() {
  const env = str(process.env.AUDIT_BROWSER);
  if (env) return isExe(env) ? env : null;
  const c = [];
  if (process.platform === 'darwin') {
    for (const b of ['/Applications', path.join(HOME, 'Applications')]) c.push(
      `${b}/Google Chrome.app/Contents/MacOS/Google Chrome`, `${b}/Chromium.app/Contents/MacOS/Chromium`,
      `${b}/Microsoft Edge.app/Contents/MacOS/Microsoft Edge`, `${b}/Brave Browser.app/Contents/MacOS/Brave Browser`);
  } else if (process.platform === 'win32') {
    for (const b of [process.env.PROGRAMFILES, process.env['PROGRAMFILES(X86)'], process.env.LOCALAPPDATA].filter(Boolean)) c.push(
      `${b}\\Google\\Chrome\\Application\\chrome.exe`, `${b}\\Microsoft\\Edge\\Application\\msedge.exe`, `${b}\\BraveSoftware\\Brave-Browser\\Application\\brave.exe`);
  } else {
    for (const d of (process.env.PATH || '').split(path.delimiter)) for (const n of ['google-chrome', 'google-chrome-stable', 'chromium', 'chromium-browser', 'microsoft-edge', 'microsoft-edge-stable', 'brave-browser']) c.push(path.join(d, n));
  }
  for (const p of c) if (isExe(p)) return p;
  const names = ['chrome-headless-shell', 'chrome-headless-shell.exe', 'headless_shell', 'chrome', 'chrome.exe', 'Chromium'];
  for (const d of [CACHE, path.join(HOME, '.cache', 'ms-playwright'), path.join(HOME, 'Library', 'Caches', 'ms-playwright'), path.join(HOME, '.cache', 'puppeteer')]) {
    const f = findIn(d, names, 6); if (f) return f;
  }
  return '';
}

// Chrome DevTools Protocol over a pipe (--remote-debugging-pipe): no port, no packages.
class CDP {
  constructor(child) {
    this.id = 0; this.pending = new Map(); this.handlers = new Map(); this.w = child.stdio[3];
    this.w.on('error', () => {});
    let buf = Buffer.alloc(0);
    child.stdio[4].on('data', d => {
      buf = Buffer.concat([buf, d]);
      let i;
      while ((i = buf.indexOf(0)) >= 0) {
        let m = null; try { m = JSON.parse(buf.subarray(0, i).toString('utf8')); } catch {}
        buf = buf.subarray(i + 1);
        if (m) this.dispatch(m);
      }
    });
  }
  dispatch(m) {
    if (m.id !== undefined) { const p = this.pending.get(m.id); if (p) { this.pending.delete(m.id); p(m); } return; }
    const h = this.handlers.get(m.sessionId || ''); if (h) h(m.method, m.params || {});
  }
  send(method, params = {}, sessionId, ms = 15000) {
    return new Promise((res, rej) => {
      const id = ++this.id;
      const t = setTimeout(() => { this.pending.delete(id); rej(new Error(`${method} timed out`)); }, ms);
      this.pending.set(id, m => { clearTimeout(t); m.error ? rej(new Error(m.error.message)) : res(m.result || {}); });
      try { this.w.write(JSON.stringify(sessionId ? { id, method, params, sessionId } : { id, method, params }) + '\0'); }
      catch (e) { clearTimeout(t); this.pending.delete(id); rej(e); }
    });
  }
}

async function launch(bin) {
  const prof = fs.mkdtempSync(path.join(os.tmpdir(), 'audit-ui-'));
  const flags = ['--headless=new', '--remote-debugging-pipe', '--no-first-run', '--no-default-browser-check',
    '--disable-extensions', '--disable-background-networking', '--disable-sync', '--disable-default-apps',
    '--mute-audio', '--hide-scrollbars', '--disable-gpu', '--password-store=basic', '--use-mock-keychain',
    `--user-data-dir=${prof}`, 'about:blank'];
  if (process.platform === 'linux' && process.getuid && process.getuid() === 0) flags.unshift('--no-sandbox');
  const ch = spawn(bin, flags, { stdio: ['ignore', 'ignore', 'pipe', 'pipe', 'pipe'], detached: process.platform !== 'win32' });
  let err = '';
  ch.stderr.on('data', d => { err = (err + d).slice(-2000); });
  const ended = new Promise(r => { ch.on('exit', r); ch.on('error', e => { err += e.message; r(); }); });
  cleanups.push(() => { killTree(ch); try { fs.rmSync(prof, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 }); } catch {} });
  const cdp = new CDP(ch);
  const ver = await Promise.race([cdp.send('Browser.getVersion', {}, undefined, 30000).catch(() => null), ended.then(() => null)]);
  if (!ver) skip(`the browser didn't start (${bin}): ${tail(err) || 'no output'}`);
  return { cdp, ch, ver, prof, ended };
}

// ---------- the app ----------
const freePort = () => new Promise(r => { const s = net.createServer(); s.listen(0, '127.0.0.1', () => { const p = s.address().port; s.close(() => r(p)); }); });
async function reachable(u, ms = 3000) {
  try { const r = await fetch(u, { signal: AbortSignal.timeout(ms), redirect: 'manual' }); try { await r.body?.cancel(); } catch {} return true; }
  catch { return false; }
}
const MIME = { '.html': 'text/html; charset=utf-8', '.htm': 'text/html; charset=utf-8', '.css': 'text/css', '.js': 'text/javascript', '.mjs': 'text/javascript',
  '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.gif': 'image/gif',
  '.webp': 'image/webp', '.avif': 'image/avif', '.ico': 'image/x-icon', '.woff': 'font/woff', '.woff2': 'font/woff2', '.ttf': 'font/ttf',
  '.txt': 'text/plain', '.xml': 'application/xml', '.pdf': 'application/pdf', '.mp4': 'video/mp4', '.webm': 'video/webm', '.wasm': 'application/wasm' };
function serveStatic(dir) {
  const base = path.resolve(dir);
  return new Promise(res => {
    const s = http.createServer((q, r) => {
      let raw; try { raw = new URL(q.url, 'http://x').pathname; } catch { r.writeHead(400); return r.end(); }
      const p = safeDecode(raw);
      const f = path.join(base, p);
      if (f !== base && !f.startsWith(base + path.sep)) { r.writeHead(403); return r.end(); }
      try {
        if (!p.endsWith('/') && fs.statSync(f).isDirectory() && fs.existsSync(path.join(f, 'index.html'))) {
          r.writeHead(301, { location: raw + '/' + (q.url.includes('?') ? q.url.slice(q.url.indexOf('?')) : '') }); return r.end();
        }
      } catch {}
      for (const t of [f, f + '.html', path.join(f, 'index.html')]) {
        try {
          if (fs.statSync(t).isFile()) {
            r.writeHead(200, { 'content-type': MIME[path.extname(t).toLowerCase()] || 'application/octet-stream' });
            return q.method === 'HEAD' ? r.end() : fs.createReadStream(t).pipe(r);
          }
        } catch {}
      }
      r.writeHead(404, { 'content-type': 'text/html' }); r.end('<!doctype html><title>Not found</title><h1>Not found</h1>');
    });
    s.listen(0, '127.0.0.1', () => res(s));
    cleanups.push(() => s.close());
  });
}

async function startApp() {
  const given = str(ARGS.url) || (!str(CFG.start) ? str(CFG.url) : '');
  if (given) {
    let u; try { u = new URL(given); } catch { skip(`${given} isn't a web address`); }
    if (!(await reachable(u.href, 5000))) skip(`nothing answers at ${u.href} - start the app, or leave out the address and the check starts it`);
    return { url: u, how: 'already running' };
  }
  let cmd = str(CFG.start);
  if (!cmd && fs.existsSync('package.json')) {
    let pkg = {}; try { pkg = JSON.parse(fs.readFileSync('package.json', 'utf8')) || {}; } catch {}
    const s = ['dev', 'start', 'serve'].find(k => pkg.scripts && typeof pkg.scripts[k] === 'string');
    if (s) {
      const deps = Object.keys({ ...(pkg.dependencies || {}), ...(pkg.devDependencies || {}) }).length;
      if (deps && !fs.existsSync('node_modules') && !fs.existsSync('.pnp.cjs') && !fs.existsSync('.pnp.js')) skip("the project's packages aren't installed - run npm install (or pnpm, yarn or bun install) first");
      const pm = fs.existsSync('pnpm-lock.yaml') ? 'pnpm' : fs.existsSync('yarn.lock') ? 'yarn' : (fs.existsSync('bun.lockb') || fs.existsSync('bun.lock')) ? 'bun' : 'npm';
      cmd = `${pm} run ${s}`;
    }
  }
  if (!cmd) {
    for (const d of [str(CFG.static), '.', 'public', 'dist', 'site', 'docs', 'build', 'out'].filter(Boolean)) {
      if (fs.existsSync(path.join(d, 'index.html'))) {
        const s = await serveStatic(d);
        return { url: new URL(`http://127.0.0.1:${s.address().port}/`), how: `served the files in ${d === '.' ? 'the project folder' : d + '/'}` };
      }
    }
    skip('couldn\'t tell how to start the app - add a "start" command or a "url" to .claude/audit-ui.json');
  }
  const port = await freePort();
  const child = spawn(cmd, { shell: true, detached: process.platform !== 'win32', stdio: ['ignore', 'pipe', 'pipe'],
    env: { ...process.env, PORT: String(port), BROWSER: 'none', FORCE_COLOR: '0', NO_COLOR: '1' } });
  cleanups.push(() => killTree(child));
  let log = '', found = str(CFG.url), exited = false;
  const onData = d => {
    log = (log + d.toString()).slice(-8000);
    if (found) return;
    const m = log.replace(/\x1b\[[0-9;]*[A-Za-z]/g, '').match(/https?:\/\/(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\]):\d+[^\s'"<>]*/);
    if (m) found = m[0].replace(/[.,;:)\]]+$/, '').replace('0.0.0.0', 'localhost').replace(/\[::1?\]/, 'localhost');
  };
  child.stdout.on('data', onData); child.stderr.on('data', onData);
  child.on('exit', () => { exited = true; });
  const t0 = Date.now(), limit = t0 + (Number(CFG.wait) || 90) * 1000;
  while (Date.now() < limit) {
    if (exited) skip(`the app stopped before it was ready (${cmd}): ${tail(log) || 'no output'}`);
    const u = found || (Date.now() - t0 > 8000 ? `http://localhost:${port}/` : '');
    if (u && await reachable(u)) return { url: new URL(u), how: `started with: ${cmd}`, child };
    await sleep(500);
  }
  skip(`the app didn't answer within ${Math.round((limit - t0) / 1000)}s (${cmd})${found ? ' at ' + found : ''}: ${tail(log) || 'no output'}`);
}

// ---------- checking pages ----------
const PROBE = `(() => {
  const de = document.documentElement, b = document.body, W = de ? de.clientWidth : innerWidth;
  const over = de ? de.scrollWidth - W : 0;
  let widest = null, max = W + 2;
  if (over > 2 && b) for (const el of b.querySelectorAll('*')) { const r = el.getBoundingClientRect(); if (r.width > 0 && r.right > max) { max = r.right; widest = el; } }
  const name = el => el ? el.tagName.toLowerCase() + (el.id ? '#' + el.id : '') + (typeof el.className === 'string' && el.className.trim() ? '.' + el.className.trim().split(/\\s+/)[0] : '') : '';
  const imgs = [...document.images].filter(i => i.complete && i.naturalWidth === 0 && i.getAttribute('src') && !i.src.startsWith('data:')).map(i => i.currentSrc || i.src);
  const links = [...new Set([...document.querySelectorAll('a[href]')].map(a => a.href).filter(h => /^https?:/.test(h)))].slice(0, 300);
  return { href: location.href, over, widest: name(widest), imgs, links, text: b ? b.innerText.trim().length : 0,
    media: document.querySelectorAll('img,svg,canvas,video,iframe,picture').length };
})()`;

const SEV = { BLOCKER: 0, FIX: 1, NIT: 2 };
// Page text (console messages, addresses) can hold keys and tokens: never pass them on.
const redact = s => s
  .replace(/([?&;](code|session[a-z_]*|sig|signature|state|[a-z_]*token|key|auth[a-z_]*|password|otp)=)[^&#\s/]{8,}/gi, '$1[redacted]')
  .replace(/(^|[^A-Za-z0-9_])(sk-|sk_live_|sk_test_|rk_live_|rk_test_)[A-Za-z0-9_-]{8,}/g, '$1$2[redacted]')
  .replace(/(^|[^A-Za-z0-9_])(AKIA)[0-9A-Z]{16}/g, '$1$2[redacted]')
  .replace(/(^|[^A-Za-z0-9_])(AIza)[0-9A-Za-z_-]{30,}/g, '$1$2[redacted]')
  .replace(/(^|[^A-Za-z0-9_])(gh[pousr]_)[A-Za-z0-9]{20,}/g, '$1$2[redacted]')
  .replace(/(^|[^A-Za-z0-9_])(xox[abprs]-)[A-Za-z0-9-]{10,}/g, '$1$2[redacted]')
  .replace(/(^|[^A-Za-z0-9_])(re_)[A-Za-z0-9_]{20,}/g, '$1$2[redacted]')
  .replace(/eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}(\.[A-Za-z0-9_-]*)?/g, '[redacted]')
  .replace(/((api[_-]?key|secret|passw(or)?d|token|auth[_-]?key|code|session|sig(nature)?)[A-Za-z0-9_]*["']?\s*[:=]\s*["']?)[^"'\s&,;)]{8,}/gi, '$1[redacted]')
  .replace(/(:\/\/[^/:@\s]*:)[^@/\s]+@/g, '$1[redacted]@');
const safeDecode = k => { try { return decodeURIComponent(k); } catch { return k; } };
// Links the check never follows, because visiting them could change something.
// camelCase and _ count as word breaks.
// Strong verbs: risky anywhere in a word (/bulkdelete, /userdelete.php, /upvote).
const STRONG = 'delete|remove|destroy|unsubscribe|upvote|downvote|unfollow|unfavou?rite|unlike|vote-?(up|down)|add-?to-?(cart|basket|bag|wishlist|favou?rites)';
// Verbs: risky at the start of a word, also joined to more letters (/resetpassword).
const VERBS = 'read-?all|log-?(out|off)|sign-?(out|off)|cancel|reset|clear|approve|accept|reject|decline|confirm|archive|mark-?(all-?)?(as-?)?(read|unread|done)|verify|toggle|revoke|disable|enable|publish|activate|deactivate|purge|empty|undo|wipe|erase|restore|resend|trash|suspend|unsuspend';
// Either kind stops being risky when the rest of the word only makes it a noun or adjective.
const NOUNISH = '(s|es|d|ed|led|r|rs|er|ers|ing|ings|ling|ion|ions|tion|tions|ation|ations|lation|lations|ance|ances|ence|ment|ments|able|ability|al|als|ly|ry)';
// Short verbs: a whole path part, alone or joined to a typical object (/pay, /payinvoice,
// /favorite/5, /cart/add; not /paypal, /bank, /add-ons or a slug like /my-favorite-tools).
const SHORT = '(ban|block|kick|vote|pay|buy|add|like|follow|favou?rite|join)';
const OBJ = '-?(user|users|member|members|post|comment|item|items|order|invoice|account|now|all|it|bill|product|ticket|ip)';
// ...or after the thing it acts on (/poll_vote.php, /postLike, /cart_add.php).
const OWNER = '(cart|basket|bag|poll|post|comment|user|item|invoice|order|product|photo|video|review|answer|question|do)';
const RISKY = new RegExp(`(${STRONG})(?!${NOUNISH}(?![a-z]))|(^|[^a-z])(un|re)?(${VERBS})(?!${NOUNISH}(?![a-z]))|(^|[/?&=.])(un|re)?${SHORT}(${OBJ})?(?![a-z-])|(^|[/?&=.])${OWNER}-${SHORT}(?![a-z-])`);
const risky = k => RISKY.test(k.replace(/([a-z0-9])([A-Z])/g, '$1-$2').toLowerCase().replace(/_/g, '-'));
const SIGNIN = /(log[-_]?in|sign[-_]?in|auth)/i;

async function main() {
  const bin = findBrowser();
  if (bin === null) skip(`AUDIT_BROWSER is set to ${process.env.AUDIT_BROWSER}, but there's no browser there`);
  if (!bin) skip(`no Chrome, Edge, Brave or Chromium found - install one, or run once: node "${SELF}" --install-browser`);
  const app = await startApp();
  const ORIGIN = app.url.origin, START_URL = app.url.pathname + app.url.search;
  const { cdp, ch, ver, ended } = await launch(bin);
  const major = ((ver.product || '').match(/\/(\d+)/) || [])[1] || '120';
  const DESK = { name: 'desktop', w: 1280, h: 800, dpr: 1, mobile: false, ua: (ver.userAgent || '').replace('HeadlessChrome', 'Chrome') };
  const PHONE = { name: 'phone', w: 390, h: 844, dpr: 2, mobile: true,
    ua: `Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/${major}.0.0.0 Mobile Safari/537.36` };

  const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
  const { sessionId: S } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
  let rec = null; const waiters = [];
  cdp.handlers.set(S, (m, p) => {
    for (const w of [...waiters]) if (w.method === m) { waiters.splice(waiters.indexOf(w), 1); w.res(p); }
    if (m === 'Page.javascriptDialogOpening') cdp.send('Page.handleJavaScriptDialog', { accept: false }, S).catch(() => {});
    const r = rec; if (!r) return;
    if (m === 'Network.requestWillBeSent') {
      r.req.set(p.requestId, { url: p.request.url, type: p.type || '', doc: p.type === 'Document' && p.frameId === MAIN });
      // Everything is waited for (up to the settle window), except live connections
      // that never finish by design.
      if (!/^(EventSource|WebSocket|Ping|CSPViolationReport)$/.test(p.type || '')) r.inflight.add(p.requestId);
      r.last = Date.now();
    }
    else if (m === 'Network.responseReceived') {
      if (p.type === 'Document' && p.frameId === MAIN) r.docs.set(p.requestId, { status: p.response.status, url: p.response.url });
      else if (p.response.status >= 400 && p.response.status !== 401 && p.response.status !== 403) r.failed.push({ url: p.response.url, what: String(p.response.status) });
    } else if (m === 'Network.loadingFinished') { r.inflight.delete(p.requestId); r.last = Date.now(); }
    else if (m === 'Network.loadingFailed') {
      r.inflight.delete(p.requestId); r.last = Date.now();
      const q = r.req.get(p.requestId);
      if (q && !q.doc && !p.canceled && !/ERR_ABORTED|ERR_BLOCKED_BY_CLIENT/.test(p.errorText || '')) r.failed.push({ url: q.url, what: (p.errorText || 'failed').replace(/^net::/, '') });
    } else if (m === 'Runtime.consoleAPICalled' && (p.type === 'error' || p.type === 'assert')) {
      r.console.push((p.args || []).map(a => a.value !== undefined ? (typeof a.value === 'string' ? a.value : JSON.stringify(a.value)) : (a.description || '')).join(' '));
    } else if (m === 'Runtime.exceptionThrown') {
      const d = p.exceptionDetails || {}; r.exceptions.push(((d.exception && d.exception.description) || d.text || 'error').split('\n')[0]);
    }
  });
  const waitFor = (method, ms) => new Promise(res => {
    const w = { method, res }; waiters.push(w);
    setTimeout(() => { const i = waiters.indexOf(w); if (i >= 0) { waiters.splice(i, 1); res(null); } }, ms);
  });
  for (const d of ['Page', 'Runtime', 'Network']) await cdp.send(`${d}.enable`, {}, S);
  await cdp.send('Browser.setDownloadBehavior', { behavior: 'deny' }).catch(() => {});
  const MAIN = (await cdp.send('Page.getFrameTree', {}, S)).frameTree.frame.id;

  async function visit(url, vp, timeout) {
    const r = { req: new Map(), docs: new Map(), inflight: new Set(), failed: [], console: [], exceptions: [], last: Date.now() };
    rec = r;
    await cdp.send('Emulation.setDeviceMetricsOverride', { width: vp.w, height: vp.h, deviceScaleFactor: vp.dpr, mobile: vp.mobile }, S);
    await cdp.send('Emulation.setTouchEmulationEnabled', { enabled: vp.mobile }, S);
    await cdp.send('Emulation.setUserAgentOverride', { userAgent: vp.ua }, S);
    const loaded = waitFor('Page.loadEventFired', timeout);
    let nav;
    try { nav = await cdp.send('Page.navigate', { url, frameId: MAIN }, S, timeout); }
    catch { r.navError = `no answer within ${Math.round(timeout / 1000)}s`; return r; }
    if (nav.errorText) { r.navError = nav.errorText.replace(/^net::/, ''); return r; }
    r.slow = !(await loaded);
    const until = Date.now() + 6000;
    while (Date.now() < until && !(r.inflight.size === 0 && Date.now() - r.last > 500)) await sleep(100);
    // Unfinished: the page's own files are still loading. A fetch still open after the
    // settle window is taken to be long polling, not a reason to call the page unchecked.
    r.unsettled = [...r.inflight].some(id => /^(Document|Stylesheet|Image|Media|Font|Script)$/.test((r.req.get(id) || {}).type || ''));
    const d = r.docs.get(nav.loaderId); if (d) { r.status = d.status; r.finalUrl = d.url; }
    try { r.dom = (await cdp.send('Runtime.evaluate', { expression: PROBE, returnByValue: true }, S, 10000)).result.value; } catch {}
    return r;
  }
  async function shot(file, vp) {
    try {
      const opts = { format: 'jpeg', quality: 70 };
      if (vp.mobile) {
        const ev = await cdp.send('Runtime.evaluate', { expression: 'Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0)', returnByValue: true }, S);
        const h = Number(ev.result && ev.result.value) || vp.h;
        Object.assign(opts, { captureBeyondViewport: true, clip: { x: 0, y: 0, width: vp.w, height: Math.max(vp.h, Math.min(h, 2400)), scale: 1 / vp.dpr } });
      }
      const s = await cdp.send('Page.captureScreenshot', opts, S, 20000);
      fs.writeFileSync(file, Buffer.from(s.data, 'base64')); return true;
    } catch { return false; }
  }

  const keyOf = u => redact(u.pathname + u.search).replace(/\|/g, '%7C').replace(/`/g, '%60');
  const START = keyOf(app.url);
  const pageLike = u => !/\.[a-z0-9]{1,5}$/i.test(u.pathname) || /\.(html?|php|aspx?|jsp)$/i.test(u.pathname);
  const MAX = Math.max(1, Math.min(Number(ARGS.max) || Number(CFG.max) || 12, 40));
  const pages = new Map();          // key -> { url, from: 'listed' | the page that links to it }
  for (const p of [START_URL, ...(Array.isArray(CFG.pages) ? CFG.pages : []), ...str(ARGS.pages).split(',')]) {
    if (typeof p !== 'string' || !p.trim()) continue;
    let u; try { u = new URL(p.trim(), ORIGIN); } catch { continue; }
    if (u.origin !== ORIGIN) continue;
    u.hash = ''; if (!pages.has(keyOf(u))) pages.set(keyOf(u), { url: u, from: 'listed', refs: new Set() });
  }
  const problems = new Map();
  const clean = s => redact(String(s).split(ORIGIN).join('').replace(/https?:\/\/(localhost|127\.0\.0\.1)(:\d+)?/g, ''))
    .replace(/[|`\r\n\t]+/g, ' ').replace(/\s+/g, ' ').trim().slice(0, 200);
  function problem(sev, kind, page, summary, vp) {
    summary = clean(summary); const k = [sev, kind, page, summary].join('|');
    const p = problems.get(k) || { sev, kind, page, summary, vps: new Set() };
    if (vp) p.vps.add(vp); problems.set(k, p);
  }
  const others = new Set(); let otherN = 0;
  const other = u => { otherN++; others.add(u.host); };
  const done = [], skipped = [], attempted = new Set(), shots = [], notChecked = [];
  const partial = new Set();   // pages where some check didn't run: findings there stay open
  const notPage = new Set();   // links that download a file: checked with a plain request
  const broken = new Map();    // broken link -> summary; reported at the first page (by name) linking to it
  const brokenLink = (k, msg) => broken.set(k, msg);
  const riskySkipped = new Set();  // links not followed because they look like they change something
  const slug = k => (k === '/' ? 'home' : k.replace(/^\/+|\/+$/g, '').replace(/[^a-zA-Z0-9]+/g, '-').slice(0, 60)) || 'home';
  const usedSlugs = new Set();
  let first = true;

  function judge(key, from, vp, r) {
    const home = key === START, via = from !== 'listed' ? from : null;
    if (r.navError) {
      if (/ERR_ABORTED/.test(r.navError)) {      // a download, not a page: checked like a file link
        if (via) notPage.add(key); else skipped.push(`${key} (downloads a file, not a page)`);
        return false;
      }
      if (via) brokenLink(key, `Link to ${key} doesn't load`);
      else problem(home ? 'BLOCKER' : 'FIX', 'broken-flow', key, `Page doesn't load (${r.navError})`, vp.name);
      return false;
    }
    const st = r.status || 0; let fin = null; try { fin = r.finalUrl && new URL(r.finalUrl); } catch {}
    if (fin && fin.origin !== ORIGIN) { skipped.push(`${key} (goes to another site, ${fin.host})`); return false; }
    let now = null; try { now = r.dom && r.dom.href && new URL(r.dom.href); } catch {}
    if (now && now.origin !== ORIGIN) {
      skipped.push(`${key} (${/^https?:$/.test(now.protocol) ? `goes to another site, ${now.host}` : "sends visitors to an address that doesn't load"})`);
      return false;
    }
    if (st === 401 || st === 403 || (fin && fin.origin === ORIGIN && keyOf(fin) !== key && SIGNIN.test(fin.pathname) && !SIGNIN.test(key))) {
      skipped.push(`${key} (${st === 401 || st === 403 ? `needs sign-in, ${st}` : 'redirected to sign-in'})`); return false;
    }
    if (st >= 500) { problem(home ? 'BLOCKER' : 'FIX', 'broken-flow', key, `Server error ${st}`, vp.name); return false; }
    if (st === 404 || st === 410) {
      if (via) brokenLink(key, `Link to ${key} is broken (${st})`);
      else problem(home ? 'BLOCKER' : 'FIX', 'broken-flow', key, `Page not found (${st})`, vp.name);
      return false;
    }
    if (r.slow) problem('FIX', 'performance', key, "Page didn't finish loading within the time limit", vp.name);
    if (r.slow || r.unsettled) partial.add(key);
    if (new Set(r.exceptions).size > 3 || new Set(r.console).size > 3) partial.add(key);
    for (const e of [...new Set(r.exceptions)].slice(0, 3)) problem('FIX', 'error-handling', key, `Script error: ${e}`, vp.name);
    for (const e of [...new Set(r.console)].slice(0, 3)) problem('NIT', 'error-handling', key, `Console error: ${e}`, vp.name);
    for (const f of r.failed) {
      let u; try { u = new URL(f.url); } catch { continue; }
      if (u.origin !== ORIGIN) { other(u); continue; }
      if (u.pathname === '/favicon.ico') continue;
      problem('FIX', 'broken-flow', key, `Request failed: ${f.what} ${u.pathname}`, vp.name);
    }
    if (!r.dom) partial.add(key);
    if (r.dom) {
      for (const s of r.dom.imgs) {
        let u; try { u = new URL(s); } catch { continue; }
        if (u.origin !== ORIGIN) { other(u); continue; }
        if (!r.failed.some(f => f.url === s)) problem('FIX', 'broken-flow', key, `Image doesn't load: ${u.pathname}`, vp.name);
      }
      if (vp.mobile && r.dom.over > 2) problem('FIX', 'layout', key, `Page scrolls sideways on a phone${r.dom.widest ? ` (widest: ${r.dom.widest})` : ''}`, vp.name);
      if (r.dom.text === 0 && r.dom.media === 0) problem('FIX', 'broken-flow', key, 'Page is blank (nothing shown)', vp.name);
      for (const h of r.dom.links) {
        let u; try { u = new URL(h); } catch { continue; }
        if (u.origin !== ORIGIN) continue;
        u.hash = ''; const k = keyOf(u);
        if (risky(k) || risky(safeDecode(k))) { riskySkipped.add(k); continue; }
        if (pages.has(k)) { pages.get(k).refs.add(key); continue; }
        if (pages.size >= 400) { partial.add(key); continue; }
        pages.set(k, { url: u, from: key, refs: new Set([key]) });
      }
    }
    return true;
  }

  for (let i = 0; ; i++) {
    const keys = [...pages.keys()].filter(k => pageLike(pages.get(k).url));
    if (i >= keys.length) break;
    const key = keys[i], { url, from } = pages.get(key);
    if (i >= MAX || Date.now() > DEADLINE - 60000) { if (from === 'listed') notChecked.push(key); continue; }
    attempted.add(key);
    let ok = true;
    for (const vp of [DESK, PHONE]) {
      const left = DEADLINE - Date.now() - 40000;
      if (left < 5000) {                // out of time: listed pages are named, found links get a plain check
        if (vp === DESK) { ok = false; attempted.delete(key); if (from === 'listed') notChecked.push(key); }
        else partial.add(key);          // desktop was checked: listed under PARTLY CHECKED
        break;
      }
      const r = await visit(url.href, vp, Math.min(first ? 60000 : 20000, left)); first = false;
      if (!judge(key, from, vp, r)) { ok = false; break; }
      let s = `${vp.name}-${slug(key)}`; while (usedSlugs.has(s)) s += '-2'; usedSlugs.add(s);
      const file = path.join(OUT, `${s}.jpg`);
      if (DEADLINE - Date.now() > 45000 && await shot(file, vp)) shots.push({ vp: vp.name, key, file });
    }
    rec = null;
    if (ok) done.push(key);
  }

  // Links not visited as pages (past the page limit, or files): one request each.
  const toCheck = [...pages.entries()].filter(([k, v]) => v.from !== 'listed' && (!attempted.has(k) || notPage.has(k)));
  let linkN = 0;
  for (const [k, v] of toCheck.slice(40)) for (const f of v.refs || [v.from]) partial.add(f);
  for (const [k, v] of toCheck.slice(0, 40)) {
    if (Date.now() > DEADLINE - 15000) { for (const f of v.refs || [v.from]) partial.add(f); continue; }
    linkN++;
    let st = 0;
    try {
      let res = await fetch(v.url.href, { method: 'HEAD', redirect: 'follow', signal: AbortSignal.timeout(8000) });
      if (res.status === 405 || res.status === 501) res = await fetch(v.url.href, { redirect: 'follow', signal: AbortSignal.timeout(8000) });
      st = res.status; try { await res.body?.cancel(); } catch {}
    } catch { st = -1; }
    if (st === -1) brokenLink(k, `Link to ${k} doesn't load`);
    else if (st >= 400 && st !== 401 && st !== 403) brokenLink(k, `Link to ${k} is broken (${st})`);
  }
  for (const [k, msg] of broken) {
    const e = pages.get(k), refs = e && e.refs ? [...e.refs].sort() : [];
    problem('FIX', 'broken-flow', refs[0] || (e && e.from) || START, msg);
  }

  // Stop the browser and the app before reporting.
  rec = null;
  await cdp.send('Browser.close', {}, undefined, 3000).catch(() => {});
  if (!(await Promise.race([ended.then(() => true), sleep(3000).then(() => false)]))) killTree(ch);
  if (app.child) await stopTree(app.child);

  const lines = [...problems.values()]
    .sort((a, b) => SEV[a.sev] - SEV[b.sev] || a.page.localeCompare(b.page) || a.summary.localeCompare(b.summary))
    .map(p => `${p.sev}|${p.kind}|ui:${p.page}${p.vps.size ? ` (${['desktop', 'phone'].filter(v => p.vps.has(v)).join(' + ')})` : ''}|${p.summary}`);
  fs.writeFileSync(path.join(OUT, 'problems.txt'), lines.map(l => l + '\n').join(''));
  fs.writeFileSync(path.join(OUT, 'checked.txt'), done.filter(k => !partial.has(k)).map(k => k + '\n').join(''));

  say('== UI CHECK ==');
  say(`APP: ${app.url.href} (${app.how})`);
  say(`BROWSER: ${ver.product || 'unknown'} (${bin})`);
  say(`CHECKED: ${done.length} page(s) at desktop (1280px) and phone (390px)${done.length ? ': ' + done.join('  ') : ''}`);
  if (linkN) say(`LINKS: ${linkN} more link(s) checked${toCheck.length > linkN ? `, ${toCheck.length - linkN} not checked (limit)` : ''}`);
  if (skipped.length) say(`SKIPPED: ${skipped.join('; ')}`);
  const part = done.filter(k => partial.has(k));
  if (part.length) say(`PARTLY CHECKED (some checks didn't run; earlier findings there stay open): ${part.join('  ')}`);
  if (riskySkipped.size) say(`NOT FOLLOWED (look like they change something): ${[...riskySkipped].slice(0, 6).join('  ')}${riskySkipped.size > 6 ? `  +${riskySkipped.size - 6} more` : ''}`);
  if (notChecked.length) say(`NOT CHECKED (page or time limit): ${notChecked.join('  ')}`);
  if (otherN) say(`OTHER SITES: ${otherN} request(s) to other sites failed (${[...others].slice(0, 5).join(', ')}) - not counted; can be this computer's network`);
  const ph = shots.filter(s => s.vp === 'phone');
  if (ph.length) { say('SCREENSHOTS (phone, full page):'); for (const s of ph) say(`  ${s.key}  ${s.file}`); }
  if (shots.length > ph.length) say(`SCREENSHOTS (desktop, first screen): ${path.join(OUT, 'desktop-*.jpg')}`);
  say(`PROBLEMS: ${lines.length}`);
  for (const l of lines) say(`  ${l}`);
  say(`FILES: ${path.join(OUT, 'problems.txt')} ${path.join(OUT, 'checked.txt')}`);
  if (!done.length && !lines.length) say(`STATUS: UI_SKIPPED (no page could be checked${skipped.length ? ' - every page needs sign-in' : ''})`);
  else say(lines.length ? `STATUS: UI_PROBLEMS ${lines.length}` : 'STATUS: UI_CLEAN');
  cleanup();
  process.exit(0);
}

main().catch(e => {
  const st = String((e && e.stack) || e).split('\n'), frame = (st.find(l => /^\s*at /.test(l)) || '').trim();
  say(`STATUS: UI_SKIPPED (the check failed: ${String((e && e.message) || st[0]).slice(0, 200)}${frame ? ' ' + frame.slice(0, 120) : ''})`);
  process.exit(0);
});

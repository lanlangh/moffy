#!/usr/bin/env node
// 汎用の道具：HTML のページを Chrome（画面なし）で1コマずつ撮って、PNG の連番にする。
// どの動画でも使い回せる。ページ側の約束は3つだけ。
//   window.__ready === true        … 画像やフォントの読み込みが終わった合図
//   window.renderFrame(t)          … 時刻 t（秒）の絵にする。Promise を返してもよい
//   window.samplesFor(t)（任意）   … そのコマを何回に分けて撮るか（動きのぼかし用）
//
// 動きのぼかし：1コマを samples 回に分けて撮り、平均する（カメラのシャッターと同じ理屈）。
// 速く動く物が、カクカクせずに流れて見える。
//
// 使い方（例）
//   node render.mjs --page docs/marketing/posts/004/scene.html --out C:/tmp/frames --from 0 --to 300
//   node render.mjs --page ... --stills 0,1.2,2.9 --out C:/tmp/stills        （時刻を指定して静止画だけ）
import http from 'node:http';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import zlib from 'node:zlib';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const A = parseArgs(process.argv.slice(2));
const W = +A.w || 1080, H = +A.h || 1920, FPS = +A.fps || 30;
const SHUTTER = A.shutter !== undefined ? +A.shutter : 0.5;   // 0.5 = シャッター180度
const SAMPLES = +A.samples || 8;
const OUT = path.resolve(A.out || 'frames');
const ROOT = path.resolve(A.root || findRepoRoot());
const PAGE = (A.page || 'docs/marketing/posts/004/scene.html').replace(/\\/g, '/');
const QUERY = A.query ? '?' + A.query : '';
const CHROME = A.chrome || process.env.CHROME_PATH || 'C:/Program Files/Google/Chrome/Application/chrome.exe';

function parseArgs(v) { const o = {}; for (let i = 0; i < v.length; i++) if (v[i].startsWith('--')) { const k = v[i].slice(2); o[k] = (v[i + 1] && !v[i + 1].startsWith('--')) ? v[++i] : true; } return o; }
function findRepoRoot() { let d = path.dirname(fileURLToPath(import.meta.url)); for (let i = 0; i < 8; i++) { if (fs.existsSync(path.join(d, '.git'))) return d; d = path.dirname(d); } return process.cwd(); }
const sleep = ms => new Promise(r => setTimeout(r, ms));

// ---- 1. ページと画像を配る、小さなサーバー（このパソコンの中だけ）----
const MIME = { '.html': 'text/html; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8', '.css': 'text/css; charset=utf-8', '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.svg': 'image/svg+xml', '.ttf': 'font/ttf', '.otf': 'font/otf', '.woff2': 'font/woff2', '.json': 'application/json' };
// --mount 名前=フォルダ で、リポジトリの外のフォルダ（フォントなど）も /@名前/ で配れる
const MOUNTS = {};
for (const m of String(A.mount || '').split(',').filter(Boolean)) { const i = m.indexOf('='); MOUNTS[m.slice(0, i)] = path.resolve(m.slice(i + 1)); }
const server = http.createServer((req, res) => {
  try {
    let p = decodeURIComponent(new URL(req.url, 'http://x').pathname);
    let base = ROOT;
    const mm = p.match(/^\/@([^/]+)\/(.*)$/);
    if (mm && MOUNTS[mm[1]]) { base = MOUNTS[mm[1]]; p = '/' + mm[2]; }
    const f = path.normalize(path.join(base, p));
    if (!f.startsWith(base)) { res.writeHead(403); return res.end(); }
    if (!fs.existsSync(f) || fs.statSync(f).isDirectory()) { res.writeHead(404); return res.end('not found'); }
    res.writeHead(200, { 'Content-Type': MIME[path.extname(f).toLowerCase()] || 'application/octet-stream', 'Cache-Control': 'no-store' });
    fs.createReadStream(f).pipe(res);
  } catch (e) { res.writeHead(500); res.end(String(e)); }
});
await new Promise(r => server.listen(0, '127.0.0.1', r));
const PORT = server.address().port;

// ---- 2. Chrome を画面なしで起動して、操作用の口につなぐ ----
const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'render-chrome-'));
const chrome = spawn(CHROME, [
  '--headless=new', '--remote-debugging-port=0', `--user-data-dir=${profile}`,
  `--window-size=${W},${H}`, '--hide-scrollbars', '--mute-audio', '--force-device-scale-factor=1',
  '--force-color-profile=srgb', '--no-first-run', '--no-default-browser-check',
  '--disable-background-timer-throttling', '--disable-renderer-backgrounding', '--disable-backgrounding-occluded-windows',
  '--disable-extensions', '--disable-sync', '--disable-features=Translate,MediaRouter',
  'about:blank',
], { stdio: 'ignore' });
let cleaned = false;
function cleanup() { if (cleaned) return; cleaned = true; try { chrome.kill(); } catch { } try { server.close(); } catch { } setTimeout(() => { try { fs.rmSync(profile, { recursive: true, force: true }); } catch { } }, 300); }
process.on('exit', cleanup); process.on('SIGINT', () => { cleanup(); process.exit(1); });

let dport = null;
for (let i = 0; i < 100 && !dport; i++) { await sleep(100); try { dport = +fs.readFileSync(path.join(profile, 'DevToolsActivePort'), 'utf8').split('\n')[0]; } catch { } }
if (!dport) { console.error('Chrome を起動できませんでした'); cleanup(); process.exit(1); }
const targets = await (await fetch(`http://127.0.0.1:${dport}/json/list`)).json();
const target = targets.find(t => t.type === 'page');
const ws = new WebSocket(target.webSocketDebuggerUrl);
await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; });
let seq = 0; const pending = new Map(); const logs = [];
ws.onmessage = ev => {
  const m = JSON.parse(ev.data);
  if (m.id && pending.has(m.id)) { const { r, j } = pending.get(m.id); pending.delete(m.id); m.error ? j(new Error(m.error.message)) : r(m.result); }
  else if (m.method === 'Runtime.consoleAPICalled') logs.push(m.params.args.map(a => a.value ?? a.description ?? '').join(' '));
  else if (m.method === 'Runtime.exceptionThrown') logs.push('例外: ' + (m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text));
};
const cdp = (method, params = {}) => new Promise((r, j) => { const id = ++seq; pending.set(id, { r, j }); ws.send(JSON.stringify({ id, method, params })); });
async function evalJS(expr) {
  const r = await cdp('Runtime.evaluate', { expression: expr, awaitPromise: true, returnByValue: true });
  if (r.exceptionDetails) throw new Error('ページの中でエラー: ' + (r.exceptionDetails.exception?.description || r.exceptionDetails.text));
  return r.result.value;
}

await cdp('Runtime.enable'); await cdp('Page.enable');
await cdp('Emulation.setDeviceMetricsOverride', { width: W, height: H, deviceScaleFactor: 1, mobile: false });
await cdp('Page.navigate', { url: `http://127.0.0.1:${PORT}/${PAGE}${QUERY}` });
let ready = false;
for (let i = 0; i < 300 && !ready; i++) { await sleep(100); try { ready = await evalJS('window.__ready === true'); } catch { } }
if (!ready) { console.error('ページの準備が終わりませんでした\n' + logs.join('\n')); cleanup(); process.exit(1); }

// ---- 3. PNG を読む（外部の部品を使わず、zlib だけで）----
function decodePNG(buf) {
  let p = 8, w = 0, h = 0, ct = 0, bd = 0; const idat = [];
  while (p < buf.length) {
    const len = buf.readUInt32BE(p), type = buf.toString('latin1', p + 4, p + 8), d = buf.subarray(p + 8, p + 8 + len);
    if (type === 'IHDR') { w = d.readUInt32BE(0); h = d.readUInt32BE(4); bd = d[8]; ct = d[9]; }
    else if (type === 'IDAT') idat.push(d); else if (type === 'IEND') break;
    p += 12 + len;
  }
  const ch = ct === 6 ? 4 : ct === 2 ? 3 : 0;
  if (!ch || bd !== 8) throw new Error('未対応のPNG形式 ct=' + ct + ' bd=' + bd);
  const raw = zlib.inflateSync(idat.length === 1 ? idat[0] : Buffer.concat(idat));
  const st = w * ch, out = new Uint8Array(h * st);
  for (let y = 0; y < h; y++) {
    const f = raw[y * (st + 1)], s = y * (st + 1) + 1, o = y * st, up = o - st;
    if (f === 0) out.set(raw.subarray(s, s + st), o);
    else if (f === 1) { for (let x = 0; x < st; x++) out[o + x] = (raw[s + x] + (x >= ch ? out[o + x - ch] : 0)) & 255; }
    else if (f === 2) { for (let x = 0; x < st; x++) out[o + x] = (raw[s + x] + (y ? out[up + x] : 0)) & 255; }
    else if (f === 3) { for (let x = 0; x < st; x++) out[o + x] = (raw[s + x] + (((x >= ch ? out[o + x - ch] : 0) + (y ? out[up + x] : 0)) >> 1)) & 255; }
    else if (f === 4) {
      for (let x = 0; x < st; x++) {
        const a = x >= ch ? out[o + x - ch] : 0, b = y ? out[up + x] : 0, c = (x >= ch && y) ? out[up + x - ch] : 0;
        const pp = a + b - c, pa = Math.abs(pp - a), pb = Math.abs(pp - b), pc = Math.abs(pp - c);
        out[o + x] = (raw[s + x] + (pa <= pb && pa <= pc ? a : pb <= pc ? b : c)) & 255;
      }
    } else throw new Error('PNGのフィルタが不正 ' + f);
  }
  return { w, h, ch, data: out };
}
async function shot(t) {
  await evalJS(`Promise.resolve(window.renderFrame(${t}))`);
  const r = await cdp('Page.captureScreenshot', { format: 'png', optimizeForSpeed: true });
  return Buffer.from(r.data, 'base64');
}

fs.mkdirSync(OUT, { recursive: true });

// ---- 4a. 静止画だけ撮る（見た目を確かめるとき）----
if (A.stills) {
  for (const s of String(A.stills).split(',')) {
    const t = +s; const png = await shot(t);
    const name = path.join(OUT, `still_${t.toFixed(3).replace('.', '_')}.png`);
    fs.writeFileSync(name, png); console.log(name);
  }
  if (logs.length) console.log('--- ページのログ ---\n' + logs.join('\n'));
  cleanup(); process.exit(0);
}

// ---- 4b. 連番を撮る（1コマを何回かに分けて撮り、平均する）----
const dur = await evalJS('window.DURATION || 10');
const F0 = +A.from || 0, F1 = A.to !== undefined ? +A.to : Math.round(dur * FPS);
const hasSamplesFor = await evalJS('typeof window.samplesFor === "function"');
const ff = spawn('ffmpeg', ['-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', `${W}x${H}`, '-framerate', String(FPS), '-i', '-',
  '-start_number', String(F0), '-compression_level', '1', path.join(OUT, 'f_%05d.png')], { stdio: ['pipe', 'inherit', 'inherit'] });
const sum = new Uint32Array(W * H * 3), outBuf = Buffer.alloc(W * H * 3);
const t0 = Date.now();
let rnd = 12345; const rand = () => ((rnd = (rnd * 1664525 + 1013904223) >>> 0) / 4294967296);
for (let f = F0; f < F1; f++) {
  const tf = f / FPS;
  let K = hasSamplesFor ? await evalJS(`window.samplesFor(${tf})`) : SAMPLES;
  K = Math.max(1, Math.min(64, A.samples ? Math.min(K, SAMPLES) : K));
  sum.fill(0);
  for (let k = 0; k < K; k++) {
    const t = K === 1 ? tf : (f + SHUTTER * (k + 0.5) / K) / FPS;
    const im = decodePNG(await shot(t));
    if (im.w !== W || im.h !== H) throw new Error(`大きさが違います ${im.w}x${im.h}`);
    const d = im.data, ch = im.ch;
    for (let i = 0, j = 0, n = W * H; i < n; i++, j += ch) { sum[i * 3] += d[j]; sum[i * 3 + 1] += d[j + 1]; sum[i * 3 + 2] += d[j + 2]; }
  }
  // 平均する。四捨五入のかわりに細かい乱数で丸めて、なだらかな色のしま模様を防ぐ
  if (K === 1) { for (let i = 0; i < sum.length; i++) outBuf[i] = sum[i]; }
  else { for (let i = 0; i < sum.length; i++) { const v = sum[i] / K + rand() - 0.5; outBuf[i] = v < 0 ? 0 : v > 255 ? 255 : Math.round(v); } }
  if (!ff.stdin.write(outBuf)) await new Promise(r => ff.stdin.once('drain', r));
  if ((f - F0) % 10 === 0) console.log(`コマ ${f}/${F1}（${K}回撮り） ${((Date.now() - t0) / 1000).toFixed(0)}秒`);
}
ff.stdin.end();
await new Promise(r => ff.on('close', r));
if (logs.length) console.log('--- ページのログ ---\n' + logs.join('\n'));
console.log(`完了 ${F1 - F0}コマ ${((Date.now() - t0) / 1000).toFixed(0)}秒 → ${OUT}`);
cleanup(); process.exit(0);

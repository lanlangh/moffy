#!/usr/bin/env node
// 動画を一括で作る：絵を並べて書き出す → 曲と効果音を作る → mp4 にまとめる。
// どの動画でも使い回せる（--page と --audio を変えるだけ）。
//
// 使い方（リポジトリのどこから実行してもよい）
//   node build.mjs --out C:/作業フォルダ/out.mp4                 … 本番（1080×1920・30コマ/秒）
//   node build.mjs --out C:/作業フォルダ/preview.mp4 --preview   … 下見（半分の大きさ・ぼかしなし・速い）
//   --page 場面.html  --audio 音.mjs  --work 作業フォルダ  --jobs 6  --chunk 10  --fps 30  --query "font=zen"  --mount fonts=フォントのフォルダ
//   --keep  連番の画像を消さずに残す（コマを目で確かめるとき）
//   --reuse 作業フォルダに連番の画像がそろっていれば、絵は書き出さずにそのまま使う（音だけ直したとき。--keep で残した画像が要る）
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const HERE = path.dirname(fileURLToPath(import.meta.url));
const A = {}; { const v = process.argv.slice(2); for (let i = 0; i < v.length; i++) if (v[i].startsWith('--')) { const k = v[i].slice(2); A[k] = (v[i + 1] && !v[i + 1].startsWith('--')) ? v[++i] : true; } }
let ROOT = HERE; for (let i = 0; i < 8 && !fs.existsSync(path.join(ROOT, '.git')); i++) ROOT = path.dirname(ROOT);
const PAGE = (A.page ? path.resolve(A.page) : path.join(HERE, 'scene.html'));
const PAGE_REL = path.relative(ROOT, PAGE).replace(/\\/g, '/');
const AUDIO = A.audio ? path.resolve(A.audio) : path.join(HERE, 'audio.mjs');
const OUT = path.resolve(A.out || 'out.mp4');
const WORK = path.resolve(A.work || path.join(os.tmpdir(), 'video-build-' + process.pid));
const FPS = +A.fps || 30, PREVIEW = !!A.preview;
const JOBS = +A.jobs || Math.max(2, Math.min(8, Math.floor(os.cpus().length / 2)));
const DUR = +A.dur || 10;
const FRAMES = Math.round(DUR * FPS);
const run = (cmd, args, opt = {}) => new Promise((res, rej) => { const p = spawn(cmd, args, { stdio: opt.quiet ? ['ignore', 'ignore', 'inherit'] : 'inherit', ...opt }); p.on('close', c => c === 0 ? res() : rej(new Error(`${cmd} が失敗しました（${c}）`))); });

fs.mkdirSync(path.join(WORK, 'frames'), { recursive: true });
fs.mkdirSync(path.dirname(OUT), { recursive: true });
const t0 = Date.now();

// ---- 1. 絵：コマを小さな束（10コマずつ）に分けて、手のあいた組から順に書き出す ----
// （速い動きの所は1コマを何十回も撮るので時間がかかる。束を小さくして順に配ると、どの組も同じくらい働く）
const have = () => fs.readdirSync(path.join(WORK, 'frames')).filter(f => /^f_\d+\.png$/.test(f)).length;
const REUSE = !!A.reuse && have() === FRAMES;
console.log(REUSE ? `前に書き出した絵をそのまま使います（${FRAMES}コマ）` : `絵を書き出します（${FRAMES}コマ・${JOBS}組で同時に）`);
const CHUNK = +A.chunk || (PREVIEW ? 30 : 10), chunks = [];
for (let a = 0; a < FRAMES && !REUSE; a += CHUNK) chunks.push([a, Math.min(FRAMES, a + CHUNK)]);
let next = 0;
const worker = async () => {
  while (next < chunks.length) {
    const [a, b] = chunks[next++];
    const args = [path.join(HERE, 'render.mjs'), '--root', ROOT, '--page', PAGE_REL, '--out', path.join(WORK, 'frames'), '--from', String(a), '--to', String(b), '--fps', String(FPS)];
    if (PREVIEW) args.push('--samples', '1');
    if (A.query) args.push('--query', String(A.query));
    if (A.mount) args.push('--mount', String(A.mount));
    await run('node', args, { quiet: true });
  }
};
await Promise.all(Array.from({ length: Math.min(JOBS, chunks.length) }, worker));
const got = have();
if (got !== FRAMES) throw new Error(`コマの数が合いません（${got}/${FRAMES}）`);
console.log(`絵 完了 ${((Date.now() - t0) / 1000).toFixed(0)}秒`);

// ---- 2. 音 ----
const wav = path.join(WORK, 'audio.wav');
await run('node', [AUDIO, wav]);

// ---- 3. mp4 にまとめる ----
// ・色は bt709 と明示（指定しないと、古い規格の色で変換されて、少し色が変わる）
// ・ごく弱い粒を足す（暗い所のなだらかな色が、しま模様になるのを防ぐ。強くするとファイルが何倍にも大きくなる）
// ・1秒あたりのデータ量は 24Mbps まで（10秒で30MBほど。インスタグラムは受け取ったあとで作り直すので、これ以上は無駄になる）
// ・H.264 / yuv420p / AAC 48kHz / +faststart（インスタグラムにそのまま出せる形）
const vf = [PREVIEW ? 'scale=540:960:flags=lanczos:out_color_matrix=bt709:out_range=tv' : 'scale=1080:1920:out_color_matrix=bt709:out_range=tv',
  PREVIEW ? null : 'noise=alls=2:allf=t', 'format=yuv420p',
  'setparams=range=tv:colorspace=bt709:color_primaries=bt709:color_trc=bt709'].filter(Boolean).join(',');
await run('ffmpeg', ['-v', 'error', '-y', '-framerate', String(FPS), '-i', path.join(WORK, 'frames', 'f_%05d.png'), '-i', wav,
  '-vf', vf, '-c:v', 'libx264', '-preset', PREVIEW ? 'veryfast' : 'slow', '-crf', PREVIEW ? '20' : '16', '-maxrate', '24M', '-bufsize', '36M', '-profile:v', 'high', '-level', '4.2',
  '-x264-params', 'colorprim=bt709:transfer=bt709:colormatrix=bt709',
  '-pix_fmt', 'yuv420p', '-colorspace', 'bt709', '-color_primaries', 'bt709', '-color_trc', 'bt709', '-color_range', 'tv',
  '-g', String(FPS), '-bf', '2', '-c:a', 'aac', '-b:a', '256k', '-ar', '48000', '-ac', '2', '-t', String(DUR), '-movflags', '+faststart', OUT]);
if (!A.keep && !A.reuse) fs.rmSync(path.join(WORK, 'frames'), { recursive: true, force: true });
console.log(`完成 → ${OUT}（${((Date.now() - t0) / 1000).toFixed(0)}秒）`);
const pr = spawnSync('ffprobe', ['-v', 'error', '-show_entries', 'stream=codec_name,width,height,r_frame_rate,pix_fmt,sample_rate,channels,duration,bit_rate', '-of', 'compact=p=0', OUT], { encoding: 'utf8' });
console.log(pr.stdout.trim());

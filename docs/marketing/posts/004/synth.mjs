// 汎用の音の部品（どの動画でも使い回せる）。計算だけで音を作る。既存の曲や音源は使わない。
// 使い方：const tr = track(10); box(tr, 1.0, 72, .3); ... ; writeWav('out.wav', master(tr));
import fs from 'node:fs';

export const SR = 48000;
export const hz = m => 440 * 2 ** ((m - 69) / 12);          // 音の高さ（MIDIの番号 → 周波数）
export const db = x => 10 ** (x / 20);                       // デシベル → 倍率
const TAU = 2 * Math.PI;

// 音を書きこむ入れ物（左右2本）
export function track(seconds) { const n = Math.round(seconds * SR); return { n, dur: seconds, L: new Float64Array(n), R: new Float64Array(n) }; }
// 左右の振り分け（-1＝左、0＝まん中、1＝右）。どこに置いても音の大きさが変わらない計算
const panG = p => [Math.cos((p + 1) * Math.PI / 4), Math.sin((p + 1) * Math.PI / 4)];
// 毎回同じ結果になる乱数
export function rng(seed) { let a = seed >>> 0; return () => { a |= 0; a = a + 0x6D2B79F5 | 0; let t = Math.imul(a ^ a >>> 15, 1 | a); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296; }; }

// 1音ぶんを書きこむ共通の道具。fn(x) は「鳴りはじめから x 秒の値」を返す
function write(tr, t, len, pan, fn) {
  const s = Math.round(t * SR), n = Math.round(len * SR), [gl, gr] = panG(pan);
  for (let i = 0; i < n; i++) { const k = s + i; if (k < 0) continue; if (k >= tr.n) break; const y = fn(i / SR, i); tr.L[k] += y * gl; tr.R[k] += y * gr; }
}

// ---- オルゴール：倍音ごとに消える速さを変える。少しだけ高さをずらした2本を重ねて、きらめきを出す ----
export function box(tr, t, m, v = .3, pan = 0, o = {}) {
  const f = hz(m), dk = o.decay || .55, P = [[1, 1, 1.5], [2, .32, .8], [3.01, .14, .4], [5.4, .05, .14]];
  write(tr, t, o.len || 3.4, pan, x => {
    const a = Math.min(1, x / .004); let y = 0;
    for (const [k, g, d] of P) y += g * Math.exp(-x / (d * dk)) * (Math.sin(TAU * f * k * x) + .35 * Math.sin(TAU * f * k * 1.003 * x + 1));
    return y * a * v * .74;
  });
}

// ---- 木の鍵盤（マリンバのような、ぽこっという音）----
export function pluck(tr, t, m, v = .3, pan = 0, o = {}) {
  const f = hz(m), d = o.decay || .16;
  write(tr, t, d * 7, pan, x => {
    const a = Math.min(1, x / .002);
    // o.oct：1オクターブ上の音をどれだけ混ぜるか（低い音は、スマホの小さなスピーカーでは聞こえにくいので足す）
    return a * v * (Math.exp(-x / d) * Math.sin(TAU * f * x) + (o.oct || 0) * Math.exp(-x / (d * .7)) * Math.sin(TAU * f * 2 * x) + .28 * Math.exp(-x / (d * .22)) * Math.sin(TAU * f * 4 * x) + .08 * Math.exp(-x / (d * .1)) * Math.sin(TAU * f * 9.2 * x));
  });
}

// ---- 高さがすべる音（「ぽん？」という問いかけなど）----
export function glide(tr, t, m0, m1, v = .3, pan = 0, o = {}) {
  const f0 = hz(m0), f1 = hz(m1), gt = o.glide || .1, d = o.decay || .3; let ph = 0;
  write(tr, t, d * 6, pan, x => {
    const f = x < gt ? f0 * (f1 / f0) ** (x / gt) : f1; ph += TAU * f / SR;
    return Math.min(1, x / .003) * v * Math.exp(-x / d) * (Math.sin(ph) + .22 * Math.sin(2 * ph) + .06 * Math.sin(3 * ph));
  });
}

// ---- うしろで鳴る、やわらかい和音 ----
export function pad(tr, t, len, notes, v = .035, o = {}) {
  const at = o.attack || .5, rl = o.release || .6;
  // o.oct：同じ和音を1オクターブ上にも重ねる量（スマホの小さなスピーカーは 300Hz より下がほとんど出ないため）
  if (o.oct) pad(tr, t, len, notes.map(m => m + 12), v * o.oct, { attack: at, release: rl });
  notes.forEach((m, j) => {
    const f = hz(m);
    write(tr, t, len, j % 2 ? .35 : -.35, x => {
      const e = Math.min(1, x / at) * Math.min(1, Math.max(0, (len - x) / rl)), w = .6 * Math.sin(TAU * .7 * x + j);
      return v * e * e * (Math.sin(TAU * f * x + w * .3) + .18 * Math.sin(2 * TAU * f * x) + .5 * Math.sin(TAU * f * 1.004 * x + j));
    });
  });
}

// ---- 雑音から作る音（しゅっ、ふわっ、ぽふ）。通す高さを f0 から f1 へ動かせる ----
// shape: 'hann'（ふくらんで消える）/ 'decay'（ぱっと出て消える）/ 'rise'（だんだん大きく）
export function noise(tr, t, len, o = {}) {
  const r = rng(o.seed || 1), f0 = o.f0 || 1000, f1 = o.f1 || f0, q = o.q || 1.2, v = o.v || .1, shape = o.shape || 'hann';
  let lo = 0, bd = 0;
  write(tr, t, len, o.pan || 0, x => {
    const u = x / len, f = f0 * (f1 / f0) ** u, k = 2 * Math.sin(Math.PI * Math.min(f, SR / 6.5) / SR);
    const inp = r() * 2 - 1, hi = inp - lo - bd / q; bd += k * hi; lo += k * bd;        // 通す高さを決める、かんたんなフィルター
    const e = shape === 'decay' ? Math.min(1, x / .002) * Math.exp(-x / (len * .22)) : shape === 'rise' ? u * u * Math.min(1, (1 - u) / .06) : Math.sin(Math.PI * u) ** 2;
    return v * e * (o.low ? lo : bd);
  });
}

// ---- 低い「どん」（重い物が、やわらかい所に落ちる音）----
export function thud(tr, t, o = {}) {
  const f0 = o.f0 || 130, f1 = o.f1 || 55, d = o.decay || .11, v = o.v || .5; let ph = 0;
  write(tr, t, d * 7, o.pan || 0, x => { const f = f1 + (f0 - f1) * Math.exp(-x / (d * .45)); ph += TAU * f / SR; return v * Math.min(1, x / .003) * Math.exp(-x / d) * Math.sin(ph); });
}

// ---- 時計の「ちっ」----
export function tick(tr, t, v = .05, pan = 0, f = 2400) {
  write(tr, t, .05, pan, x => v * Math.exp(-x / .006) * (Math.sin(TAU * f * x) + .5 * Math.sin(TAU * f * 1.9 * x)));
}

// ---- 小鳥のさえずり（高さがすばやく上下する短い音を、いくつか並べる）----
export function chirp(tr, t, o = {}) {
  const v = o.v || .05, n = o.n || 2, f0 = o.f0 || 3200, f1 = o.f1 || 4600, d = o.dur || .07, gap = o.gap || .09;
  for (let j = 0; j < n; j++) {
    let ph = 0;
    write(tr, t + j * gap, d, o.pan || 0, x => { const u = x / d, f = f0 + (f1 - f0) * Math.sin(Math.PI * u) * (j % 2 ? .8 : 1); ph += TAU * f / SR; return v * Math.sin(Math.PI * u) ** 2 * (Math.sin(ph) + .2 * Math.sin(2 * ph)); });
  }
}

// ---- 部屋の響き（別の入れ物に作って、あとで混ぜる）----
export function reverb(src, o = {}) {
  const out = track(src.dur), time = o.time || 1.6, pre = Math.round((o.pre || .012) * SR);
  const combs = [.0297, .0371, .0411, .0437, .0533, .0617], aps = [.005, .0017];
  for (const [ch, off] of [['L', 0], ['R', 23]]) {
    const inp = src[ch], acc = new Float64Array(src.n);
    for (const c of combs) {
      const d = Math.round(c * SR) + off, g = 10 ** (-3 * c / time), buf = new Float64Array(d); let p = 0, lp = 0;
      for (let i = 0; i < src.n; i++) { const x = i >= pre ? inp[i - pre] : 0, y = buf[p]; lp = y * .72 + lp * .28; buf[p] = x + lp * g; p = (p + 1) % d; acc[i] += y; }
    }
    let sig = acc;
    for (const a of aps) { const d = Math.round(a * SR) + off, buf = new Float64Array(d), o2 = new Float64Array(src.n); let p = 0; for (let i = 0; i < src.n; i++) { const y = buf[p], x = sig[i]; o2[i] = y - .5 * x; buf[p] = x + .5 * o2[i]; p = (p + 1) % d; } sig = o2; }
    for (let i = 0; i < src.n; i++) out[ch][i] = sig[i] / combs.length;
  }
  return out;
}

// ---- 混ぜる・音量をそろえる ----
export function mixInto(dst, src, gain = 1) { for (let i = 0; i < dst.n && i < src.n; i++) { dst.L[i] += src.L[i] * gain; dst.R[i] += src.R[i] * gain; } return dst; }
export function fade(tr, t0, t1, from = 1, to = 0) { const a = Math.round(t0 * SR), b = Math.min(tr.n, Math.round(t1 * SR)); for (let i = a; i < tr.n; i++) { const g = i >= b ? to : from + (to - from) * (.5 - .5 * Math.cos(Math.PI * (i - a) / (b - a))); tr.L[i] *= g; tr.R[i] *= g; } return tr; }
export function peak(tr) { let p = 0; for (let i = 0; i < tr.n; i++) p = Math.max(p, Math.abs(tr.L[i]), Math.abs(tr.R[i])); return p; }
// 大きすぎる所だけを、少し先読みしてなめらかに下げる（音が割れないようにする）
export function limiter(tr, ceilDb = -2, o = {}) {
  const ceil = db(ceilDb), W = Math.max(1, Math.round((o.look || .005) * SR)), rel = Math.exp(-1 / ((o.release || .12) * SR)), N = tr.n;
  const need = new Float64Array(N);
  for (let i = 0; i < N; i++) { const a = Math.max(Math.abs(tr.L[i]), Math.abs(tr.R[i])); need[i] = a > ceil ? ceil / a : 1; }
  // 1) これから W 個ぶん先までの「いちばん下げたい量」を、手前から使う
  const g1 = new Float64Array(N), dq = new Int32Array(N); let h = 0, tl = 0;
  for (let j = 0; j < N + W; j++) {
    if (j < N) { while (tl > h && need[dq[tl - 1]] >= need[j]) tl--; dq[tl++] = j; }
    const i = j - W; if (i < 0) continue;
    while (dq[h] < i) h++;
    g1[i] = need[dq[h]];
  }
  // 2) 下げはじめを、なだらかにする（W 個の平均）  3) 戻すときは、ゆっくり
  let sum = 0, g3 = 1;
  for (let i = 0; i < N; i++) {
    sum += g1[i]; if (i >= W) sum -= g1[i - W];
    const g2 = i >= W ? sum / W : Math.min(g1[i], sum / (i + 1));
    g3 = g2 < g3 ? g2 : g3 * rel + g2 * (1 - rel);
    const k = Math.min(g3, need[i]); tr.L[i] *= k; tr.R[i] *= k;
  }
  return tr;
}
export function gain(tr, k) { for (let i = 0; i < tr.n; i++) { tr.L[i] *= k; tr.R[i] *= k; } return tr; }

// ---- WAV（16ビット・ステレオ）で書き出す。ごく小さな乱数を足して、小さい音のざらつきを防ぐ ----
export function writeWav(file, tr) {
  const N = tr.n, b = Buffer.alloc(44 + N * 4), r = rng(99);
  b.write('RIFF', 0); b.writeUInt32LE(36 + N * 4, 4); b.write('WAVEfmt ', 8); b.writeUInt32LE(16, 16); b.writeUInt16LE(1, 20); b.writeUInt16LE(2, 22);
  b.writeUInt32LE(SR, 24); b.writeUInt32LE(SR * 4, 28); b.writeUInt16LE(4, 32); b.writeUInt16LE(16, 34); b.write('data', 36); b.writeUInt32LE(N * 4, 40);
  const q = v => Math.max(-32768, Math.min(32767, Math.round(v * 32767 + (r() - r()) * .5)));
  for (let i = 0; i < N; i++) { b.writeInt16LE(q(tr.L[i]), 44 + i * 4); b.writeInt16LE(q(tr.R[i]), 46 + i * 4); }
  fs.writeFileSync(file, b);
}

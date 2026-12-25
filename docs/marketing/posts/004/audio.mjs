#!/usr/bin/env node
// #004「あと1本、何本目？」の曲と効果音。計算だけで作る（既存の曲や音源は使わない）。
// 時間割は timing.js を読むので、絵とずれない。
//   node audio.mjs 出力.wav [--lufs -16]
//
// 音の流れ
//   0.0〜2.2秒  動画を送るたびに「しゅっ」と「ぽこ」。1本ごとに音が1つ上がり（ソ→シ）、だんだん速くなる
//   2.2秒       止まる。「ぽん？」と問いかけるように上がって（ソ→シ）、静かになる
//   2.7〜3.15秒 スマホが倒れる「ふわっ」→ ふとんに「ぽふ」
//   3.4〜4.65秒 月明かり。やわらかい和音と、オルゴールが2音だけ（ぽふの半拍あとに1音目）
//   4.65〜7.05秒 夜が明ける。オルゴールが上っていく。時計の音が遠のき、小鳥が鳴きはじめる
//   7.05〜10秒  朝。あたたかい和音に落ち着いて、消える（卵は息をするだけ。卵の音は付けない）
import './timing.js';
import { spawnSync } from 'node:child_process';
import { track, box, pluck, glide, pad, noise, thud, tick, chirp, reverb, mixInto, fade, peak, limiter, gain, writeWav, db } from './synth.mjs';

const TM = globalThis.TIMING;
const args = process.argv.slice(2);
const OUT = args.find(a => !a.startsWith('--')) || 'audio_004.wav';
const TARGET = args.includes('--lufs') ? +args[args.indexOf('--lufs') + 1] : -16;   // めざす音の大きさ（LUFS）
const CEIL = -2.0;                                                                   // いちばん大きい所の上限（dB）

const mus = track(TM.END), sfx = track(TM.END);

// ---- 0.0〜2.2秒：送るたびに1音ずつ上がる ----
// ソから上がって、シで止まる（シは「ド」の1つ手前の音。落ち着かないまま止まり、あとで卵が息をする所の「ド」で落ち着く）
// いちばん低い音でも 392Hz。スマホの小さなスピーカーでも、最初の1音から聞こえる高さにしてある
const SCALE = [67, 69, 71, 72, 74, 76, 77, 79, 81, 83];        // ソ ラ シ ド レ ミ ファ ソ ラ シ
// 最初の3回は 3dB ほど大きくする（最初の1秒は「指を止めてもらう」ための音。後半の曲より小さいと、スマホでは聞き取りにくい）
const HEAD = [1.41, 1.41, 1.41, 1.26, 1.12];
TM.FLICKS.forEach(([t, d], i) => {
  const k = HEAD[i] || 1;
  noise(sfx, t, d * 1.3, { f0: 1100 + i * 90, f1: 3000 + i * 170, q: 1.4, v: .105 * k, pan: i % 2 ? .28 : -.28, seed: 10 + i });   // しゅっ
  pluck(mus, t + d * .30, SCALE[i % SCALE.length], (.25 + i * .008) * k, i % 2 ? .18 : -.18, { oct: .30 });                       // ぽこ（数字が増える瞬間）
});
const FLEND = TM.FLICKS.at(-1)[0] + TM.FLICKS.at(-1)[1];
pad(mus, 0, FLEND + .1, [43, 50], .034, { attack: .10, release: .22 });   // 落ち着かない、低い持続音（ソとレ）
// 止まる。「ぽん？」（シで終わるので、問いかけのまま残る）
glide(mus, FLEND + .005, 79, 83, .30, .1, { glide: .10, decay: .26 });

// ---- 2.7〜3.15秒：倒れて、ふとんに落ちる ----
const HIT = TM.CUT1 + TM.IMPACT;
// 低い「ぽ」は、スマホの小さなスピーカーではほとんど出ない。だから、聞こえる高さの「ふ」（布の音）を主役にして、
// 低い音は、イヤホンで聞いたときの重さとして足している。
noise(sfx, TM.TIP, HIT - TM.TIP, { f0: 450, f1: 2000, q: 1.0, v: .42, shape: 'rise', seed: 3 });            // ふわっ
thud(sfx, HIT, { f0: 250, f1: 72, decay: .10, v: .30 });                                                     // ぽ（重さ）
noise(sfx, HIT, .20, { f0: 1300, f1: 420, q: .7, v: .42, shape: 'decay', low: true, seed: 5 });              // ふ（低め）
noise(sfx, HIT, .05, { f0: 900, f1: 600, q: 2.0, v: .50, shape: 'decay', seed: 8 });                         // 当たった瞬間の、やわらかい「と」
noise(sfx, HIT, .30, { f0: 1000, f1: 480, q: .9, v: .90, shape: 'decay', seed: 12 });                        // ふ（布の音。小さなスピーカーでも聞こえる高さ）
thud(sfx, HIT + .185, { f0: 180, f1: 66, decay: .07, v: .11 });                                              // 小さく、もう1回はずむ
noise(sfx, HIT + .185, .12, { f0: 900, f1: 420, q: .8, v: .30, shape: 'decay', seed: 9 });
noise(sfx, HIT + .02, .55, { f0: 2400, f1: 900, q: .7, v: .05, seed: 6 });                                   // ふとんがこすれる音

// ---- 3.4〜4.65秒：月明かり ----
pad(mus, HIT + .25, TM.CUT2 - HIT + .55, [48, 55, 62], .034, { attack: 1.0, release: .9, oct: .6 });        // ド・ソ・レ（まだ決まらない響き）
const B = .6;                                                                                                 // 1拍の長さ（カットが拍に合う）
box(mus, TM.CUT2 - 2 * B, 79, .20, -.15);                                                                     // ソ
box(mus, TM.CUT2 - 1 * B, 84, .23, .15);                                                                      // ド（卵が息を吸いきる所）

// ---- 4.65〜7.05秒：夜が明ける ----
const at = b => TM.CUT2 + b * B;
[[0, 76], [.5, 79], [1, 81], [1.5, 84], [2, 84], [2.5, 89], [3, 86], [3.5, 91]]
  .forEach(([b, m], i) => box(mus, at(b), m, .21 + i * .012, i % 2 ? .22 : -.22));
[[0, 60], [1, 57], [2, 53], [3, 55]].forEach(([b, m]) => box(mus, at(b), m, .17, 0));
pad(mus, at(0) - .1, B + .45, [48, 55, 64], .034, { attack: .2, release: .4, oct: .55 });   // ド
pad(mus, at(1) - .1, B + .45, [45, 52, 60], .034, { attack: .2, release: .4, oct: .55 });   // ラ（短調）
pad(mus, at(2) - .1, B + .45, [41, 48, 57], .036, { attack: .2, release: .4, oct: .55 });   // ファ
pad(mus, at(3) - .1, B + .45, [43, 50, 59], .038, { attack: .2, release: .4, oct: .55 });   // ソ → 次でドに落ち着く
// 時計の音（早送り）。朝が近づくと遠のく
for (let t = TM.CUT2, i = 0; t < TM.CUT3 - .3; t += B / 4, i++) {
  const v = .042 * Math.min(1, (t - TM.CUT2 + .1) / .3) * Math.min(1, Math.max(0, (TM.CUT3 - .35 - t) / .9));
  if (v > .002) tick(sfx, t, v, i % 2 ? .42 : -.42, i % 2 ? 1900 : 2400);
}

// ---- 7.05〜10秒：朝 ----
// 和音を下から上がって（ド ミ ソ ド）、ミ レ ド で落ち着く。
// 短い旋律は、よく知られた曲や店の合図の音と、たまたま同じ並びになりやすい。音を変えたときは、
// 出だしの4〜5音が何かと同じ並びになっていないかを確かめ、最後は人の耳で聞いて決める。
[[4, 72], [4.5, 76], [5, 79], [5.5, 84], [6, 88], [6.5, 86], [7, 84]]
  .forEach(([b, m], i) => box(mus, at(b), m, i === 0 ? .30 : i >= 4 ? .27 : .24, i % 2 ? .22 : -.22));
[[4, 48], [4, 60], [6, 55], [7, 48], [7, 60]].forEach(([b, m]) => box(mus, at(b), m, .17, 0));
box(mus, TM.CUT3 + TM.BRAND_IN, 91, .11, .3);                              // 「Moffy」が出る所の、小さな1音
box(mus, at(7.5), 96, .10, .25);                                                  // 最後のきらめき
pad(mus, at(4) - .12, TM.END - at(4) + .1, [48, 55, 64, 67], .040, { attack: .3, release: 1.3, oct: .5 });
// 小鳥
chirp(sfx, TM.CUT3 - .42, { v: .030, n: 3, pan: -.5 });
chirp(sfx, TM.CUT3 + .52, { v: .034, n: 2, f0: 3600, f1: 5200, pan: .55 });
chirp(sfx, TM.CUT3 + 1.42, { v: .030, n: 3, pan: -.35 });
chirp(sfx, TM.CUT3 + 2.12, { v: .022, n: 2, f0: 3500, f1: 5000, pan: .4 });

// ---- 混ぜる：部屋の響きを足して、最後は無音まで下げる ----
const send = track(TM.END); mixInto(send, mus, 1); mixInto(send, sfx, .35);
const mix = track(TM.END); mixInto(mix, mus); mixInto(mix, sfx); mixInto(mix, reverb(send, { time: 1.7 }), .30);
fade(mix, TM.END - .6, TM.END - .03);

// ---- 音の大きさをそろえる（ffmpeg で測りながら、めざす大きさに近づける）----
function measure(file) {
  const r = spawnSync('ffmpeg', ['-hide_banner', '-nostats', '-i', file, '-af', 'ebur128=peak=true', '-f', 'null', '-'], { encoding: 'utf8' });
  const s = (r.stderr || '').split('Summary:').pop() || '';
  const I = +(s.match(/I:\s*(-?[\d.]+) LUFS/) || [])[1], LRA = +(s.match(/LRA:\s*(-?[\d.]+) LU/) || [])[1], TP = +(s.match(/Peak:\s*(-?[\d.]+) dBFS/) || [])[1];
  return { I, LRA, TP };
}
const base = { L: Float64Array.from(mix.L), R: Float64Array.from(mix.R) };
let g = db(CEIL) / peak(mix), m = null, red = 0;
for (let pass = 0; pass < 6; pass++) {
  mix.L.set(base.L); mix.R.set(base.R); gain(mix, g);
  const before = peak(mix); limiter(mix, CEIL, { look: .005, release: .15 }); red = 20 * Math.log10(Math.max(1, before / db(CEIL)));
  writeWav(OUT, mix);
  m = measure(OUT);
  if (!Number.isFinite(m.I)) { console.log('（ffmpeg で音の大きさを測れませんでした。山の高さだけをそろえています）'); break; }
  if (Math.abs(m.I - TARGET) < .15) break;
  g *= db(TARGET - m.I);
}
console.log(`書き出し: ${OUT}`);
console.log(`音の大きさ I=${m.I} LUFS（めざす値 ${TARGET}）  幅 LRA=${m.LRA} LU  山 TP=${m.TP} dBFS  山をおさえた量 最大${red.toFixed(1)}dB`);
console.log(`合図の時刻: 止まる ${FLEND.toFixed(2)}秒 / 倒れはじめ ${TM.TIP}秒 / ぽふ ${HIT.toFixed(2)}秒 / 夜明けの始まり ${TM.CUT2}秒 / 朝 ${TM.CUT3}秒`);

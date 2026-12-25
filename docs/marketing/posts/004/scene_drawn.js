// Moffy #004「あと1本、何本目？」の絵（背景も図形で描いた、前の版。参考として残してある）。
// 採用したのは scene.js（背景に絵を使う版）。こちらは、部屋・ベッド・窓などをコードの図形だけで描いている。
// 画像生成を使わずに作りたいときの材料になる。ただし、次の2つは直していない：
//   ・卵のまわりに丸い光を置いているので、卵が自分で光っているように見える（scene.js の lightEgg と光の帯に替えること）
//   ・parts.js の部品を使っていない（スマホ・ふきだし・札などを、このファイルの中に持っている）
// 場面は4つ（カットは3回）。どの場面も「昼の色」で描いておき、光の地図（kit.js）で夜や朝にする。
//   場面1  0.00〜2.95秒  寝る前。枕に立てかけたスマホで、動画がどんどん送られる
//   場面2  2.95〜4.65秒  スマホがぱたんと伏せる。暗くなり、月明かりで卵がひと息つく
//   場面3  4.65〜7.05秒  引きの画。スマホを伏せたまま、夜が明けていく
//   場面4  7.05〜10.0秒  朝。卵と「SNSを見ない時間で育つ」「Moffy」
(async function () {
  const { clamp, lerp, prog, remap, ease, spring, shake, noise, mix, rgb, ramp, div, T } = K;
  const INK = '#4A3B2E', CREAM = '#FBF4E6', SURF = '#FFFDF8', ORANGE = '#FF8A3D';
  const Q = new URLSearchParams(location.search);

  // ---- 時間割（カットは「コマとコマの真ん中」に置く。ぼかしが次の場面に混ざらない）----
  const TM = window.TIMING;   // 時間割は timing.js にまとめてある（音のコードも同じ物を読む）
  const T1 = TM.CUT1, T2 = TM.CUT2, T3 = TM.CUT3, END = TM.END;
  window.DURATION = END;

  // ---- 文字（ここを変えれば、言葉を差し替えられる）----
  const TXT = {
    hook: [['あと1本', 0], ['、', -0.04], ['何本目', -0.40], ['？', -0.10]],   // 最初の一言（9字）
    counter: n => n + '本目',
    tagline: 'SNSを見ない時間で育つ',
    brand: 'Moffy',
  };

  // フォント：?font=zen を付けると Zen Maru Gothic（別フォルダから読み込む）
  if (Q.get('font') === 'zen') {
    const st = document.createElement('style');
    st.textContent = `@font-face{font-family:'ZenMaru';font-weight:700;src:url('/@fonts/ZenMaruGothic-Bold.ttf')}@font-face{font-family:'ZenMaru';font-weight:900;src:url('/@fonts/ZenMaruGothic-Black.ttf')}`;
    document.head.appendChild(st);
    K.FONT = { family: "'ZenMaru'", weight: 900, round: 0.012 };
    await Promise.all([document.fonts.load("900 40px 'ZenMaru'", 'あ'), document.fonts.load("700 40px 'ZenMaru'", 'あ')]);
  } else {
    // ?fw=350&fr=0.08 のように付けると、字の太さとふちの太さを試せる
    if (Q.get('fw')) K.FONT = { ...K.FONT, weight: +Q.get('fw'), round: +(Q.get('fr') || K.FONT.round) };
    await document.fonts.load(`${K.FONT.weight} 40px 'Noto Sans JP'`, 'あと1本、何本目？SNSを見ない時間で育つMoffy0123456789');
  }

  const IMG = await K.loadImages({ egg: '/assets/images/egg/egg_blank.png' });
  const eggShadowURL = K.silhouette(IMG.egg, '#35261A').toDataURL('image/png');
  const waits = [];

  const frame = document.getElementById('frame');
  const paper = document.getElementById('paper');
  paper.style.backgroundImage = `url(${K.paperTexture(540, 960, 11, 1)})`;
  paper.style.backgroundSize = '1080px 1920px';

  // ---- 部品 ----
  const svg = (x, y, w, h, inner, extra = '') => `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}" style="position:absolute;left:${x}px;top:${y}px;overflow:visible;${extra}">${inner}</svg>`;
  const add = (parent, html) => { const t = document.createElement('div'); t.innerHTML = html; const el = t.firstElementChild; parent.appendChild(el); return el; };
  const SHADOW = (dx, dy, b, a) => `drop-shadow(${dx}px ${dy}px ${b}px rgba(74,59,46,${a}))`;

  // 場面の入れ物：lit（光の影響を受ける物）→ lm（光の地図）→ emit（自分で光る物）→ ui（文字）
  function mkShot(id) {
    const s = div(null, 'position:absolute;left:0;top:0;width:1080px;height:1920px;overflow:hidden;display:none'); s.id = id;
    frame.insertBefore(s, paper);
    const cam = div(s, 'position:absolute;left:0;top:0;width:1080px;height:1920px;transform-origin:0 0;isolation:isolate');
    const lit = div(cam, 'position:absolute;left:0;top:0;width:1080px;height:1920px');
    const lm = K.lightmap(cam, { x: -160, y: -160, w: 1400, h: 2240, scale: 0.5 });
    const emit = div(cam, 'position:absolute;left:0;top:0;width:1080px;height:1920px');
    const ui = div(s, 'position:absolute;left:0;top:0;width:1080px;height:1920px');
    return { s, cam, lit, lm, emit, ui };
  }
  // カメラ：world の点 (fx,fy) が画面の (sx,sy) に来るように、z 倍で映す
  const camera = (S, fx, fy, z, sx = 540, sy = 960) => T(S.cam, `translate(${(sx - fx * z).toFixed(3)}px,${(sy - fy * z).toFixed(3)}px) scale(${z.toFixed(5)})`);

  // 奥行きの組（画面と同じ大きさの入れ物）。k＝近さ（1＝ふつう、1より小さい＝遠い、大きい＝近い）
  const FULL = 'position:absolute;left:0;top:0;width:1080px;height:1920px';
  const layer = parent => div(parent, FULL);
  // カメラが (fx,fy) を中心に z 倍で寄り、(fx0,fy0) から動いたとき、近さ k の組をどれだけ余分に動かすか
  function depth(el, k, fx, fy, z, fx0 = fx, fy0 = fy) {
    el.style.transformOrigin = `${fx.toFixed(2)}px ${fy.toFixed(2)}px`;
    T(el, `translate(${(-(k - 1) * (fx - fx0)).toFixed(3)}px,${(-(k - 1) * (fy - fy0)).toFixed(3)}px) scale(${((1 + (z - 1) * k) / z).toFixed(5)})`);
  }

  function wall(parent, col) {
    return div(parent, `position:absolute;left:-220px;top:-220px;width:1520px;height:2360px;background:repeating-linear-gradient(90deg, rgba(74,59,46,.03) 0 4px, rgba(74,59,46,0) 4px 96px), ${col}`);
  }
  function eggImg(parent, x, y, w) {
    const im = document.createElement('img'); im.src = IMG.egg.src;
    im.style.cssText = `position:absolute;left:${x}px;top:${y}px;width:${w}px;height:${w}px;transform-origin:50% 96%`;
    parent.appendChild(im); return im;
  }
  // 卵が壁に落とす影（卵のうしろに置く。光の向きに合わせて、ずらして使う）
  function eggShadow(parent, x, y, w, blur, alpha) {
    const im = document.createElement('img'); im.src = eggShadowURL; waits.push(im.decode().catch(() => { }));
    im.style.cssText = `position:absolute;left:${x}px;top:${y}px;width:${w}px;height:${w}px;filter:blur(${blur}px);opacity:${alpha}`;
    parent.appendChild(im); return im;
  }
  // 卵の「息」：アプリと同じ動かし方（全体を、底を支点に同じ比率でふくらませる。形は変えない）
  // rot（度）：アプリで卵が育つと出る「中で何かが動いている」ゆれ。巣に接している底を支点に、全体を少し回すだけ
  const breathe = (im, k, rot = 0) => T(im, `translateY(${((1 - k) * 0.012 * im.offsetWidth).toFixed(3)}px) scale(${(0.975 + 0.055 * k).toFixed(5)})${rot ? ` rotate(${rot.toFixed(3)}deg)` : ''}`);

  function pillowSVG(x, y, w, h, sw, rot = 0) {
    const P = (a, b) => `${(a * w).toFixed(1)},${(b * h).toFixed(1)}`;
    const d = `M ${P(.10, .07)} C ${P(.35, -.02)} ${P(.65, -.02)} ${P(.90, .07)} C ${P(1.01, .11)} ${P(1.02, .32)} ${P(.985, .5)} C ${P(1.02, .68)} ${P(1.01, .89)} ${P(.90, .93)} C ${P(.65, 1.02)} ${P(.35, 1.02)} ${P(.10, .93)} C ${P(-.01, .89)} ${P(-.02, .68)} ${P(.015, .5)} C ${P(-.02, .32)} ${P(-.01, .11)} ${P(.10, .07)} Z`;
    return svg(x, y, w, h, `<g filter="url(#rough)" transform="rotate(${rot} ${w / 2} ${h / 2})">
      <path d="${d}" fill="url(#gPillow)" stroke="${INK}" stroke-width="${sw}" stroke-linejoin="round"/>
      <path d="M ${P(.13, .22)} Q ${P(.2, .3)} ${P(.17, .44)}" fill="none" stroke="${INK}" stroke-opacity=".26" stroke-width="${sw * .75}" stroke-linecap="round"/>
      <path d="M ${P(.87, .80)} Q ${P(.8, .72)} ${P(.83, .58)}" fill="none" stroke="${INK}" stroke-opacity=".26" stroke-width="${sw * .75}" stroke-linecap="round"/>
      <path d="M ${P(.2, .9)} Q ${P(.5, .96)} ${P(.8, .9)}" fill="none" stroke="${INK}" stroke-opacity=".12" stroke-width="${sw * .75}" stroke-linecap="round"/></g>`, `filter:${SHADOW(0, 14, 18, .28)}`);
  }
  // 手前に広がる掛けぶとん（上のふちが、ゆるく波うつ）
  function blanketSVG(x, y, w, h, sw, k = [36, -8, 54, 26, 2, 44, 18]) {
    const top = `M -60,${k[0]} C ${w * .16},${k[1]} ${w * .30},${k[2]} ${w * .5},${k[3]} C ${w * .70},${k[4]} ${w * .84},${k[5]} ${w + 60},${k[6]}`;
    const body = `${top} L ${w + 60},${h} L -60,${h} Z`;
    return svg(x, y, w, h, `<g filter="url(#rough)">
      <path d="${body}" fill="url(#gBlanket)"/>
      <path d="${body}" fill="url(#pDots)" opacity=".85"/>
      <path d="M -60,${k[0] + 120} C ${w * .2},${k[1] + 100} ${w * .42},${k[2] + 150} ${w * .62},${k[3] + 112} C ${w * .8},${k[4] + 84} ${w * .9},${k[5] + 120} ${w + 60},${k[6] + 100}" fill="none" stroke="#D9641B" stroke-opacity=".28" stroke-width="${sw * 1.3}" stroke-linecap="round"/>
      <path d="${top}" fill="none" stroke="${INK}" stroke-width="${sw}" stroke-linecap="round"/></g>`, `filter:${SHADOW(0, -8, 14, .22)}`);
  }
  // 台（横から見た板と、脚）
  function tableSVG(x, y, w, h, sw, legH = 0) {
    // 脚は板のはしの近く、横木は脚の中ほど（朝のアップの台と同じ比率）
    const lw = h * .68, lx = w * .113;
    const legs = legH ? `<rect x="${lx}" y="${h * .6}" width="${lw}" height="${legH}" fill="url(#gWoodDark)" stroke="${INK}" stroke-width="${sw}"/><rect x="${w - lx - lw}" y="${h * .6}" width="${lw}" height="${legH}" fill="url(#gWoodDark)" stroke="${INK}" stroke-width="${sw}"/>
      <rect x="${lx}" y="${h * 4.5}" width="${w - 2 * lx}" height="${h * .62}" fill="url(#gWoodDark)" stroke="${INK}" stroke-width="${sw}"/>` : '';
    return svg(x, y, w, h, `<g filter="url(#roughS)">${legs}
      <rect x="0" y="0" width="${w}" height="${h}" rx="${h * .5}" fill="url(#gWood)" stroke="${INK}" stroke-width="${sw}"/>
      <path d="M ${h * .7},${h * .3} L ${w - h * .7},${h * .3}" stroke="#FFF3D8" stroke-opacity=".75" stroke-width="${sw * .8}" stroke-linecap="round"/></g>`, `filter:${SHADOW(0, 10, 12, .25)}`);
  }
  function headboardSVG(x, y, w, h, sw) {
    const r = Math.min(w * .22, h * .3);
    return svg(x, y, w, h, `<g filter="url(#rough)">
      <path d="M 0,${h} L 0,${r} Q 0,0 ${r},0 L ${w - r},0 Q ${w},0 ${w},${r} L ${w},${h} Z" fill="url(#gHead)" stroke="${INK}" stroke-width="${sw}" stroke-linejoin="round"/>
      <path d="M ${w * .09},${h} L ${w * .09},${r * 1.15} Q ${w * .09},${h * .11} ${r * 1.1},${h * .11} L ${w - r * 1.1},${h * .11} Q ${w * .91},${h * .11} ${w * .91},${r * 1.15} L ${w * .91},${h}" fill="none" stroke="${INK}" stroke-opacity=".22" stroke-width="${sw * .8}"/></g>`, `filter:${SHADOW(0, 8, 14, .22)}`);
  }
  function curtainSVG(x, y, w, h, sw, flip = 1) {
    const d = `M 0,0 L ${w},0 C ${w * .92},${h * .3} ${w * 1.06},${h * .62} ${w * .96},${h} L ${w * .7},${h * .985} L ${w * .42},${h} L ${w * .16},${h * .985} L 0,${h} C ${w * .08},${h * .6} ${-w * .06},${h * .3} 0,0 Z`;
    return svg(x, y, w, h, `<g filter="url(#roughS)" transform="${flip < 0 ? `translate(${w},0) scale(-1,1)` : ''}">
      <path d="${d}" fill="url(#gCurtain)" stroke="${INK}" stroke-width="${sw}" stroke-linejoin="round"/>
      <path d="M ${w * .34},${h * .04} C ${w * .3},${h * .4} ${w * .4},${h * .7} ${w * .36},${h * .97}" fill="none" stroke="#E9A560" stroke-opacity=".55" stroke-width="${sw * .8}" stroke-linecap="round"/>
      <path d="M ${w * .68},${h * .04} C ${w * .64},${h * .4} ${w * .74},${h * .7} ${w * .7},${h * .97}" fill="none" stroke="#E9A560" stroke-opacity=".55" stroke-width="${sw * .8}" stroke-linecap="round"/></g>`, `filter:${SHADOW(0, 8, 10, .2)}`);
  }
  // 壁の時計（針は時刻から回す）
  function mkClock(parent, cx, cy, r, sw) {
    let ticks = '';
    for (let i = 0; i < 12; i++) { const a = i * Math.PI / 6, big = i % 3 === 0, r0 = r * (big ? .70 : .78), r1 = r * .86; ticks += `<line x1="${Math.sin(a) * r0}" y1="${-Math.cos(a) * r0}" x2="${Math.sin(a) * r1}" y2="${-Math.cos(a) * r1}" stroke="${INK}" stroke-width="${big ? sw * 1.1 : sw * .7}" stroke-linecap="round"/>`; }
    const el = add(parent, svg(cx - r, cy - r, r * 2, r * 2, `<g transform="translate(${r},${r})"><g filter="url(#roughS)">
      <circle r="${r}" fill="#E7C892" stroke="${INK}" stroke-width="${sw}"/><circle r="${r * .88}" fill="${SURF}" stroke="${INK}" stroke-width="${sw * .7}"/>${ticks}</g>
      <g class="hh"><line x1="0" y1="${r * .12}" x2="0" y2="${-r * .46}" stroke="${INK}" stroke-width="${sw * 2.3}" stroke-linecap="round"/></g>
      <g class="mh"><line x1="0" y1="${r * .14}" x2="0" y2="${-r * .68}" stroke="${INK}" stroke-width="${sw * 1.6}" stroke-linecap="round"/></g>
      <circle r="${r * .10}" fill="${ORANGE}" stroke="${INK}" stroke-width="${sw * .6}"/></g>`, `filter:${SHADOW(4, 9, 8, .28)}`));
    const hh = el.querySelector('.hh'), mh = el.querySelector('.mh');
    return { el, set(hours) { hh.setAttribute('transform', `rotate(${(hours % 12) * 30})`); mh.setAttribute('transform', `rotate(${(hours * 360) % 360})`); } };
  }
  // 窓（空・月・朝日は自分で光る物なので、光の地図より上に置く。枠の色は部屋の明るさに合わせる）
  function mkWindow(parent, x, y, w, h, sw, id) {
    const f = Math.round(w * .055), R = w * .15, r2 = R * 1.22;
    const rnd = K.rng(31); let stars = '';
    for (let i = 0; i < 16; i++) { const sx = f + rnd() * w, sy = f + rnd() * h * .8, s = 3 + rnd() * 5; stars += `<path class="st" data-p="${rnd().toFixed(3)}" d="M ${sx},${sy - s} Q ${sx},${sy} ${sx + s},${sy} Q ${sx},${sy} ${sx},${sy + s} Q ${sx},${sy} ${sx - s},${sy} Q ${sx},${sy} ${sx},${sy - s} Z" fill="#FFF6DD"/>`; }
    const el = add(parent, svg(x - f, y - f, w + 2 * f, h + 2 * f + 40,
      `<defs><clipPath id="${id}c"><rect x="${f}" y="${f}" width="${w}" height="${h}" rx="6"/></clipPath>
        <linearGradient id="${id}sky" x1="0" y1="0" x2="0" y2="1"><stop id="${id}s0" offset="0"/><stop id="${id}s1" offset="1"/></linearGradient>
        <radialGradient id="${id}sg"><stop offset="0" stop-color="#FFF4D4" stop-opacity=".95"/><stop offset=".4" stop-color="#FFC98A" stop-opacity=".5"/><stop offset="1" stop-color="#FF8A3D" stop-opacity="0"/></radialGradient>
        <radialGradient id="${id}mg"><stop offset="0" stop-color="#FFF6DD" stop-opacity=".5"/><stop offset="1" stop-color="#FFF6DD" stop-opacity="0"/></radialGradient></defs>
      <g filter="url(#roughS)"><rect id="${id}fr" x="0" y="0" width="${w + 2 * f}" height="${h + 2 * f}" rx="${f * .7}" stroke-width="${sw}"/></g>
      <g clip-path="url(#${id}c)"><rect x="${f}" y="${f}" width="${w}" height="${h}" fill="url(#${id}sky)"/>
        <g id="${id}st">${stars}</g>
        <g id="${id}sun"><circle r="${w * .9}" fill="url(#${id}sg)"/><circle id="${id}sd" r="${w * .12}" fill="#FFF1C9"/></g>
        <g id="${id}moon"><circle r="${R * 2.6}" fill="url(#${id}mg)"/><path d="M 0,${-R} A ${R},${R} 0 0 0 0,${R} A ${r2},${r2} 0 0 1 0,${-R} Z" fill="#FFF6DD" transform="rotate(-28)"/></g></g>
      <g filter="url(#roughS)"><rect id="${id}mv" x="${f + w / 2 - f * .32}" y="${f}" width="${f * .64}" height="${h}"/>
        <rect id="${id}mh" x="${f}" y="${f + h * .46 - f * .32}" width="${w}" height="${f * .64}"/>
        <rect id="${id}in" x="${f}" y="${f}" width="${w}" height="${h}" rx="6" fill="none" stroke-width="${sw * .8}"/>
        <rect id="${id}sl" x="${-f * .7}" y="${h + 2 * f - 4}" width="${w + 2 * f + f * 1.4}" height="${f * 1.35}" rx="${f * .4}" stroke-width="${sw}"/></g>`));
    const $ = k => el.querySelector('#' + id + k);
    const stEls = [...el.querySelectorAll('.st')]; for (const n of stEls) n._p = +n.dataset.p;
    const SKY0 = [[0, '#231B15'], [.34, '#2F231A'], [.52, '#6E4B34'], [.68, '#F0A062'], [.86, '#FFD8A6'], [1, '#FFF2DA']];
    const SKY1 = [[0, '#3B2E24'], [.34, '#4C3829'], [.52, '#DE7C3F'], [.68, '#FFB36E'], [.86, '#FFE7C4'], [1, '#FFF9EA']];
    return {
      el,
      // d＝夜明けの進みぐあい（0＝夜、1＝朝）。L＝部屋の明るさ（色ごとの倍率 0〜1）
      set(d, L, tw = 0) {
        const m = c => rgb(K.hex(c).map((v, i) => v * L[i]));
        $('fr').setAttribute('fill', m(SURF)); $('fr').setAttribute('stroke', m(INK));
        for (const k of ['mv', 'mh', 'sl']) { $(k).setAttribute('fill', m(SURF)); $(k).setAttribute('stroke', m(INK)); $(k).setAttribute('stroke-width', sw * .7); }
        $('in').setAttribute('stroke', m(INK));
        $('s0').setAttribute('stop-color', rgb(ramp(SKY0, d))); $('s1').setAttribute('stop-color', rgb(ramp(SKY1, d)));
        // 月：左上から右下へ沈む
        const mp = prog(d, 0, .5), mx = f + w * lerp(.30, .92, mp), my = f + h * lerp(.27, 1.16, ease.in2(mp));
        $('moon').setAttribute('transform', `translate(${mx},${my})`); $('moon').setAttribute('opacity', 1 - prog(d, .36, .5));
        $('st').setAttribute('opacity', 1 - prog(d, .22, .46));
        for (const n of stEls) n.setAttribute('opacity', (0.62 + 0.38 * Math.sin(tw * (2.2 + 3 * n._p) + n._p * 40)).toFixed(3));
        // 朝日：下からのぼる
        const sp = prog(d, .46, 1), sx2 = f + w * lerp(.2, .66, sp), sy2 = f + h * lerp(1.18, .30, ease.out2(sp));
        $('sun').setAttribute('transform', `translate(${sx2},${sy2})`); $('sun').setAttribute('opacity', prog(d, .46, .62));
      },
    };
  }

  // ---- スマホ ----
  const TINTS = ['#F6C89A', '#F2C090', '#F5CCA2', '#EEC394', '#F7C48D', '#F1C79D'];
  const star5 = (R, r) => { let p = ''; for (let i = 0; i < 10; i++) { const a = -Math.PI / 2 + i * Math.PI / 5, rr = i % 2 ? r : R; p += (i ? 'L' : 'M') + (Math.cos(a) * rr).toFixed(1) + ',' + (Math.sin(a) * rr).toFixed(1) + ' '; } return p + 'Z'; };
  const spark = (x, y, s) => `<path d="M ${x},${y - s} Q ${x},${y} ${x + s},${y} Q ${x},${y} ${x},${y + s} Q ${x},${y} ${x - s},${y} Q ${x},${y} ${x},${y - s} Z" fill="${SURF}" stroke="${INK}" stroke-width="6" stroke-linejoin="round"/>`;
  const MOTIFS = [
    `<circle r="98" fill="${SURF}" stroke="${INK}" stroke-width="7"/><path d="M -28,-46 L 50,0 L -28,46 Z" fill="${ORANGE}" stroke="${INK}" stroke-width="7" stroke-linejoin="round"/>`,
    `<g fill="${INK}" stroke="${INK}" stroke-width="6" stroke-linejoin="round"><ellipse cx="-46" cy="56" rx="30" ry="22" transform="rotate(-18 -46 56)"/><ellipse cx="50" cy="34" rx="30" ry="22" transform="rotate(-18 50 34)"/><path d="M -22,54 L -22,-62 L 76,-86 L 76,32 L 66,32 L 66,-54 L -12,-36 L -12,54 Z"/></g>`,
    `<path d="${star5(108, 50)}" fill="${SURF}" stroke="${INK}" stroke-width="7" stroke-linejoin="round"/>`,
    // とら猫（飲み物の絵は使わない。「あと1本」が、飲み物の話に読めてしまうため）。ありふれた記号にとどめ、どのキャラクターにも寄せない
    `<g stroke="${INK}" stroke-width="7" stroke-linejoin="round" fill="${SURF}"><path d="M -86,-26 L -96,-108 L -28,-70 Z"/><path d="M 86,-26 L 96,-108 L 28,-70 Z"/><ellipse cx="0" cy="8" rx="100" ry="82"/></g><path d="M -80,-88 L -74,-50 L -50,-70 Z M 80,-88 L 74,-50 L 50,-70 Z" fill="${ORANGE}"/><path d="M -24,-66 L -18,-44 M 0,-72 L 0,-46 M 24,-66 L 18,-44" fill="none" stroke="${INK}" stroke-width="6" stroke-linecap="round"/><circle cx="-38" cy="-4" r="10" fill="${INK}"/><circle cx="38" cy="-4" r="10" fill="${INK}"/><path d="M -11,22 L 11,22 L 0,35 Z" fill="${ORANGE}" stroke="${INK}" stroke-width="5" stroke-linejoin="round"/><path d="M 0,35 Q -9,52 -26,45 M 0,35 Q 9,52 26,45" fill="none" stroke="${INK}" stroke-width="5.5" stroke-linecap="round"/><path d="M -62,26 L -118,16 M -62,40 L -116,50 M 62,26 L 118,16 M 62,40 L 116,50" fill="none" stroke="${INK}" stroke-width="4.5" stroke-linecap="round"/>`,
    `<path d="M 0,88 C -116,12 -104,-82 -46,-82 C -16,-82 0,-60 0,-44 C 0,-60 16,-82 46,-82 C 104,-82 116,12 0,88 Z" fill="${ORANGE}" stroke="${INK}" stroke-width="7" stroke-linejoin="round"/>`,
    spark(-34, 20, 70) + spark(62, -64, 38) + spark(58, 70, 26),
    // 山と太陽
    `<circle cx="54" cy="-58" r="34" fill="${ORANGE}" stroke="${INK}" stroke-width="7"/><path d="M -116,78 L -40,-46 L 2,22 L 36,-22 L 116,78 Z" fill="${SURF}" stroke="${INK}" stroke-width="7" stroke-linejoin="round"/>`,
  ];
  const cardSVG = i => `<svg width="100%" height="100%" viewBox="0 0 356 736" preserveAspectRatio="none" style="position:absolute;left:0;top:0">
    <rect width="356" height="736" fill="${TINTS[i % TINTS.length]}"/>
    <g transform="translate(178,338)">${MOTIFS[i % MOTIFS.length]}</g>
    <circle cx="46" cy="640" r="24" fill="${SURF}" stroke="${INK}" stroke-width="5"/>
    <rect x="84" y="620" width="172" height="17" rx="8.5" fill="${SURF}" opacity=".92"/><rect x="84" y="648" width="112" height="17" rx="8.5" fill="${SURF}" opacity=".72"/>
    <rect x="0" y="720" width="356" height="16" fill="rgba(74,59,46,.22)"/><rect class="bar" x="0" y="720" width="60" height="16" fill="${ORANGE}"/></svg>`;
  function mkPhoneFront(container, w, h) {
    const bz = Math.round(w * .046), sw_ = w - 2 * bz, sh_ = h - 2 * bz, pw = sw_ * .70, ph = sw_ * .27;
    container.insertAdjacentHTML('beforeend',
      `<div style="position:absolute;left:0;top:0;width:${w}px;height:${h}px;border-radius:${w * .155}px;background:linear-gradient(140deg,#54432f 0%,#2b2119 55%);box-shadow:inset 0 0 0 ${Math.max(3, w * .014)}px #1d1611"></div>
       <div class="scr" style="position:absolute;left:${bz}px;top:${bz}px;width:${sw_}px;height:${sh_}px;border-radius:${w * .115}px;overflow:hidden;background:#F5C797">
         <div class="cA" style="position:absolute;left:0;top:0;width:100%;height:100%"></div>
         <div class="cB" style="position:absolute;left:0;top:0;width:100%;height:100%"></div>
         <div class="pill" style="position:absolute;left:${(sw_ - pw) / 2}px;top:${sh_ * .038}px;width:${pw}px;height:${ph}px;border-radius:${ph / 2}px;background:${SURF};box-shadow:inset 0 0 0 ${Math.max(3, sw_ * .015)}px ${INK}, 0 ${sw_ * .012}px 0 rgba(74,59,46,.25);transform-origin:50% 0%"></div>
       </div>`);
    const scr = container.querySelector('.scr'), o = { scr, A: scr.querySelector('.cA'), B: scr.querySelector('.cB'), pill: scr.querySelector('.pill'), sh: sh_, sw: sw_, ia: -1, ib: -1, n: -1, pw, ph };
    o.card = (slot, i) => { const key = slot === o.A ? 'ia' : 'ib'; if (o[key] !== i) { o[key] = i; slot.innerHTML = cardSVG(i); slot._bar = slot.querySelector('.bar'); } };
    o.count = n => { if (o.n !== n) { o.n = n; o.pill.innerHTML = K.textSVG(TXT.counter(n), { size: sw_ * .172, w: pw, h: ph }); } };
    return o;
  }
  // スマホの背中（伏せたときに見える側）。どの機種にも似せない、ふつうの形
  // カメラは、伏せたときに画面の左手前に来る角に置く（右手前だと、インスタグラムのボタン列に隠れて、スマホだと分かりにくい）
  const phoneBackHTML = (w, h) => {
    const mw = w * .2, mh = w * .42, ln = mw * .62;
    return `<div style="position:absolute;left:0;top:0;width:${w}px;height:${h}px;border-radius:${w * .155}px;background:linear-gradient(115deg, rgba(255,246,222,0) 38%, rgba(255,246,222,.20) 50%, rgba(255,246,222,0) 62%), linear-gradient(150deg,#927862 0%,#75604D 55%,#5F4C3C 100%);box-shadow:inset 0 0 0 ${Math.max(4, w * .022)}px #35281D"></div>
      <div style="position:absolute;left:${w * .9 - mw}px;top:${w * .1}px;width:${mw}px;height:${mh}px;border-radius:${mw * .5}px;background:#5A4838;box-shadow:inset 0 0 0 ${Math.max(3, w * .014)}px #35281D">
        <div style="position:absolute;left:${(mw - ln) / 2}px;top:${mh * .12}px;width:${ln}px;height:${ln}px;border-radius:50%;background:#2B2019;box-shadow:inset 0 0 0 ${Math.max(2, w * .012)}px #A48B73"></div>
        <div style="position:absolute;left:${(mw - ln) / 2}px;top:${mh * .88 - ln}px;width:${ln}px;height:${ln}px;border-radius:50%;background:#2B2019;box-shadow:inset 0 0 0 ${Math.max(2, w * .012)}px #A48B73"></div>
      </div>`;
  };

  // 動画を送る（フリック）時刻と長さ。だんだん速くなる
  const FL = TM.FLICKS;
  const FLEND = FL[FL.length - 1][0] + FL[FL.length - 1][1];    // 2.23秒で止まる
  const TIP = TM.TIP;                                              // スマホが倒れはじめる
  const flickE = p => ease.outBack(clamp(p), 0.9);
  let P50 = 0; for (let p = 0; p < 1; p += .002) if (flickE(p) >= .5) { P50 = p; break; }
  const BASE = TM.FIRST_COUNT;                                                // 最初に映っているのは「3本目」

  // ---- 夜の色・光の色 ----
  const NIGHT = [72, 59, 49], GLOW = [255, 240, 216], MOON = [236, 226, 206];

  // =====================================================================
  // 場面1：寝る前。「あと1本、何本目？」
  // =====================================================================
  const S1 = mkShot('s1');
  wall(S1.lit, '#F4E9D2');
  const far1 = layer(S1.lit);
  add(far1, tableSVG(-110, 1150, 450, 46, 5));
  eggShadow(far1, 22 + 30, 878 + 12, 292, 12, 0.30);
  const egg1 = eggImg(far1, 22, 878, 292);
  add(S1.lit, headboardSVG(292, 720, 940, 820, 6));
  add(S1.lit, pillowSVG(318, 842, 768, 584, 6, -3));
  const near1 = layer(S1.lit);
  const blanket1 = add(near1, blanketSVG(-90, 1346, 1260, 800, 6));
  const PW1 = 400, PH1 = 800, PX1 = 650, PY1 = 1372;   // スマホの大きさと、下のふちの中心
  const halo1 = div(S1.emit, `position:absolute;left:${PX1 - 680}px;top:${PY1 - PH1 / 2 - 680}px;width:1360px;height:1360px;border-radius:50%;background:radial-gradient(closest-side, rgba(255,238,210,.34), rgba(255,238,210,.12) 55%, rgba(255,238,210,0));mix-blend-mode:screen`);
  const persp1 = div(S1.emit, 'position:absolute;left:0;top:0;width:1080px;height:1920px;perspective:1700px;perspective-origin:650px 760px');
  const phone1 = div(persp1, `position:absolute;left:${PX1 - PW1 / 2}px;top:${PY1 - PH1}px;width:${PW1}px;height:${PH1}px;transform-origin:50% 100%;transform-style:preserve-3d;filter:${SHADOW(0, 10, 14, .5)}`);
  const pf1 = mkPhoneFront(phone1, PW1, PH1);
  // ふきだし（心の声）。画面の上から4分の1に置く
  const BUB_Y = 318;
  const bub = div(S1.ui, `position:absolute;left:0;top:0;width:1080px;height:1920px;transform-origin:540px ${BUB_Y + 102}px`);
  bub.innerHTML = svg(0, 0, 1080, 800, `<g filter="url(#rough)">
      <circle class="t2" cx="978" cy="${BUB_Y + 290}" r="13.5" fill="${CREAM}" stroke="${INK}" stroke-width="6"/>
      <circle class="t1" cx="910" cy="${BUB_Y + 240}" r="25" fill="${CREAM}" stroke="${INK}" stroke-width="6"/>
      <rect x="86" y="${BUB_Y}" width="908" height="204" rx="102" fill="${CREAM}" stroke="${INK}" stroke-width="6"/></g>`, `filter:${SHADOW(0, 12, 16, .45)}`)
    + K.textSVG(TXT.hook, { size: 96, w: 1080, h: 204, y: BUB_Y });
  const bubT1 = bub.querySelector('.t1'), bubT2 = bub.querySelector('.t2');
  const PILL_BIG = 0.30;   // 止まったとき、数字の札がどれだけ大きくなるか（札は画面の幅の 0.70 倍。大きくなっても画面からはみ出さない）

  function r1(t) {
    // いま何本目か、送っている途中か
    let idx = 0, e = 0, active = false, arrive = -1.9;
    for (let i = 0; i < FL.length; i++) { const [s, d] = FL[i]; if (t >= s + d) { idx = i + 1; arrive = s + d; } else if (t >= s) { idx = i; active = true; e = flickE((t - s) / d); break; } else break; }
    const H = pf1.sh;
    pf1.card(pf1.A, idx); T(pf1.A, `translateY(${(-H * e).toFixed(2)}px)`);
    if (active) { pf1.card(pf1.B, idx + 1); pf1.B.style.display = 'block'; T(pf1.B, `translateY(${(H * (1 - e)).toFixed(2)}px)`); if (pf1.B._bar) pf1.B._bar.setAttribute('width', 6); }
    else pf1.B.style.display = 'none';
    if (pf1.A._bar) pf1.A._bar.setAttribute('width', clamp(60 + (t - arrive) * 46, 6, 356));
    // 数字：半分まで送られたら増える。増えた瞬間に、ぽんと弾む
    let n = BASE, tc = -9;
    for (let i = 0; i < FL.length; i++) { const c = FL[i][0] + FL[i][1] * P50; if (t >= c) { n = BASE + i + 1; tc = c; } }
    pf1.count(n);
    const stopped = t >= FLEND, sinceStop = t - FLEND;
    let ps = 1 + 0.24 * Math.exp(-(t - tc) * 16);
    if (stopped) ps = 1 + PILL_BIG * spring(sinceStop, 3.2, 7.5) + 0.22 * Math.exp(-sinceStop * 20);   // 止まった所で、数字が大きく残る
    T(pf1.pill, `scale(${ps.toFixed(4)})`);

    // スマホ：枕にもたれている → 送るたびに小さくゆれる → 止まる → ひと呼吸おいて、手前に倒れはじめる
    let jolt = 0; for (const [s] of FL) jolt += shake(t - s, 7, 13);
    jolt += 1.6 * shake(sinceStop, 6, 10);
    const anti = Math.sin(Math.PI * prog(t, TIP - 0.16, TIP)) * 2.2;   // 倒れる前の、小さな「ため」
    const tip = ease.in2(prog(t, TIP, T1));
    const rx = 9 + anti - 39 * tip, rz = -5 + jolt * 0.95 + tip * 1.5;
    T(phone1, `translateY(${(-jolt * 5.5).toFixed(2)}px) rotateZ(${rz.toFixed(3)}deg) rotateX(${rx.toFixed(3)}deg)`);

    // 光：画面の光が枕と壁に広がる。送るのが速くなるほど、少し強くなる
    const rush = ease.in2(prog(t, 0.7, FLEND));
    const gp = 0.92 + 0.08 * rush - 0.10 * prog(t, FLEND, T1) + 0.012 * noise(t * 5, 3);
    const L = S1.lm; L.begin(NIGHT);
    L.glow(PX1, 990, 900, 900, GLOW, 0.70 * gp, 0.08);     // 足しても白く飛ばない強さにする（色がにじまない）
    L.glow(PX1, 1010, 420, 520, GLOW, 0.10 * gp, 0.2);
    L.poly([[30, 660], [250, 610], [340, 1120], [110, 1175]], MOON, 0.24, 46);
    L.glow(170, 1020, 250, 250, MOON, 0.25);
    L.vignette(600, 1000, 520, 1300, 0.35);
    halo1.style.opacity = (0.85 + 0.15 * rush).toFixed(3);

    // ふきだし：最初から全部見えている。出だしにぽんと弾み、あとはゆっくり浮く
    const sp0 = 1 - spring(t, 3.4, 7.5);
    const pop = 1 + 0.055 * sp0 - (stopped ? 0.03 * shake(sinceStop, 5, 9) : 0);
    T(bub, `translateY(${(4.5 * Math.sin(t * 2.5) - 7 * sp0).toFixed(2)}px) rotate(${(0.5 * Math.sin(t * 1.9 + 1)).toFixed(3)}deg) scale(${pop.toFixed(4)})`);
    bubT1.setAttribute('transform', `translate(${(3 * Math.sin(t * 3.1)).toFixed(2)},${(4 * Math.sin(t * 2.7 + .6)).toFixed(2)})`);
    bubT2.setAttribute('transform', `translate(${(5 * Math.sin(t * 3.4 + 1)).toFixed(2)},${(6 * Math.sin(t * 2.9 + 2)).toFixed(2)})`);

    // カメラ：ゆっくり寄っていく（だんだん速く）。手ぶれを少し
    const z = 1 + 0.085 * ease.io2(prog(t, 0, T1)) + 0.012 * rush;
    camera(S1, 640 + 2.2 * noise(t * 1.3, 1), 1000 + 2.2 * noise(t * 1.1, 2) - jolt * 1.2, z, 640, 1000);
    depth(far1, 0.55, 640, 1000, z); depth(near1, 1.7, 640, 1000, z);
  }

  // =====================================================================
  // 場面2：ぱたん。暗くなって、月明かりで卵がひと息
  // =====================================================================
  const S2 = mkShot('s2');
  wall(S2.lit, '#F4E9D2');
  const far2 = layer(S2.lit);
  add(far2, svg(-40, 96, 640, 26, `<g filter="url(#roughS)"><rect x="0" y="0" width="640" height="20" rx="10" fill="url(#gWoodDark)" stroke="${INK}" stroke-width="5"/></g>`));
  add(far2, curtainSVG(-46, 110, 118, 640, 5, 1));
  add(far2, curtainSVG(480, 110, 118, 640, 5, -1));
  add(S2.lit, tableSVG(-100, 1104, 730, 52, 5));
  const EX2 = 104, EY2 = 704, EW2 = 420;
  const eggSh2 = eggShadow(S2.lit, EX2 + 46, EY2 + 18, EW2, 18, 0);
  const egg2 = eggImg(S2.lit, EX2, EY2, EW2);
  add(S2.lit, headboardSVG(640, 560, 620, 820, 5.5));
  add(S2.lit, pillowSVG(672, 706, 520, 500, 5.5, 4));
  const near2 = layer(S2.lit);
  const blanket2 = add(near2, blanketSVG(-120, 1168, 1320, 940, 5.5, [30, -6, 48, 30, 6, 40, 22]));
  const crease2 = add(near2, svg(0, 0, 1080, 1920, `<g fill="none" stroke="#C9571A" stroke-width="6" stroke-linecap="round">
      <path d="M 540,1262 Q 500,1290 520,1330"/><path d="M 1060,1250 Q 1090,1290 1066,1336"/><path d="M 610,1432 Q 800,1462 1000,1428"/><path d="M 500,1380 Q 470,1400 486,1430"/></g>`));
  // 伏せたスマホの下の影（ふとんと同じ組に置くので、カメラが動いてもずれない）
  const phSh2 = div(near2, 'position:absolute;left:556px;top:1240px;width:500px;height:170px;border-radius:50%;background:radial-gradient(closest-side, rgba(40,26,14,.85), rgba(40,26,14,.5) 55%, rgba(40,26,14,0));opacity:0');
  const farE2 = layer(S2.emit), nearE2 = layer(S2.emit);
  const win2 = mkWindow(farE2, 84, 150, 384, 500, 5, 'w2');
  const persp2 = div(nearE2, 'position:absolute;left:0;top:0;width:1080px;height:1920px;perspective:1700px;perspective-origin:800px 720px');
  const PW2 = 300, PH2 = 600, PX2 = 800, PY2 = 1204;
  const phone2 = div(persp2, `position:absolute;left:${PX2 - PW2 / 2}px;top:${PY2 - PH2}px;width:${PW2}px;height:${PH2}px;transform-origin:50% 100%;transform-style:preserve-3d`);
  const pFront2 = div(phone2, `position:absolute;left:0;top:0;width:${PW2}px;height:${PH2}px;backface-visibility:hidden`);
  const pf2 = mkPhoneFront(pFront2, PW2, PH2);
  const pBack2 = div(phone2, `position:absolute;left:0;top:0;width:${PW2}px;height:${PH2}px;backface-visibility:hidden;transform:rotateY(180deg)`, phoneBackHTML(PW2, PH2));
  // 当たったときに舞う、ほこり
  const dust2 = []; { const r = K.rng(5); for (let i = 0; i < 18; i++) { const el = div(nearE2, `position:absolute;left:0;top:0;width:8px;height:8px;border-radius:50%;background:#FFF3D6;opacity:0`); dust2.push({ el, a: -Math.PI * (0.08 + 0.84 * r()), v: 120 + 260 * r(), s: 0.45 + r() * 0.9, x0: PX2 + (r() - .5) * 420, y0: 1290 + (r() - .5) * 90, ph: r() * 7 }); } }
  const IMPACT = TM.IMPACT;   // 場面2が始まってから、当たるまで（秒）

  function r2(t) {
    const u = t - T1;
    // 倒れる：重さで加速 → ふとんに当たって、小さく1回はずむ
    const fall = clamp(u / IMPACT), after = u - IMPACT;
    let ang = lerp(-36, -86, fall * fall);
    if (after > 0) ang = -86 + 7.5 * Math.exp(-after * 13) * Math.abs(Math.sin(after * 17)) * (after < 0.55 ? 1 : 0);
    const rz = lerp(-3.5, 3, ease.out2(fall));
    const sink = after > 0 ? 6 * (1 - Math.exp(-after * 30)) : 0;
    T(phone2, `translateY(${sink.toFixed(2)}px) rotateZ(${rz.toFixed(3)}deg) rotateX(${ang.toFixed(3)}deg)`);
    pf2.card(pf2.A, FL.length); pf2.B.style.display = 'none'; pf2.count(BASE + FL.length); T(pf2.pill, `scale(${1 + PILL_BIG})`);
    if (pf2.A._bar) pf2.A._bar.setAttribute('width', 70);

    // 光：画面の光は、伏せた瞬間に消える。そのあと月明かりがゆっくり目に入ってくる
    const moon = ease.io2(prog(u, 0.22, 0.98));
    const pl = u < IMPACT - 0.02 ? 1 : clamp(1 - (u - (IMPACT - 0.02)) / 0.045);
    const L = S2.lm; L.begin(NIGHT);
    const lx = PX2, ly = lerp(960, 1300, fall * fall), lr = lerp(820, 300, fall);
    L.glow(lx, ly, lr, lr, GLOW, pl * (0.95 + 0.3 * fall), 0.08);
    // 月明かり：窓から差して、卵と台を照らす
    L.poly([[150, 640], [470, 640], [660, 1150], [300, 1150]], MOON, 0.30 * moon + 0.09, 60);
    L.glow(318, 915, 360, 380, MOON, 0.34 * moon + 0.09, 0.1);
    L.glow(318, 1110, 420, 120, MOON, 0.16 * moon);
    eggSh2.style.opacity = (0.36 * moon + 0.2 * pl).toFixed(3);
    phSh2.style.opacity = (0.75 * clamp(after * 8)).toFixed(3);
    L.vignette(420, 940, 560, 1350, 0.35);
    const amb = NIGHT.map(v => v / 255);
    win2.set(0, [amb[0] * 1.5, amb[1] * 1.5, amb[2] * 1.5], t);
    // 伏せたあとの背中は、月明かりでうっすら見える
    pBack2.style.filter = `brightness(${(0.40 + 0.30 * moon).toFixed(3)})`;

    // ふとんのへこみと、しわ
    T(blanket2, `translateY(${(after > 0 ? 7 * shake(after, 5.5, 9) : 0).toFixed(2)}px)`);
    crease2.style.opacity = (after > 0 ? 0.55 * (1 - Math.exp(-after * 26)) * (0.55 + 0.45 * Math.exp(-after * 2.2)) : 0).toFixed(3);
    // ほこり：ふわっと舞って、月明かりの中をゆっくり落ちる
    for (const p of dust2) {
      if (after <= 0) { p.el.style.opacity = 0; continue; }
      const k = 1 - Math.exp(-after * 3.2), x = p.x0 + Math.cos(p.a) * p.v * k * 0.55 + 14 * Math.sin(after * 1.7 + p.ph), y = p.y0 + Math.sin(p.a) * p.v * k * 0.7 + 34 * after * after;
      p.el.style.opacity = (0.75 * clamp(after * 9) * clamp(1.9 - after) * (0.35 + 0.65 * moon)).toFixed(3);
      T(p.el, `translate(${x.toFixed(2)}px,${y.toFixed(2)}px) scale(${p.s})`);
    }

    // 卵：月明かりが届いたら、ゆっくりひと息
    const br = prog(u, TM.BREATH2[0], TM.BREATH2[1]);
    breathe(egg2, 0.25 + 0.75 * (0.5 - 0.5 * Math.cos(2 * Math.PI * br)));

    // カメラ：当たった瞬間に小さくゆれ、そのあと卵のほうへ寄っていく
    const mv = ease.io2(prog(u, 0.34, 1.90));
    const z = lerp(1.0, 1.12, mv);
    const fx = lerp(540, 400, mv), fy = lerp(960, 930, mv);
    camera(S2, fx + 1.6 * noise(t * 1.2, 5), fy + 1.6 * noise(t * 1.0, 6) - 9 * shake(after, 10, 11), z, 540, 960);
    depth(far2, 0.72, fx, fy, z, 540, 960); depth(farE2, 0.72, fx, fy, z, 540, 960);
    depth(near2, 1.35, fx, fy, z, 540, 960); depth(nearE2, 1.35, fx, fy, z, 540, 960);
  }

  // =====================================================================
  // 場面3：引きの画。夜が明ける
  // =====================================================================
  // 上に「SNSを見ない時間で育つ」の札が出るので、部屋は札より下に収まるように描いてある。
  const S3 = mkShot('s3');
  const Y3 = 186;                                          // 床・台・ベッドを、もとの位置からどれだけ下げるか
  const WX3 = 150, WY3 = 612, WW3 = 400, WH3 = 340;        // 窓（ガラスの左上と大きさ）
  wall(S3.lit, '#F4E9D2');
  div(S3.lit, `position:absolute;left:-220px;top:${1500 + Y3}px;width:1520px;height:800px;background:#E9CFA0`);
  add(S3.lit, svg(-220, 1486 + Y3, 1520, 30, `<rect x="0" y="0" width="1520" height="26" fill="#FFFDF8" stroke="${INK}" stroke-width="4"/>`));
  const near3 = layer(S3.lit), far3 = layer(S3.lit);
  add(near3, svg(40, 1576 + Y3, 800, 200, `<g filter="url(#rough)"><ellipse cx="400" cy="100" rx="390" ry="88" fill="#FFD7A8" stroke="${INK}" stroke-width="4"/><ellipse cx="400" cy="100" rx="330" ry="66" fill="none" stroke="#FF8A3D" stroke-opacity=".5" stroke-width="5" stroke-dasharray="2 18" stroke-linecap="round"/></g>`));
  add(far3, svg(40, WY3 - 48, 620, 24, `<g filter="url(#roughS)"><rect x="0" y="0" width="620" height="18" rx="9" fill="url(#gWoodDark)" stroke="${INK}" stroke-width="4"/></g>`));
  const curL3 = add(far3, curtainSVG(52, WY3 - 36, 104, WH3 + 92, 4, 1));
  const curR3 = add(far3, curtainSVG(544, WY3 - 36, 104, WH3 + 92, 4, -1));
  curL3.style.transformOrigin = '50% 0'; curR3.style.transformOrigin = '50% 0';
  const clock3 = mkClock(far3, 806, WY3 + 150, 100, 5);
  add(S3.lit, tableSVG(110, 1120 + Y3, 440, 42, 4, 345));
  const EX3 = 178, EY3 = 832 + Y3, EW3 = 304;
  const eggSh3 = eggShadow(S3.lit, EX3, EY3 + 12, EW3, 13, 0.3);
  const egg3 = eggImg(S3.lit, EX3, EY3, EW3);
  // ベッド（横から）：頭の板、枕、マットレス、掛けぶとん
  add(S3.lit, headboardSVG(630, 800 + Y3, 600, 520, 4.5));
  add(S3.lit, svg(604, 1300 + Y3, 600, 210, `<g filter="url(#roughS)"><rect x="40" y="150" width="30" height="56" fill="url(#gWoodDark)" stroke="${INK}" stroke-width="4"/><rect x="0" y="0" width="640" height="160" rx="26" fill="#FFFDF8" stroke="${INK}" stroke-width="4"/></g>`));
  add(S3.lit, pillowSVG(676, 920 + Y3, 430, 270, 4.5, 3));
  add(S3.lit, svg(590, 1150 + Y3, 640, 330, `<g filter="url(#rough)">
      <path d="M 0,40 C 120,8 260,52 400,24 C 500,4 580,30 660,14 L 660,250 C 560,290 470,236 360,268 C 240,304 120,250 0,286 Z" fill="url(#gBlanket)" stroke="${INK}" stroke-width="4.5" stroke-linejoin="round"/>
      <path d="M 0,40 C 120,8 260,52 400,24 C 500,4 580,30 660,14 L 660,250 C 560,290 470,236 360,268 C 240,304 120,250 0,286 Z" fill="url(#pDots)" opacity=".85"/></g>`, `filter:${SHADOW(0, 8, 10, .22)}`));
  // 伏せたままのスマホ（ふとんの上）。右はしはインスタグラムのボタンが重なるので、左寄りに置く
  add(S3.lit, svg(688, 1176 + Y3, 190, 70, `<defs><linearGradient id="gBack3" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#9C836D"/><stop offset=".6" stop-color="#816A56"/><stop offset="1" stop-color="#6B5746"/></linearGradient>
      <clipPath id="cBack3"><path d="M 22,6 L 150,2 Q 160,2 164,10 L 184,46 Q 188,58 174,59 L 10,62 Q -4,62 2,48 L 12,14 Q 14,6 22,6 Z"/></clipPath></defs>
      <g filter="url(#roughS)"><path d="M 22,6 L 150,2 Q 160,2 164,10 L 184,46 Q 188,58 174,59 L 10,62 Q -4,62 2,48 L 12,14 Q 14,6 22,6 Z" fill="url(#gBack3)" stroke="${INK}" stroke-width="4.5" stroke-linejoin="round"/>
      <path d="M 104,0 L 138,0 L 124,64 L 90,64 Z" fill="#FFF6DE" opacity=".22" clip-path="url(#cBack3)"/>
      <path d="M 22,40 L 49,39 Q 55,39 55.5,44 L 56,49 Q 56,54 50,54 L 19,55 Q 13,55 14,50 L 16,45 Q 17,40 22,40 Z" fill="#5A4838" stroke="${INK}" stroke-width="2.5"/><ellipse cx="28" cy="47.2" rx="5" ry="3.4" fill="#2B2019" stroke="#A48B73" stroke-width="1.4"/><ellipse cx="44" cy="46.6" rx="5" ry="3.4" fill="#2B2019" stroke="#A48B73" stroke-width="1.4"/></g>`));
  const farE3 = layer(S3.emit);
  const win3 = mkWindow(farE3, WX3, WY3, WW3, WH3, 4.5, 'w3');
  const DAY = [234, 224, 208];
  const SILL3 = WY3 + WH3 + 40;                            // 窓の下のふち（光が差しはじめる高さ）

  function r3(t) {
    const v = t - T2;
    const d = ease.io2(prog(v, 0.05, 2.12));            // 夜明けの進みぐあい
    const lit = ease.io2(prog(d, 0.40, 0.96));           // 部屋の明るさ
    const amb = mix(NIGHT, DAY, lit);
    const L = S3.lm; L.begin(amb);
    // 月明かり（夜のあいだ、卵のあたりをうっすら照らして、右へ動いていく）
    const mo = (1 - prog(d, 0.30, 0.50)) * 0.36, mx = lerp(0, 130, prog(d, 0, .5));
    L.poly([[200 + mx, SILL3], [520 + mx, SILL3], [640 + mx, 1240 + Y3], [250 + mx, 1240 + Y3]], MOON, mo, 56);
    // 卵を包む光は、とぎれさせない。月明かりの色から夜明けのあたたかい色へ移りながら、朝日が届くまで卵を照らしつづける
    // （月明かりが消えてから朝日が届くまでのあいだに、卵がいちど暗くなるのを防ぐ。育っている途中で光が消えたように見えるため）
    // 足す量は「めざす明るさ − いまの部屋の明るさ − 月明かりの帯が卵にかかる分」。白く飛ばない量だけ足す
    const eggGoal = mix([233, 213, 190], [244, 219, 188], ease.io2(prog(d, 0.26, 0.62)));
    const cover = lerp(1, 0.4, prog(d, 0.12, 0.5));      // 月明かりの帯は右へ動いていくので、卵にかかる分はへっていく
    const eggAdd = eggGoal.map((c, i) => Math.max(0, c - amb[i] - MOON[i] * mo * cover));
    L.glow(330, 980 + Y3, 300, 300, eggAdd, 1 - prog(d, 0.74, 0.92));
    // 伏せたスマホのあたりにも、夜のあいだ、うすい明かり（「置いたままのスマホ」が、暗い場面でも見えるように）
    L.glow(784, 1212 + Y3, 190, 84, MOON, 0.30 * (1 - prog(d, 0.30, 0.62)));
    // 夜明け：窓の外が赤くなると、窓のまわりがほんのり暖かくなる
    const dawn = Math.sin(Math.PI * prog(d, 0.36, 0.94));
    L.glow(WX3 + WW3 / 2, WY3 + WH3 / 2, 540, 600, [255, 190, 130].map((c, i) => Math.max(0, c - amb[i])), 0.55 * dawn);
    // 朝日：窓の形の光が、右から左へ、卵のほうへすべってくる
    // （足しても白く飛ばないよう、「日なたの色 − いまの部屋の明るさ」だけを足す。ふちに色がにじまない）
    const su = prog(d, 0.52, 1.0), sx = lerp(520, 40, ease.out2(su)), sunny = mix([255, 190, 124], [255, 251, 238], su);
    const sp = ease.out2(prog(su, 0, .45));
    L.poly([[170 + sx, SILL3], [560 + sx, SILL3], [760 + sx, 1500 + Y3], [250 + sx, 1500 + Y3]], sunny.map((c, i) => Math.max(0, c - amb[i])), sp, 40);
    // 影
    T(eggSh3, `translateX(${lerp(40, -30, su).toFixed(2)}px)`);
    eggSh3.style.opacity = (0.26 + 0.10 * sp).toFixed(3);
    L.shadowEllipse(330, 1126 + Y3, 150, 16, 0.3, 10);
    L.shadowEllipse(784, 1244 + Y3, 104, 16, 0.38, 8);
    L.vignette(480, 1100, 620, 1450, lerp(0.35, 0.12, lit));
    const ambK = amb.map(c => Math.min(1, c / 255 * lerp(1.5, 1.0, lit)));
    win3.set(d, ambK, t);
    // 時計：23時20分 → 6時40分
    clock3.set(23 + 20 / 60 + (7 + 20 / 60) * d);
    // カーテン：朝の風で少しゆれる
    const sway = lit * 2.2 * Math.sin(v * 3.4);
    T(curL3, `skewX(${sway.toFixed(3)}deg)`); T(curR3, `skewX(${(-sway * .8).toFixed(3)}deg)`);
    // 卵：早送りなので、息も速い
    breathe(egg3, 0.5 - 0.5 * Math.cos(2 * Math.PI * v / 0.6));
    // カメラ：早送りの場面なので、ほぼ据え置き。ごくゆっくり横へすべりながら、少しだけ寄る
    const mv = ease.io2(prog(v, 0, 2.4));
    const fx = lerp(566, 500, mv), fy = 1120, z = lerp(1.0, 1.06, mv);
    camera(S3, fx, fy, z, 540, 1120);
    depth(far3, 0.78, fx, fy, z, 540, 1120); depth(farE3, 0.78, fx, fy, z, 540, 1120); depth(near3, 1.3, fx, fy, z, 540, 1120);
  }

  // =====================================================================
  // 場面4：朝。卵と決まりの言葉
  // =====================================================================
  const S4 = mkShot('s4');
  wall(S4.lit, CREAM);
  const far4 = layer(S4.lit);
  // 窓から差す朝の光（壁に映る窓の形）
  const sunPatch = add(far4, svg(0, 0, 1080, 1920, `<g filter="url(#rough)" opacity=".95"><g transform="translate(470,640) skewX(-9)">
      <rect x="0" y="0" width="286" height="300" rx="10" fill="#FFE9C9"/><rect x="304" y="0" width="286" height="300" rx="10" fill="#FFE9C9"/>
      <rect x="0" y="318" width="286" height="330" rx="10" fill="#FFE9C9"/><rect x="304" y="318" width="286" height="330" rx="10" fill="#FFE9C9"/></g></g>`, 'filter:blur(5px)'));
  // 窓の外の木の枝の影（風でゆれる）
  const sprig = (() => {
    const r = K.rng(77), P = (u) => { const a = [0, 0], c = [-210, 30], b = [-450, 250]; const x = (1 - u) * (1 - u) * a[0] + 2 * u * (1 - u) * c[0] + u * u * b[0], y = (1 - u) * (1 - u) * a[1] + 2 * u * (1 - u) * c[1] + u * u * b[1]; return [x, y]; };
    let leaves = '';
    for (let i = 0; i < 8; i++) { const u = 0.16 + i * 0.115, [x, y] = P(u), side = i % 2 ? 1 : -1, len = 86 + r() * 44, wd = 22 + r() * 12, ang = (side > 0 ? 62 : -118) + (r() - .5) * 30 + 28; leaves += `<g class="lf" data-ph="${(r() * 7).toFixed(2)}" data-a="${ang.toFixed(1)}" data-x="${x.toFixed(1)}" data-y="${y.toFixed(1)}"><path d="M 0,0 Q ${len * .5},${-wd} ${len},0 Q ${len * .5},${wd} 0,0 Z"/></g>`; }
    const el = add(far4, svg(0, 0, 1080, 1920, `<g class="sp" fill="rgba(206,142,82,.34)" stroke="rgba(206,142,82,.34)"><path d="M 0,0 Q -210,30 -450,250" fill="none" stroke-width="9" stroke-linecap="round"/><g stroke="none">${leaves}</g></g>`, 'filter:blur(7px)'));
    return { g: el.querySelector('.sp'), lf: [...el.querySelectorAll('.lf')].map(n => ({ n, ph: +n.dataset.ph, a: +n.dataset.a, x: +n.dataset.x, y: +n.dataset.y })) };
  })();
  // ただよう、ほこりの粒（朝の光の中。卵には重ねない）
  const motes = []; { const r = K.rng(21); for (let i = 0; i < 22; i++) { const s = 4 + r() * 7; const el = div(far4, `position:absolute;left:0;top:0;width:${s}px;height:${s}px;border-radius:50%;background:#FFFFFF;box-shadow:0 0 ${s * 1.2}px ${s * .5}px rgba(255,255,255,.85);opacity:0`); motes.push({ el, x: 470 + r() * 600, y: 650 + r() * 560, vx: -6 - r() * 12, vy: -3 - r() * 9, ph: r() * 7, tw: 1.2 + r() * 2, a: .35 + r() * .6 }); } }
  // 台（場面3と同じ、板と脚）
  add(S4.lit, svg(0, 0, 1080, 1920, `<g filter="url(#rough)">
      <rect x="196" y="1300" width="58" height="700" fill="url(#gWoodDark)" stroke="${INK}" stroke-width="6"/><rect x="826" y="1300" width="58" height="700" fill="url(#gWoodDark)" stroke="${INK}" stroke-width="6"/>
      <rect x="196" y="1640" width="688" height="62" fill="url(#gWoodDark)" stroke="${INK}" stroke-width="6"/>
      <rect x="96" y="1268" width="888" height="64" rx="32" fill="url(#gWood)" stroke="${INK}" stroke-width="6"/>
      <path d="M 150,1288 L 930,1288" stroke="#FFF3D8" stroke-opacity=".8" stroke-width="5" stroke-linecap="round"/></g>`, `filter:${SHADOW(0, 16, 18, .22)}`));
  const EX4 = 270, EY4 = 760, EW4 = 540;
  const eggSh4 = eggShadow(S4.lit, EX4 + 74, EY4 + 26, EW4, 30, 0.24);
  eggSh4.style.transformOrigin = '50% 96%';
  const egg4 = eggImg(S4.lit, EX4, EY4, EW4);
  // 「Moffy」（決まりの言葉の札は、場面3から出ているものがそのまま残る）
  const brand = div(S4.ui, `${FULL};transform-origin:540px ${BUB_Y + 270}px`, K.textSVG(TXT.brand, { size: 60, w: 1080, h: 110, y: BUB_Y + 214, ls: 3 }));

  function r4(t) {
    const w = t - T3;
    const L = S4.lm; L.begin([255, 255, 255]);
    // 卵の下の、台に落ちる影
    L.shadowEllipse(560, 1284, 250, 22, 0.30, 14);
    L.shadowEllipse(680, 1292, 200, 18, 0.14, 26);
    L.vignette(540, 900, 700, 1500, 0.10);
    // 光のかたちが、ごくゆっくり動く
    T(sunPatch, `translate(${(-16 * w / 3).toFixed(2)}px,${(5 * w / 3).toFixed(2)}px)`);
    sprig.g.setAttribute('transform', `translate(${(1120 - 16 * w / 3).toFixed(2)},${(690 + 5 * w / 3).toFixed(2)}) rotate(${(2.6 * Math.sin(w * 1.5) + 1.2 * Math.sin(w * 2.6 + 1)).toFixed(3)})`);
    for (const l of sprig.lf) l.n.setAttribute('transform', `translate(${l.x},${l.y}) rotate(${(l.a + 9 * Math.sin(w * 2.1 + l.ph) + 4 * Math.sin(w * 3.7 + l.ph * 2)).toFixed(2)})`);
    for (const m of motes) {
      const x = m.x + m.vx * w + 12 * Math.sin(w * .9 + m.ph), y = m.y + m.vy * w + 9 * Math.sin(w * .7 + m.ph * 1.7);
      m.el.style.opacity = (m.a * (0.55 + 0.45 * Math.sin(w * m.tw + m.ph)) * clamp(w * 3)).toFixed(3);
      T(m.el, `translate(${x.toFixed(2)}px,${y.toFixed(2)}px)`);
    }
    // 卵：アプリの白い卵と同じ、ゆっくりした息（1回）。動かすのは息だけ（白い卵は、ゆれない・光らない）
    const k4 = 0.5 - 0.5 * Math.cos(2 * Math.PI * clamp((w - 0.15) / 2.7));
    breathe(egg4, k4, 0);
    // 文字：ふわっと出て、落ち着く
    const a2 = ease.out3(prog(w, TM.BRAND_IN, TM.BRAND_IN + 0.36));
    brand.style.opacity = a2.toFixed(3); T(brand, `translateY(${(14 * (1 - a2)).toFixed(2)}px)`);
    // カメラ：ごくゆっくり寄る
    const z = 1 + 0.04 * ease.out2(prog(w, 0, 2.95));
    camera(S4, 540, 1000, z, 540, 1000);
    depth(far4, 0.35, 540, 1000, z);
  }

  // ---- 決まりの言葉の札：夜明けの場面の頭から最後まで、同じ場所に出つづける ----
  // （最初の一言のふきだしと同じ場所・同じ大きさ。問いと答えが、同じ場所に出る）
  const tagUI = div(null, `${FULL};transform-origin:540px ${BUB_Y + 102}px;display:none`);
  frame.insertBefore(tagUI, paper);
  tagUI.innerHTML = svg(0, 0, 1080, 800, `<g filter="url(#rough)"><rect x="86" y="${BUB_Y}" width="908" height="204" rx="102" fill="${CREAM}" stroke="${INK}" stroke-width="6"/></g>`, `filter:${SHADOW(0, 12, 16, .40)}`)
    + K.textSVG(TXT.tagline, { size: 78, w: 1080, h: 204, y: BUB_Y });
  function drawTag(t) {
    const w = t - (T2 + TM.TAG_IN);
    if (w < 0) { tagUI.style.display = 'none'; return; }
    tagUI.style.display = 'block';
    const sp = spring(w, 3.2, 8);                       // ぽんと出て、落ち着く
    tagUI.style.opacity = clamp(w / 0.14).toFixed(3);
    T(tagUI, `translateY(${(3.5 * Math.sin(t * 2.2) + 14 * (1 - sp)).toFixed(2)}px) scale(${(0.9 + 0.1 * sp).toFixed(4)})`);
  }

  // ---- インスタグラムのボタンや文が重なる場所（確認用。?safe=1 のときだけ出す）----
  if (Q.get('safe')) {
    const s = document.getElementById('safe'); s.style.display = 'block'; s.style.zIndex = 9;
    s.innerHTML = `<div style="position:absolute;left:0;top:0;width:1080px;height:250px;background:rgba(255,0,0,.25)"></div><div style="position:absolute;left:0;top:1500px;width:1080px;height:420px;background:rgba(255,0,0,.25)"></div><div style="position:absolute;left:930px;top:1040px;width:150px;height:460px;background:rgba(255,0,0,.25)"></div><div style="position:absolute;left:0;top:1280px;width:1080px;height:2px;background:rgba(0,0,255,.5)"></div>`;
  }

  // ---- 時刻 t の絵にする ----
  const shots = [S1, S2, S3, S4], draw = [r1, r2, r3, r4];
  window.renderFrame = function (t) {
    t = clamp(t, 0, END - 1e-6);
    const k = t < T1 ? 0 : t < T2 ? 1 : t < T3 ? 2 : 3;
    shots.forEach((s, i) => { s.s.style.display = i === k ? 'block' : 'none'; });
    draw[k](t);
    drawTag(t);
    return new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
  };
  // 動きのぼかしのために、1コマを何回に分けて撮るか（速い所は多く、ゆっくりな所は少なく）
  window.samplesFor = t => t < 1.0 ? 12 : t < FLEND + 0.1 ? 32 : t < TM.TIP - 0.05 ? 8 : t < T1 + 0.3 ? 32 : t < T2 ? 4 : t < T3 ? 6 : 3;

  await Promise.all(waits);
  await window.renderFrame(0);
  window.__ready = true;
})().catch(e => { console.log('場面の準備でエラー: ' + (e && e.stack || e)); });

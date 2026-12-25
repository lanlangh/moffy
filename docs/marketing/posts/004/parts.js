// #004「あと1本、何本目？」の2つの版が、共通で使う部品。
//   scene.js        … 背景に絵（bg/ の画像）を使う版
//   scene_drawn.js  … 背景も図形で描く版
// 文字・スマホ・卵の動かし方・ふきだし・決まりの言葉の札は、ここにまとめてある（片方だけ直して食いちがうのを防ぐ）。
(function () {
  const { clamp, lerp, prog, ease, spring, shake, rgb, ramp, div, T } = K;
  const INK = '#4A3B2E', CREAM = '#FBF4E6', SURF = '#FFFDF8', ORANGE = '#FF8A3D';
  const Q = new URLSearchParams(location.search);
  const TM = window.TIMING;   // 時間割は timing.js にまとめてある（音のコードも同じ物を読む）
  const P = { INK, CREAM, SURF, ORANGE, Q, TM, waits: [] };

  // ---- 文字（ここを変えれば、言葉を差し替えられる）----
  const TXT = P.TXT = {
    // 最初の一言（9字）。2つ目の数字は、その字の手前を詰める量（字の大きさに対する割合。正の数は、あける）。
    // 太いふちを付けるので、何もしないと「1」と「本」、「本」と「、」、「何」と「本」の線が、となりの字に触れる。
    // 漢字どうしの間をあけ、かなや「？」の手前の広い空きを少し詰めて、字と字のすき間をそろえてある
    hook: [['あ', 0], ['と', -0.025], ['1', 0], ['本', 0.105], ['、', 0.11], ['何', -0.42], ['本', 0.10], ['目', 0.035], ['？', -0.13]],
    counter: n => n + '本目',
    tagline: 'SNSを見ない時間で育つ',
    brand: 'Moffy',
  };

  // ---- 準備：フォントと画像を読み込む ----
  P.init = async function (images = {}) {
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
    // 卵は、アプリの実際の画像をそのまま使う（描き直さない）
    P.IMG = await K.loadImages({ egg: '/assets/images/egg/egg_blank.png', ...images });
    P.eggShadowURL = K.silhouette(P.IMG.egg, '#35261A').toDataURL('image/png');
    P.frame = document.getElementById('frame');
    P.paper = document.getElementById('paper');
    return P;
  };
  // 画面全体に重ねる紙のざらざら（strength＝濃さ 0〜1）
  P.paperOn = (opacity = 0.5) => {
    P.paper.style.backgroundImage = `url(${K.paperTexture(540, 960, 11, 1)})`;
    P.paper.style.backgroundSize = '1080px 1920px';
    P.paper.style.opacity = opacity;
  };

  // ---- 小さな道具 ----
  const svg = P.svg = (x, y, w, h, inner, extra = '') => `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}" style="position:absolute;left:${x}px;top:${y}px;overflow:visible;${extra}">${inner}</svg>`;
  P.add = (parent, html) => { const t = document.createElement('div'); t.innerHTML = html; const el = t.firstElementChild; parent.appendChild(el); return el; };
  const SHADOW = P.SHADOW = (dx, dy, b, a) => `drop-shadow(${dx}px ${dy}px ${b}px rgba(74,59,46,${a}))`;
  const FULL = P.FULL = 'position:absolute;left:0;top:0;width:1080px;height:1920px';

  // 場面の入れ物：lit（光の影響を受ける物）→ lm（光の地図）→ emit（自分で光る物）→ ui（文字）
  P.mkShot = function (id) {
    const s = div(null, `${FULL};overflow:hidden;display:none`); s.id = id;
    P.frame.insertBefore(s, P.paper);
    const cam = div(s, `${FULL};transform-origin:0 0;isolation:isolate`);
    const lit = div(cam, FULL);
    const lm = K.lightmap(cam, { x: -160, y: -160, w: 1400, h: 2240, scale: 0.5 });
    const emit = div(cam, FULL);
    const ui = div(s, FULL);
    return { s, cam, lit, lm, emit, ui };
  };
  // カメラ：world の点 (fx,fy) が画面の (sx,sy) に来るように、z 倍で映す。
  // keep を付けると、絵（1080×1920）の外が映らない範囲に止める（背景が1枚の絵のとき）
  const NOCAM = Q.get('nocam');   // ?nocam=1：カメラを動かさない（明るさを測るときに、物の位置が動かないようにする）
  P.camera = (S, fx, fy, z, sx = 540, sy = 960, keep = false) => {
    if (NOCAM) { T(S.cam, 'none'); return; }
    let tx = sx - fx * z, ty = sy - fy * z;
    if (keep) { tx = clamp(tx, 1080 - 1080 * z, 0); ty = clamp(ty, 1920 - 1920 * z, 0); }
    T(S.cam, `translate(${tx.toFixed(3)}px,${ty.toFixed(3)}px) scale(${z.toFixed(5)})`);
  };
  // 奥行きの組（画面と同じ大きさの入れ物）。k＝近さ（1＝ふつう、1より小さい＝遠い、大きい＝近い）
  P.layer = parent => div(parent, FULL);
  // カメラが (fx,fy) を中心に z 倍で寄り、(fx0,fy0) から動いたとき、近さ k の組をどれだけ余分に動かすか
  P.depth = function (el, k, fx, fy, z, fx0 = fx, fy0 = fy, extra = '') {
    if (NOCAM) { T(el, extra || 'none'); return; }
    el.style.transformOrigin = `${fx.toFixed(2)}px ${fy.toFixed(2)}px`;
    T(el, `translate(${(-(k - 1) * (fx - fx0)).toFixed(3)}px,${(-(k - 1) * (fy - fy0)).toFixed(3)}px) scale(${((1 + (z - 1) * k) / z).toFixed(5)}) ${extra}`);
  };

  // ---- 卵 ----
  P.eggImg = function (parent, x, y, w) {
    const im = document.createElement('img'); im.src = P.IMG.egg.src;
    im.style.cssText = `position:absolute;left:${x}px;top:${y}px;width:${w}px;height:${w}px;transform-origin:50% 96%`;
    im._x = x; im._y = y; im._w = w;
    parent.appendChild(im); return im;
  };
  // 卵が壁に落とす影（卵のうしろに置く。光の向きに合わせて、ずらして使う）
  P.eggShadow = function (parent, x, y, w, blur, alpha) {
    const im = document.createElement('img'); im.src = P.eggShadowURL; P.waits.push(im.decode().catch(() => { }));
    im.style.cssText = `position:absolute;left:${x}px;top:${y}px;width:${w}px;height:${w}px;filter:blur(${blur}px);opacity:${alpha}`;
    parent.appendChild(im); return im;
  };
  // 卵の「息」：アプリの白い卵と同じ動かし方（全体を、底を支点に同じ比率でふくらませるだけ。形も色も変えない）。
  // アプリの白い卵がする動きは、この息だけ。ゆれる・震える・光るのは、もっと育った段階の卵の動きなので、ここでは使わない。
  // 戻り値は、光の地図で「卵の形の光」を同じ位置に重ねるための値
  P.breathe = (im, k) => {
    const ty = (1 - k) * 0.012 * im._w, sc = 0.975 + 0.055 * k;
    T(im, `translateY(${ty.toFixed(3)}px) scale(${sc.toFixed(5)})`);
    return { ty, sc };
  };
  // 卵に当たる光：卵と巣の形だけを明るくする（まわりの壁は明るくしない＝卵が自分で光っているようには見せない）
  // b は breathe の戻り値。shade は光が来る向き（K.lightmap の lightImage を見る）
  P.lightEgg = (L, im, b, col, power, shade) => L.lightImage(P.IMG.egg, im._x, im._y + (b ? b.ty : 0), im._w, im._w, col, power, { sc: (b ? b.sc : 1) * 0.992, shade, blur: 1.2 });
  // 卵に、まわりの部屋の色みをのせる（白い卵だけが冷たい灰色に見えて浮くのを防ぐ。卵の形や模様は変えない）
  P.tintEgg = (L, im, b, col, amount) => L.tintImage(P.IMG.egg, im._x, im._y + (b ? b.ty : 0), im._w, im._w, col, amount, { sc: (b ? b.sc : 1) * 0.992, blur: 1.2 });

  // ---- スマホ ----
  const TINTS = ['#F6C89A', '#F2C090', '#F5CCA2', '#EEC394', '#F7C48D', '#F1C79D'];
  const star5 = (R, r) => { let p = ''; for (let i = 0; i < 10; i++) { const a = -Math.PI / 2 + i * Math.PI / 5, rr = i % 2 ? r : R; p += (i ? 'L' : 'M') + (Math.cos(a) * rr).toFixed(1) + ',' + (Math.sin(a) * rr).toFixed(1) + ' '; } return p + 'Z'; };
  const spark = (x, y, s) => `<path d="M ${x},${y - s} Q ${x},${y} ${x + s},${y} Q ${x},${y} ${x},${y + s} Q ${x},${y} ${x - s},${y} Q ${x},${y} ${x},${y - s} Z" fill="${SURF}" stroke="${INK}" stroke-width="6" stroke-linejoin="round"/>`;
  // 画面に映る「短い動画」の中身。実在のアプリの画面・名前・ロゴは出さず、ありふれた記号だけにする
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
  // 何本目に、どの絵を出すか（3本目から順に）。猫は、最後に止まる「13本目」だけに出す（同じ動画がもう一度出たようには見せない）
  const ORDER = [0, 1, 2, 4, 5, 6, 1, 2, 4, 5, 3];
  const cardSVG = i => `<svg width="100%" height="100%" viewBox="0 0 356 736" preserveAspectRatio="none" style="position:absolute;left:0;top:0">
    <rect width="356" height="736" fill="${TINTS[i % TINTS.length]}"/>
    <g transform="translate(178,338)">${MOTIFS[i < ORDER.length ? ORDER[i] : i % MOTIFS.length]}</g>
    <circle cx="46" cy="640" r="24" fill="${SURF}" stroke="${INK}" stroke-width="5"/>
    <rect x="84" y="620" width="172" height="17" rx="8.5" fill="${SURF}" opacity=".92"/><rect x="84" y="648" width="112" height="17" rx="8.5" fill="${SURF}" opacity=".72"/>
    <rect x="0" y="720" width="356" height="16" fill="rgba(74,59,46,.22)"/><rect class="bar" x="0" y="720" width="60" height="16" fill="${ORANGE}"/></svg>`;
  P.mkPhoneFront = function (container, w, h) {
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
  };
  // スマホの背中（伏せたときに見える側）。どの機種にも似せない、ふつうの形
  // カメラは、伏せたときに画面の左手前に来る角に置く（右手前だと、インスタグラムのボタン列に隠れて、スマホだと分かりにくい）
  P.phoneBackHTML = (w, h) => {
    const mw = w * .2, mh = w * .42, ln = mw * .62;
    return `<div style="position:absolute;left:0;top:0;width:${w}px;height:${h}px;border-radius:${w * .155}px;background:linear-gradient(115deg, rgba(255,246,222,0) 38%, rgba(255,246,222,.20) 50%, rgba(255,246,222,0) 62%), linear-gradient(150deg,#927862 0%,#75604D 55%,#5F4C3C 100%);box-shadow:inset 0 0 0 ${Math.max(4, w * .022)}px #35281D"></div>
      <div style="position:absolute;left:${w * .9 - mw}px;top:${w * .1}px;width:${mw}px;height:${mh}px;border-radius:${mw * .5}px;background:#5A4838;box-shadow:inset 0 0 0 ${Math.max(3, w * .014)}px #35281D">
        <div style="position:absolute;left:${(mw - ln) / 2}px;top:${mh * .12}px;width:${ln}px;height:${ln}px;border-radius:50%;background:#2B2019;box-shadow:inset 0 0 0 ${Math.max(2, w * .012)}px #A48B73"></div>
        <div style="position:absolute;left:${(mw - ln) / 2}px;top:${mh * .88 - ln}px;width:${ln}px;height:${ln}px;border-radius:50%;background:#2B2019;box-shadow:inset 0 0 0 ${Math.max(2, w * .012)}px #A48B73"></div>
      </div>`;
  };
  // 伏せて置いたままのスマホ（引きの画で、ふとんの上に小さく見える）。右はしはインスタグラムのボタンが重なるので、置く場所に気をつける
  P.phoneLyingSVG = (x, y, k = 1) => svg(x, y, 190 * k, 70 * k, `<defs><linearGradient id="gBack3" x1="0" y1="0" x2="1" y2="1"><stop offset="0" stop-color="#9C836D"/><stop offset=".6" stop-color="#816A56"/><stop offset="1" stop-color="#6B5746"/></linearGradient>
      <clipPath id="cBack3"><path d="M 22,6 L 150,2 Q 160,2 164,10 L 184,46 Q 188,58 174,59 L 10,62 Q -4,62 2,48 L 12,14 Q 14,6 22,6 Z"/></clipPath></defs>
      <g transform="scale(${k})"><g filter="url(#roughS)"><path d="M 22,6 L 150,2 Q 160,2 164,10 L 184,46 Q 188,58 174,59 L 10,62 Q -4,62 2,48 L 12,14 Q 14,6 22,6 Z" fill="url(#gBack3)" stroke="${INK}" stroke-width="4.5" stroke-linejoin="round"/>
      <path d="M 104,0 L 138,0 L 124,64 L 90,64 Z" fill="#FFF6DE" opacity=".22" clip-path="url(#cBack3)"/>
      <path d="M 22,40 L 49,39 Q 55,39 55.5,44 L 56,49 Q 56,54 50,54 L 19,55 Q 13,55 14,50 L 16,45 Q 17,40 22,40 Z" fill="#5A4838" stroke="${INK}" stroke-width="2.5"/><ellipse cx="28" cy="47.2" rx="5" ry="3.4" fill="#2B2019" stroke="#A48B73" stroke-width="1.4"/><ellipse cx="44" cy="46.6" rx="5" ry="3.4" fill="#2B2019" stroke="#A48B73" stroke-width="1.4"/></g></g>`);

  // 動画を送る（フリック）時刻と長さ。だんだん速くなる
  const FL = P.FL = TM.FLICKS;
  const FLEND = P.FLEND = FL[FL.length - 1][0] + FL[FL.length - 1][1];    // 2.23秒で止まる
  const flickE = p => ease.outBack(clamp(p), 0.9);
  let P50 = 0; for (let p = 0; p < 1; p += .002) if (flickE(p) >= .5) { P50 = p; break; }
  const BASE = P.BASE = TM.FIRST_COUNT;                                    // 最初に映っているのは「3本目」
  const FPS = +(Q.get('fps') || 30), SHUT = +(Q.get('shutter') || 0.5);    // 書き出しのコマの速さと、シャッターの開いている割合（render.mjs の既定と同じ）
  const VBK = document.getElementById('vblurK');                           // 縦にだけぼかすフィルター（scene.html に置いてある）
  const PILL_BIG = P.PILL_BIG = 0.30;   // 止まったとき、数字の札がどれだけ大きくなるか（札は画面の幅の 0.70 倍。大きくなっても画面からはみ出さない）

  // 場面1のスマホの中身を、時刻 t の状態にする（映っている動画・数字・札のはずみ）。
  // 戻り値は、スマホ本体をゆらす・倒すための値
  P.playFeed = function (pf, t) {
    // いま何本目か、送っている途中か
    let idx = 0, e = 0, active = false, arrive = -1.9;
    for (let i = 0; i < FL.length; i++) { const [s, d] = FL[i]; if (t >= s + d) { idx = i + 1; arrive = s + d; } else if (t >= s) { idx = i; active = true; e = flickE((t - s) / d); break; } else break; }
    const H = pf.sh;
    pf.card(pf.A, idx); T(pf.A, `translateY(${(-H * e).toFixed(2)}px)`);
    if (active) { pf.card(pf.B, idx + 1); pf.B.style.display = 'block'; T(pf.B, `translateY(${(H * (1 - e)).toFixed(2)}px)`); if (pf.B._bar) pf.B._bar.setAttribute('width', 6); }
    else pf.B.style.display = 'none';
    if (pf.A._bar) pf.A._bar.setAttribute('width', clamp(60 + (t - arrive) * 46, 6, 356));
    // 数字：半分まで送られたら増える。増えた瞬間に、ぽんと弾む。
    // 増える時刻は、コマの切れ目に合わせる（1コマを何回にも分けて撮って重ねるので、コマの途中で数字が変わると、前の数字と次の数字が二重に写る）
    let n = BASE, tc = -9;
    for (let i = 0; i < FL.length; i++) { const c = Math.ceil((FL[i][0] + FL[i][1] * P50) * FPS - 1e-6) / FPS; if (t >= c) { n = BASE + i + 1; tc = c; } }
    pf.count(n);
    // 送っている最中は、1回の撮影のあいだにも絵が何 px か動く。重ねたときに、流れた跡が段々（輪を重ねたよう）に見えないよう、
    // その動きのぶんだけ、送られている絵を縦にぼかす（止まっているときは、ぼかさない）
    let sg = 0;
    if (active) { const [s, d] = FL[idx], dt = SHUT / FPS / Math.max(1, window.samplesFor ? window.samplesFor(t) : 1); sg = 0.5 * Math.abs(flickE((t - s + dt) / d) - e) * H; }
    if (sg > 0.5 && VBK) { VBK.setAttribute('stdDeviation', `0 ${sg.toFixed(2)}`); pf.A.style.filter = pf.B.style.filter = 'url(#vblur)'; }
    else pf.A.style.filter = pf.B.style.filter = 'none';
    const stopped = t >= FLEND, sinceStop = t - FLEND;
    let ps = 1 + 0.24 * Math.exp(-(t - tc) * 16);
    if (stopped) ps = 1 + PILL_BIG * spring(sinceStop, 3.2, 7.5) + 0.22 * Math.exp(-sinceStop * 20);   // 止まった所で、数字が大きく残る
    T(pf.pill, `scale(${ps.toFixed(4)})`);
    // スマホ本体：送るたびに小さくゆれる → 止まる → ひと呼吸おいて、手前に倒れはじめる
    let jolt = 0; for (const [s] of FL) jolt += shake(t - s, 7, 13);
    jolt += 1.6 * shake(sinceStop, 6, 10);
    const anti = Math.sin(Math.PI * prog(t, TM.TIP - 0.16, TM.TIP)) * 2.2;   // 倒れる前の、小さな「ため」
    const tip = ease.in2(prog(t, TM.TIP, TM.CUT1));
    return { jolt, anti, tip, stopped, sinceStop, rush: ease.in2(prog(t, 0.7, FLEND)) };
  };
  // 場面2のスマホ（倒れて、ふとんに伏せる）。u＝場面2が始まってからの秒
  P.fallPose = function (pf, u) {
    const fall = clamp(u / TM.IMPACT), after = u - TM.IMPACT;
    // 倒れる：重さで加速 → ふとんに当たって、小さく1回はずむ
    let ang = lerp(-36, -86, fall * fall);
    if (after > 0) ang = -86 + 7.5 * Math.exp(-after * 13) * Math.abs(Math.sin(after * 17)) * (after < 0.55 ? 1 : 0);
    const rz = lerp(-3.5, 3, ease.out2(fall));
    const sink = after > 0 ? 6 * (1 - Math.exp(-after * 30)) : 0;
    pf.card(pf.A, FL.length); pf.B.style.display = 'none'; pf.count(BASE + FL.length); T(pf.pill, `scale(${1 + PILL_BIG})`);
    if (pf.A._bar) pf.A._bar.setAttribute('width', 70);
    // 画面の光は、伏せた瞬間に消える
    const glow = u < TM.IMPACT - 0.02 ? 1 : clamp(1 - (u - (TM.IMPACT - 0.02)) / 0.045);
    return { fall, after, ang, rz, sink, glow };
  };

  // ---- ふきだし（心の声）。画面の上から4分の1に置く ----
  const BUB_Y = P.BUB_Y = 318;
  P.mkBubble = function (parent) {
    const bub = div(parent, `${FULL};transform-origin:540px ${BUB_Y + 102}px`);
    bub.innerHTML = svg(0, 0, 1080, 800, `<g filter="url(#rough)">
        <circle class="t2" cx="978" cy="${BUB_Y + 290}" r="13.5" fill="${CREAM}" stroke="${INK}" stroke-width="6"/>
        <circle class="t1" cx="910" cy="${BUB_Y + 240}" r="25" fill="${CREAM}" stroke="${INK}" stroke-width="6"/>
        <rect x="86" y="${BUB_Y}" width="908" height="204" rx="102" fill="${CREAM}" stroke="${INK}" stroke-width="6"/></g>`, `filter:${SHADOW(0, 12, 16, .45)}`)
      + K.textSVG(TXT.hook, { size: +(Q.get('hs') || 104), w: 1080, h: 204, y: BUB_Y, round: +(Q.get('hr') || 0.15), cx: +(Q.get('hcx') || 548) });   // 最初の1秒で読ませる字なので、大きく太く（画数の少ない字なので、ふちを太くしてもつぶれない）。「？」は字の右に空きがあるので、まん中を 8px 右へずらして、ふきだしの左右の余白をそろえる
    const t1 = bub.querySelector('.t1'), t2 = bub.querySelector('.t2');
    // 最初から全部見えている。出だしにぽんと弾み、あとはゆっくり浮く
    return (t, f) => {
      const sp0 = 1 - spring(t, 3.4, 7.5);
      const pop = 1 + 0.055 * sp0 - (f.stopped ? 0.03 * shake(f.sinceStop, 5, 9) : 0);
      T(bub, `translateY(${(4.5 * Math.sin(t * 2.5) - 7 * sp0).toFixed(2)}px) rotate(${(0.5 * Math.sin(t * 1.9 + 1)).toFixed(3)}deg) scale(${pop.toFixed(4)})`);
      t1.setAttribute('transform', `translate(${(3 * Math.sin(t * 3.1)).toFixed(2)},${(4 * Math.sin(t * 2.7 + .6)).toFixed(2)})`);
      t2.setAttribute('transform', `translate(${(5 * Math.sin(t * 3.4 + 1)).toFixed(2)},${(6 * Math.sin(t * 2.9 + 2)).toFixed(2)})`);
    };
  };
  // ---- 「Moffy」（最後の場面）----
  P.mkBrand = function (parent) {
    // 字の手前をあける量（字の大きさに対する割合。字の順）。太いふちを付けると、2つの「f」の横棒どうしと、
    // 2つ目の「f」の横棒と「y」の左上が、つながって、3つの字が1つの形になる。その2か所だけをあける
    const gaps = Q.get('nobgap') ? [] : [0, 0, 0, +(Q.get('bf') || 0.10), +(Q.get('by') || 0.12)];
    const items = [...TXT.brand].map((ch, i) => [ch, gaps[i] || 0]);
    const brand = div(parent, `${FULL};transform-origin:540px ${BUB_Y + 270}px`, K.textSVG(items, { size: +(Q.get('bs') || 70), w: 1080, h: 120, y: BUB_Y + 212, ls: +(Q.get('bl') || 3), round: +(Q.get('br') || 0.125) }));
    // ふわっと出て、落ち着く。w＝最後の場面が始まってからの秒
    return w => { const a = ease.out3(prog(w, TM.BRAND_IN, TM.BRAND_IN + 0.36)); brand.style.opacity = a.toFixed(3); T(brand, `translateY(${(14 * (1 - a)).toFixed(2)}px)`); };
  };
  // ---- 決まりの言葉の札：夜明けの場面の頭から最後まで、同じ場所に出つづける ----
  // （最初の一言のふきだしと同じ場所・同じ大きさ。問いと答えが、同じ場所に出る）
  // 決まりの言葉の、字の手前をあける量（字の大きさに対する割合。負の数は、詰める）。
  // 太いふちを付けると、「時」と「間」のすき間が 2px、「見」と「な」・「で」と「育」・「育」と「つ」が 3px になり、スマホの大きさでは、つながって見える。
  // どのすき間も 5px より広くなるように、あけてある（「な」を右へ寄せたぶん、もともと広い「な」と「い」の間を詰める）
  const TAG_GAPS = Q.get('nogap') ? [] : [[/な/, 0.035], [/い/, -0.035], [/間/, 0.05], [/育/, 0.03], [/つ/, 0.03]];
  const PEN_DENSE = [+(Q.get('pdx') || 0.062), +(Q.get('pdy') || 0.027)], PEN_MID = [+(Q.get('pmx') || 0.064), +(Q.get('pmy') || 0.046)];   // だ円のペンの、横と縦の半径（字の大きさに対する割合）
  P.mkTag = function () {
    const tagUI = div(null, `${FULL};transform-origin:540px ${BUB_Y + 102}px;display:none`);
    P.frame.insertBefore(tagUI, P.paper);
    tagUI.innerHTML = svg(0, 0, 1080, 800, `<g filter="url(#rough)"><rect x="86" y="${BUB_Y}" width="908" height="204" rx="102" fill="${CREAM}" stroke="${INK}" stroke-width="6"/></g>`, `filter:${SHADOW(0, 12, 16, .40)}`)
      // 「時」「間」「育」は画数が多く、ほかの字と同じ丸いふちでは中の白い所が埋まる（スマホの大きさでは、黒いかたまりに見える）。
      // この3字は、だ円のペン（横の線を細く、縦の線は、ほかの字と同じ太さに）。「見」は、その中間
      + K.textSVG(K.pens(TXT.tagline, [[/[時間育]/, PEN_DENSE], [/見/, PEN_MID]], TAG_GAPS), { size: +(Q.get('ts') || 78), w: 1080, h: 204, y: BUB_Y, round: +(Q.get('tr') || 0.115) });
    return t => {
      const w = t - (TM.CUT2 + TM.TAG_IN);
      if (w < 0) { tagUI.style.display = 'none'; return; }
      tagUI.style.display = 'block';
      const sp = spring(w, 3.2, 8);                       // ぽんと出て、落ち着く
      tagUI.style.opacity = clamp(w / 0.14).toFixed(3);
      T(tagUI, `translateY(${(3.5 * Math.sin(t * 2.2) + 14 * (1 - sp)).toFixed(2)}px) scale(${(0.9 + 0.1 * sp).toFixed(4)})`);
    };
  };

  // ---- 窓の外（空・星・月・朝日）。自分で光る物なので、光の地図より上（emit）に置く ----
  // x,y,w,h はガラスの範囲。mask を渡すと、その画像の白い所（＝ガラス）だけに映る（背景の絵の窓枠やカーテンは隠さない）
  P.mkSky = function (parent, x, y, w, h, id, mask) {
    const R = w * .15, r2 = R * 1.22;
    const rnd = K.rng(31); let stars = '';
    for (let i = 0; i < 16; i++) { const sx = rnd() * w, sy = rnd() * h * .8, s = (3 + rnd() * 5) * Math.max(1, w / 400); stars += `<path class="st" data-p="${rnd().toFixed(3)}" d="M ${sx},${sy - s} Q ${sx},${sy} ${sx + s},${sy} Q ${sx},${sy} ${sx},${sy + s} Q ${sx},${sy} ${sx - s},${sy} Q ${sx},${sy} ${sx},${sy - s} Z" fill="#FFF6DD"/>`; }
    const box = div(parent, `position:absolute;left:${x}px;top:${y}px;width:${w}px;height:${h}px;overflow:hidden;${mask ? `-webkit-mask-image:url(${mask.url});mask-image:url(${mask.url});-webkit-mask-size:${mask.w}px ${mask.h}px;mask-size:${mask.w}px ${mask.h}px;-webkit-mask-position:${mask.x - x}px ${mask.y - y}px;mask-position:${mask.x - x}px ${mask.y - y}px;-webkit-mask-repeat:no-repeat;mask-repeat:no-repeat;` : ''}`);
    box.innerHTML = `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}" style="position:absolute;left:0;top:0">
      <defs><linearGradient id="${id}sky" x1="0" y1="0" x2="0" y2="1"><stop id="${id}s0" offset="0"/><stop id="${id}s1" offset="1"/></linearGradient>
        <radialGradient id="${id}sg"><stop offset="0" stop-color="#FFF4D4" stop-opacity=".95"/><stop offset=".4" stop-color="#FFC98A" stop-opacity=".5"/><stop offset="1" stop-color="#FF8A3D" stop-opacity="0"/></radialGradient>
        <radialGradient id="${id}mg"><stop offset="0" stop-color="#FFF6DD" stop-opacity=".5"/><stop offset="1" stop-color="#FFF6DD" stop-opacity="0"/></radialGradient></defs>
      <rect x="0" y="0" width="${w}" height="${h}" fill="url(#${id}sky)"/>
      <g id="${id}st">${stars}</g>
      <g id="${id}sun"><circle r="${w * .9}" fill="url(#${id}sg)"/><circle r="${w * .12}" fill="#FFF1C9"/></g>
      <g id="${id}moon"><circle r="${R * 2.6}" fill="url(#${id}mg)"/><path d="M 0,${-R} A ${R},${R} 0 0 0 0,${R} A ${r2},${r2} 0 0 1 0,${-R} Z" fill="#FFF6DD" transform="rotate(-28)"/></g></svg>`;
    const $ = k => box.querySelector('#' + id + k);
    const stEls = [...box.querySelectorAll('.st')]; for (const n of stEls) n._p = +n.dataset.p;
    const SKY0 = [[0, '#231B15'], [.34, '#2F231A'], [.52, '#6E4B34'], [.68, '#F0A062'], [.86, '#FFD8A6'], [1, '#FFF2DA']];
    const SKY1 = [[0, '#3B2E24'], [.34, '#4C3829'], [.52, '#DE7C3F'], [.68, '#FFB36E'], [.86, '#FFE7C4'], [1, '#FFF9EA']];
    return {
      el: box,
      // d＝夜明けの進みぐあい（0＝夜、1＝朝）。tw＝星のまたたきに使う時刻
      set(d, tw = 0) {
        $('s0').setAttribute('stop-color', rgb(ramp(SKY0, d))); $('s1').setAttribute('stop-color', rgb(ramp(SKY1, d)));
        // 月：左上から右下へ沈む
        const mp = prog(d, 0, .5), mx = w * lerp(.30, .92, mp), my = h * lerp(.27, 1.16, ease.in2(mp));
        $('moon').setAttribute('transform', `translate(${mx},${my})`); $('moon').setAttribute('opacity', 1 - prog(d, .36, .5));
        $('st').setAttribute('opacity', 1 - prog(d, .22, .46));
        for (const n of stEls) n.setAttribute('opacity', (0.62 + 0.38 * Math.sin(tw * (2.2 + 3 * n._p) + n._p * 40)).toFixed(3));
        // 朝日：下からのぼる
        const sp = prog(d, .46, 1), sx2 = w * lerp(.2, .66, sp), sy2 = h * lerp(1.18, .30, ease.out2(sp));
        $('sun').setAttribute('transform', `translate(${sx2},${sy2})`); $('sun').setAttribute('opacity', prog(d, .46, .62));
      },
    };
  };

  // ---- インスタグラムのボタンや文が重なる場所（確認用。?safe=1 のときだけ出す）----
  P.safeOverlay = function () {
    if (!Q.get('safe')) return;
    const s = document.getElementById('safe'); s.style.display = 'block'; s.style.zIndex = 9;
    s.innerHTML = `<div style="position:absolute;left:0;top:0;width:1080px;height:250px;background:rgba(255,0,0,.25)"></div><div style="position:absolute;left:0;top:1500px;width:1080px;height:420px;background:rgba(255,0,0,.25)"></div><div style="position:absolute;left:930px;top:1040px;width:150px;height:460px;background:rgba(255,0,0,.25)"></div><div style="position:absolute;left:0;top:1280px;width:1080px;height:2px;background:rgba(0,0,255,.5)"></div>`;
  };

  // ---- 時刻 t の絵にする（ページの約束：window.renderFrame / samplesFor / DURATION / __ready）----
  P.start = async function (shots, draw, drawTag) {
    const END = TM.END, cuts = [TM.CUT1, TM.CUT2, TM.CUT3];
    window.DURATION = END;
    window.renderFrame = function (t) {
      t = clamp(t, 0, END - 1e-6);
      const k = t < cuts[0] ? 0 : t < cuts[1] ? 1 : t < cuts[2] ? 2 : 3;
      shots.forEach((s, i) => { s.s.style.display = i === k ? 'block' : 'none'; });
      draw[k](t);
      drawTag(t);
      return new Promise(r => requestAnimationFrame(() => requestAnimationFrame(r)));
    };
    // 動きのぼかしのために、1コマを何回に分けて撮るか（速い所は多く、ゆっくりな所は少なく）
    // スマホが倒れて伏せる所は、回りながら大きく動くので、いちばん多く撮る。
    // 早送りの場面（場面3）は、時計の長い針が1コマに何十度も回る。6回では、うすい針が扇のように並んで見えたので、32回にしてある
    window.samplesFor = t => t < FLEND + 0.1 ? 32 : t < TM.TIP - 0.05 ? 8 : t < TM.CUT1 + 0.3 ? 64 : t < TM.CUT2 ? 4 : t < TM.CUT3 ? 32 : 3;
    await Promise.all(P.waits);
    await window.renderFrame(0);
    window.__ready = true;
  };

  window.PARTS = P;
})();

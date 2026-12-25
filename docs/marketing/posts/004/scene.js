// Moffy #004「あと1本、何本目？」の絵（背景に絵を使う版）。
// 背景の4枚（bg/）は、画像生成で作った「昼の色」の部屋の絵。卵と巣は、アプリの実際の画像をそのまま重ねる。
// スマホ、窓の外（空・月・朝日）、時計の針、光と影、文字、動きは、すべてこのコードで作る。
// 夜や朝の明るさは、光の地図（kit.js）を掛け算で重ねて作る。
//   場面1  0.00〜2.95秒  寝る前。枕に立てかけたスマホで、動画がどんどん送られる
//   場面2  2.95〜4.65秒  スマホがぱたんと伏せる。暗くなり、窓の月明かりの中で、卵がひと息つく
//   場面3  4.65〜7.05秒  引きの画。スマホを伏せたまま、夜が明けていく
//   場面4  7.05〜10.0秒  朝。卵と「SNSを見ない時間で育つ」「Moffy」
// 光の決まり：卵は自分では光らない（アプリの白い卵は光らない）。明るく見えるのは、スマホ・月・朝日の光が
// 当たっているときだけ。卵のまわりの壁に丸い光を置かず、「窓から差す光の帯」と「卵の形に当たる光」で作る。
(async function () {
  const { clamp, lerp, prog, ease, noise, mix, div, T } = K;
  const P = await PARTS.init({
    bg1: 'bg/bg1.jpg', bg2: 'bg/bg2.jpg', bg3: 'bg/bg3.jpg', bg4: 'bg/bg4.jpg',
    near1: 'bg/near1.jpg', near1m: 'bg/near1_mask.png', near2: 'bg/near2.jpg', near2m: 'bg/near2_mask.png', glass2: 'bg/glass2.png', glass3: 'bg/glass3.png',
  });
  const { INK, ORANGE, FULL, TM, SHADOW } = P;
  const T1 = TM.CUT1, T2 = TM.CUT2, T3 = TM.CUT3;
  const BGL = window.BG;                                   // 背景の絵の置き場所の数字（bg/layout.js）
  P.paperOn(Q('paper', 0.28));                             // 紙のざらざら（背景の絵にもう質感があるので、うすく）
  function Q(k, d) { const v = P.Q.get(k); return v === null ? d : +v; }

  // ---- 部品 ----
  const bgImg = (parent, key) => { const im = document.createElement('img'); im.src = P.IMG[key].src; im.style.cssText = FULL; parent.appendChild(im); return im; };
  // 手前のふとん（背景の絵から切り出したもの）。背景より手前にある物として、カメラが寄るときに少し大きく動かす
  const nearImg = (parent, n, lay) => div(parent, `position:absolute;left:0;top:${lay.y}px;width:1080px;height:${lay.h}px;background:url(bg/${n}.jpg) 0 0/1080px ${lay.h}px no-repeat;-webkit-mask:url(bg/${n}_mask.png) 0 0/1080px ${lay.h}px no-repeat;mask:url(bg/${n}_mask.png) 0 0/1080px ${lay.h}px no-repeat`);
  const skyMask = (n, g) => ({ url: `bg/${n}.png`, x: g.x, y: g.y, w: g.w, h: g.h });
  // 窓から差す光の帯：ガラスの下から、ななめ下へ広がる。まん中の桟の影で2本に分かれる
  //   dx＝下でどれだけ横へずれるか、yb＝どこまで届くか、spread＝下でどれだけ広がるか
  const shaft = (L, g, y0, dx, yb, spread, col, power, blur = 34) => L.shape(c => {
    const x0 = g.x + 10, x1 = g.x + g.w - 10, xm = (x0 + x1) / 2;
    for (const [a, b, sa, sb] of [[x0, xm - 8, -spread, -spread * .08], [xm + 8, x1, spread * .08, spread]]) {
      c.beginPath(); c.moveTo(a, y0); c.lineTo(b, y0); c.lineTo(b + dx + sb, yb); c.lineTo(a + dx + sa, yb); c.closePath(); c.fill();
    }
  }, col, power, blur);

  // ---- 夜の色・光の色 ----
  const NIGHT = [Q('n', 82), Q('n', 82) - 14, Q('n', 82) - 26], GLOW = [255, 240, 216], MOON = [236, 226, 206];
  const VIG = Q('vig', 0.30);                               // 夜の場面で、画面のふちを暗くする強さ（強すぎると、上下の帯がこげ茶より黒く見える）
  const WARM = [255, Q('twg', 241), Q('twb', 222)];           // 暖かい色の部屋の中で、白い物にのる照り返しの色み
  const TOP_DOWN = [.42, 0, .58, 1, 1, Q('tdb', .50)];     // 上（窓の側）から当たる光：上が明るく、下が暗い
  const FROM_RIGHT = [1, .45, 0, .55, 1, .12];              // 右（スマホの側）から当たる光

  // =====================================================================
  // 場面1：寝る前。「あと1本、何本目？」
  // =====================================================================
  const S1 = P.mkShot('s1');
  bgImg(S1.lit, 'bg1');
  const egg1 = P.eggImg(S1.lit, 24, 1030, 250);            // 左の台の上（スマホが光っているあいだ、卵は動かない）
  const near1 = P.layer(S1.lit); nearImg(near1, 'near1', BGL.s1.near);
  const PW1 = 400, PH1 = 800, PX1 = 650, PY1 = 1432;       // スマホの大きさと、下のふちの中心
  const halo1 = div(S1.emit, `position:absolute;left:${PX1 - 680}px;top:${PY1 - PH1 / 2 - 680}px;width:1360px;height:1360px;border-radius:50%;background:radial-gradient(closest-side, rgba(255,238,210,.34), rgba(255,238,210,.12) 55%, rgba(255,238,210,0));mix-blend-mode:screen`);
  const persp1 = div(S1.emit, `${FULL};perspective:1700px;perspective-origin:650px 808px`);
  const phone1 = div(persp1, `position:absolute;left:${PX1 - PW1 / 2}px;top:${PY1 - PH1}px;width:${PW1}px;height:${PH1}px;transform-origin:50% 100%;transform-style:preserve-3d;filter:${SHADOW(0, 10, 14, .5)}`);
  const pf1 = P.mkPhoneFront(phone1, PW1, PH1);
  const drawBubble = P.mkBubble(S1.ui);
  const CX1 = 330, CY1 = 1040;                             // 寄るときの高さ（CY1）と、手前のふとんを大きくするときの中心（CX1, CY1）

  function r1(t) {
    const f = P.playFeed(pf1, t);
    // スマホ：枕にもたれている → 送るたびに小さくゆれる → 止まる → ひと呼吸おいて、手前に倒れはじめる
    const rx = 9 + f.anti - 39 * f.tip, rz = -5 + f.jolt * 0.95 + f.tip * 1.5;
    T(phone1, `translateY(${(-f.jolt * 5.5).toFixed(2)}px) rotateZ(${rz.toFixed(3)}deg) rotateX(${rx.toFixed(3)}deg)`);

    // 光：光っているのはスマホの画面だけ。枕と壁に広がり、となりの卵には、スマホの側からうっすら届く
    const gp = 0.92 + 0.08 * f.rush - 0.10 * prog(t, P.FLEND, T1) + 0.012 * noise(t * 5, 3);
    const L = S1.lm; L.begin(NIGHT);
    L.glow(PX1, 1038, 900, 900, GLOW, 0.70 * gp, 0.08);     // 足しても白く飛ばない強さにする（色がにじまない）
    L.glow(PX1, 1058, 420, 520, GLOW, 0.10 * gp, 0.2);
    P.lightEgg(L, egg1, null, GLOW, Q('e1', 0.20) * gp, FROM_RIGHT);
    L.shadowEllipse(PX1 + 6, PY1 + 2, 236, 20, 0.5, 12);   // スマホの足もとの影
    L.vignette(600, 1048, 520, 1300, VIG);
    halo1.style.opacity = (0.85 + 0.15 * f.rush).toFixed(3);

    drawBubble(t, f);

    // カメラ：ゆっくり寄っていく（だんだん速く）。手ぶれを少し。手前のふとんは、寄るぶんだけ大きく動く。
    // 横の位置は「絵を左へ何px ずらすか」で決める。左の巣のはしが、最初から最後まで、画面の左のふちから 26px ほど内側に居つづける量にしてある
    // （ある1点に向かって寄る形だと、寄るにつれて巣が左へ動き、場面の終わりに、巣の枝が画面のふちのすぐそばまで来る）。
    // 右の柱の玉は、元の絵で右はしのすぐ内側にあるので、最初のコマでは、ふちからいちばん離れる側へ寄せてある
    const mv1 = ease.io2(prog(t, 0, T1));
    const z = 1.012 + 0.085 * mv1 + 0.012 * f.rush;
    const tx1 = lerp(Q('x1a', -10.5), Q('x1b', -15), mv1);
    P.camera(S1, -tx1 / z + 2.2 * noise(t * 1.3, 1), CY1 + 2.2 * noise(t * 1.1, 2) - f.jolt * 1.2, z, 0, CY1, true);
    P.depth(near1, 1.7, CX1, CY1, z, CX1, CY1, 'translateY(-30px)');   // はじめは少し上に置く（動いたあとに、背景のふとんのふちが下からのぞかない）
  }

  // =====================================================================
  // 場面2：ぱたん。暗くなって、窓の月明かりの中で、卵がひと息
  // =====================================================================
  const S2 = P.mkShot('s2');
  bgImg(S2.lit, 'bg2');
  const G2 = BGL.s2.glass;
  // 卵：窓の下の台の上。ガラスには重ねない（窓の外の絵が、卵の上にかぶさらないように）。巣の底のまん中（303, 994）は動かさない。
  // 大きさ 330 では、卵のてっぺんが、窓の下の横木にはっきり重なる（息でふくらんでも、ガラスには届かない）。
  // 小さくして横木から離そうとすると、304〜313 では、てっぺんが横木の下の線にちょうど触れて、かえって線がつながって見える（等倍の絵で比べた）。
  // 284 まで小さくすれば離れるが、この場面の主役の卵と、その息の動きが小さくなるので、330 のままにしている
  const EW2 = Q('ew2', 330);
  const egg2 = P.eggImg(S2.lit, 303 - EW2 / 2, 994 - EW2, EW2);
  const near2 = P.layer(S2.lit); nearImg(near2, 'near2', BGL.s2.near);
  // 伏せたスマホの置き場所。カメラが寄りきったときにも、スマホの全体が画面の中に残る所にする
  // （右に置くと、寄りきったときに、手前の右の角だけが画面の外へ出て、切れ方が中途半端に見えた）
  const PW2 = 300, PH2 = 600, PX2 = Q('px2', 710), PY2 = 1208;
  // カメラ：伏せたあと、卵のほうへ寄っていく。寄りきったときの倍率と、画面のまん中に来る点
  // （寄りすぎると、伏せたスマホが右下へ出ていき、インスタグラムのボタンの下に入る。スマホが半分より多く残る値にしてある）
  // 画面のまん中に来る点の横の位置（FX2）は、寄りきったときに、物のふちが画面のふちにちょうど来ない値にする：
  // 520 では、スマホの奥の右の角が画面の右のふちに、台の脚の左の線が左のふちから 10px の所に来た。550 では、角は 40px ほど内側、脚の左の線は画面の外になる
  const Z2 = Q('z2', 1.19), FX2 = Q('fx2', 550), FY2 = Q('fy2', 920), K2 = 1.35;   // K2＝手前のふとんの近さ
  // 手前のふとんを、はじめに上へずらしておく量。背景の絵にも同じふとんが描いてあるので、カメラが寄って手前のふとんが下がったときに、
  // 背景のふとんのふちが上にのぞくと、ふちの線が二重に見える。寄りきったときにちょうど重なる量を、式で出す
  const LIFT2 = Math.ceil(((Z2 - 1) * (K2 - 1) * (Math.max(...BGL.s2.edge) - FY2) + Z2 * (K2 - 1) * (960 - FY2)) / (1 + (Z2 - 1) * K2)) + 2;
  // 当たったときの、ふとんのしわ
  const crease2 = P.add(near2, P.svg(0, 0, 1080, 1920, `<g fill="none" stroke="#B9501A" stroke-width="6" stroke-linecap="round" transform="translate(${PX2 - 800},${PY2 - 1204 + LIFT2 - 15})">
      <path d="M 540,1262 Q 500,1290 520,1330"/><path d="M 1060,1250 Q 1090,1290 1066,1336"/><path d="M 610,1432 Q 800,1462 1000,1428"/><path d="M 500,1380 Q 470,1400 486,1430"/></g>`, 'filter:blur(1.2px)'));
  // 伏せたスマホの下の影（ふとんと同じ組に置くので、カメラが動いてもずれない）
  const phSh2 = div(near2, `position:absolute;left:${PX2 - 244}px;top:${PY2 + 36 + LIFT2 - 15}px;width:500px;height:170px;border-radius:50%;background:radial-gradient(closest-side, rgba(40,26,14,.85), rgba(40,26,14,.5) 55%, rgba(40,26,14,0));opacity:0`);
  const sky2 = P.mkSky(S2.emit, G2.x, G2.y, G2.w, G2.h, 'w2', skyMask('glass2', G2));
  const nearE2 = P.layer(S2.emit);
  const persp2 = div(nearE2, `${FULL};perspective:1700px;perspective-origin:${PX2}px 720px`);
  const phone2 = div(persp2, `position:absolute;left:${PX2 - PW2 / 2}px;top:${PY2 - PH2}px;width:${PW2}px;height:${PH2}px;transform-origin:50% 100%;transform-style:preserve-3d`);
  const pFront2 = div(phone2, `position:absolute;left:0;top:0;width:${PW2}px;height:${PH2}px;backface-visibility:hidden`);
  const pf2 = P.mkPhoneFront(pFront2, PW2, PH2);
  const pBack2 = div(phone2, `position:absolute;left:0;top:0;width:${PW2}px;height:${PH2}px;backface-visibility:hidden;transform:rotateY(180deg)`, P.phoneBackHTML(PW2, PH2));
  // 当たったときに舞う、ほこり（ほんの少し・すぐ消える。白い点が長く残ると、きらきらの飾りに見えてしまう）
  const dust2 = []; { const r = K.rng(5); for (let i = 0; i < Q('dn', 9); i++) { const el = div(nearE2, `position:absolute;left:0;top:0;width:7px;height:7px;border-radius:50%;background:#EAD9BC;filter:blur(1.2px);opacity:0`); dust2.push({ el, a: -Math.PI * (0.08 + 0.84 * r()), v: 120 + 260 * r(), s: 0.45 + r() * 0.9, x0: PX2 + (r() - .5) * 420, y0: PY2 + 86 + (r() - .5) * 90, ph: r() * 7 }); } }
  const TABLE2 = [[104, 936], [511, 936], [556, 998], [50, 998]];   // 台の上の面（奥がせまい台形。壁にはみ出さない大きさにする）

  function r2(t) {
    const u = t - T1, f = P.fallPose(pf2, u), after = f.after;
    T(phone2, `translateY(${f.sink.toFixed(2)}px) rotateZ(${f.rz.toFixed(3)}deg) rotateX(${f.ang.toFixed(3)}deg)`);

    // 卵：月明かりが届いたら、ゆっくりひと息
    const br = prog(u, TM.BREATH2[0], TM.BREATH2[1]);
    const b = P.breathe(egg2, 0.25 + 0.75 * (0.5 - 0.5 * Math.cos(2 * Math.PI * br)));

    // 光：画面の光は、伏せた瞬間に消える。そのあと、窓の月明かりがゆっくり目に入ってくる
    const moon = ease.io2(prog(u, 0.22, 0.98));
    const L = S2.lm; L.begin(NIGHT);
    const ly = lerp(960, 1300, f.fall * f.fall), lr = lerp(820, 300, f.fall);
    L.glow(PX2, ly, lr, lr, GLOW, f.glow * (0.95 + 0.3 * f.fall), 0.08);
    // 月明かり：窓から光の帯が差して、台と卵に当たる。光のもとは窓（卵のまわりに丸い光は置かない）
    L.glow(G2.x + G2.w / 2, G2.y + G2.h / 2, 330, 400, MOON, Q('w2', 0.10) * moon);          // 窓のまわり（カーテンと枠）
    shaft(L, G2, G2.y + G2.h + 2, 46, 1130, 60, MOON, Q('s2', 0.05) * moon + 0.01);
    L.poly(TABLE2, MOON, Q('t2', 0.24) * moon, 5);
    P.lightEgg(L, egg2, b, MOON, Q('e2', 0.29) * moon + 0.05, TOP_DOWN);
    L.shadowEllipse(303, 986, Math.round(138 * EW2 / 330), 12, 0.34 * moon, 8);    // 巣の下の影
    phSh2.style.opacity = (0.75 * clamp(after * 8)).toFixed(3);
    L.vignette(420, 940, 560, 1350, VIG);
    sky2.set(0, t);
    // 伏せたあとの背中は、月明かりでうっすら見える
    pBack2.style.filter = `brightness(${(0.40 + 0.30 * moon).toFixed(3)})`;

    // ふとんのしわ
    crease2.style.opacity = (after > 0 ? 0.5 * (1 - Math.exp(-after * 26)) * (0.55 + 0.45 * Math.exp(-after * 2.2)) : 0).toFixed(3);
    // ほこり：ふわっと舞って、0.6秒ほどで消える
    for (const p of dust2) {
      if (after <= 0) { p.el.style.opacity = 0; continue; }
      const k = 1 - Math.exp(-after * 3.2), x = p.x0 + Math.cos(p.a) * p.v * k * 0.55 + 14 * Math.sin(after * 1.7 + p.ph), y = p.y0 + Math.sin(p.a) * p.v * k * 0.7 + 34 * after * after;
      p.el.style.opacity = (Q('do', 0.42) * clamp(after * 9) * clamp((Q('dl', 0.62) - after) / 0.34)).toFixed(3);
      T(p.el, `translate(${x.toFixed(2)}px,${y.toFixed(2)}px) scale(${p.s})`);
    }

    // カメラ：当たった瞬間に小さくゆれ、そのあと卵のほうへ寄っていく。手前のふとんとスマホは、寄るぶんだけ大きく動く
    const mv = ease.io2(prog(u, 0.30, T2 - T1));
    const z = lerp(1.014, Z2, mv);
    const fx = lerp(540, FX2, mv), fy = lerp(960, FY2, mv);
    P.camera(S2, fx + 1.6 * noise(t * 1.2, 5), fy + 1.6 * noise(t * 1.0, 6) - 9 * K.shake(after, 10, 11), z, 540, 960, true);
    P.depth(near2, K2, fx, fy, z, 540, 960, `translateY(${-LIFT2}px)`);
    P.depth(nearE2, K2, fx, fy, z, 540, 960);
  }

  // =====================================================================
  // 場面3：引きの画。夜が明ける
  // =====================================================================
  // 上に「SNSを見ない時間で育つ」の札が出るので、部屋は札より下に収まるように置いてある。
  const S3 = P.mkShot('s3');
  bgImg(S3.lit, 'bg3');
  const G3 = BGL.s3.glass;
  // 時計の針（文字盤は背景の絵。針だけを、時刻から回す）
  const CK = { x: Q('ckx', 757), y: Q('cky', 760), r: 98 };
  const hands3 = P.add(S3.lit, P.svg(CK.x - CK.r, CK.y - CK.r, CK.r * 2, CK.r * 2, `<g transform="translate(${CK.r},${CK.r})">
      <g class="hh"><line x1="0" y1="${CK.r * .12}" x2="0" y2="${-CK.r * .46}" stroke="${INK}" stroke-width="10" stroke-linecap="round"/></g>
      <g class="mh"><line x1="0" y1="${CK.r * .14}" x2="0" y2="${-CK.r * .70}" stroke="${INK}" stroke-width="7" stroke-linecap="round"/></g>
      <circle r="${CK.r * .10}" fill="${ORANGE}" stroke="${INK}" stroke-width="3"/></g>`, `filter:${SHADOW(2, 4, 3, .28)}`));
  const hh3 = hands3.querySelector('.hh'), mh3 = hands3.querySelector('.mh');
  const setClock = hours => { hh3.setAttribute('transform', `rotate(${(hours % 12) * 30})`); mh3.setAttribute('transform', `rotate(${(hours * 360) % 360})`); };
  const eggSh3 = P.eggShadow(S3.lit, 82, 996, 216, 8, 0);  // 朝日が当たったときに、壁に落ちる影
  const egg3 = P.eggImg(S3.lit, 82, 990, 216);
  // 伏せたままのスマホ（ふとんの上）。右はしはインスタグラムのボタンが重なるので、まん中寄りに置く
  const PH3 = { x: Q('p3x', 560), y: Q('p3y', 1176) };
  P.add(S3.lit, P.phoneLyingSVG(PH3.x, PH3.y));
  const PHQ3 = [[PH3.x + 14, PH3.y + 4], [PH3.x + 162, PH3.y + 2], [PH3.x + 188, PH3.y + 58], [PH3.x - 2, PH3.y + 62]];
  const sky3 = P.mkSky(S3.emit, G3.x, G3.y, G3.w, G3.h, 'w3', skyMask('glass3', G3));
  const DAY = [244, 238, 228];
  const DAWN3 = [255, 218, 174], DAWN_EGG3 = [255, Q('deg', 226), Q('deb', 174)];   // 夜明けの光の色（窓のまわり／卵に届くぶん）
  const SILL3 = G3.y + G3.h + 48;                          // 窓の下のふち（光が差しはじめる高さ）
  const TABLE3 = [[70, 1164], [312, 1164], [344, 1208], [36, 1208]];   // 台の上の面

  function r3(t) {
    const v = t - T2;
    const d = ease.io2(prog(v, 0.05, 2.12));            // 夜明けの進みぐあい（0＝夜、1＝朝）
    // 部屋の明るさ：空が白みはじめるのに合わせて、早めに上がりはじめる
    // （月が沈んでから朝日が届くまでのあいだに、卵が暗く沈まない。卵そのものに光は足さない）
    const lit = ease.io2(prog(d, Q('la', 0.14), Q('lb', 0.90)));
    const amb = mix(NIGHT, DAY, lit);
    const L = S3.lm; L.begin(amb);
    // 卵：早送りなので、息も速い
    const b = P.breathe(egg3, 0.5 - 0.5 * Math.cos(2 * Math.PI * v / 0.6));
    // 月明かり：窓から差す光の帯。月が沈むにつれて右へ流れ、消える
    const mo = 1 - prog(d, 0.30, 0.52), mdx = lerp(40, 150, prog(d, 0, .5));
    L.glow(G3.x + G3.w / 2, G3.y + G3.h / 2, 300, 340, MOON, Q('w3', 0.10) * mo);
    shaft(L, G3, G3.y + G3.h + 2, mdx, 1300, 50, MOON, Q('s3', 0.13) * mo, 30);
    L.poly(TABLE3, MOON, Q('t3', 0.24) * mo, 4);
    P.lightEgg(L, egg3, b, MOON, Q('e3', 0.33) * mo, TOP_DOWN);
    L.poly(PHQ3, MOON, 0.24 * (1 - prog(d, 0.30, 0.62)), 4);   // 伏せたスマホにも、うすい月明かり（「置いたままのスマホ」が、暗い場面でも見えるように）
    // 夜明け：窓の外が赤くなると、窓のまわりがほんのり暖かくなる
    const dawn = Math.sin(Math.PI * prog(d, Q('da', 0.30), 0.94));
    L.glow(G3.x + G3.w / 2, G3.y + G3.h / 2 + 60, 560, 640, DAWN3.map((c, i) => Math.max(0, c - amb[i])), Q('dp', 0.6) * dawn);
    // 同じ夜明けの光が、上（窓の側）から卵にも届く。足すのは「夜明けの色 − いまの部屋の明るさ」まで（卵が自分で光っては見えない強さ）
    P.lightEgg(L, egg3, b, DAWN_EGG3.map((c, i) => Math.max(0, c - amb[i])), Q('de', 0.45) * dawn * (1 - Q('dlf', 0.8) * lit * lit), TOP_DOWN);
    // 朝日：窓から差す光の帯が、右から左へ、卵のほうへすべってくる
    // （足しても白く飛ばないよう、「日なたの色 − いまの部屋の明るさ」だけを足す。ふちに色がにじまない）
    const su = prog(d, 0.52, 1.0), sx = lerp(470, 0, ease.out2(su)), sunny = mix([255, 226, 180], [255, 251, 238], su);
    const sp = ease.out2(prog(su, 0, .45));
    L.poly([[36 + sx, SILL3], [420 + sx, SILL3], [650 + sx, 1720], [120 + sx, 1720]], sunny.map((c, i) => Math.max(0, c - amb[i])), sp, 40);
    // 影
    T(eggSh3, `translateX(${lerp(34, 18, su).toFixed(2)}px)`);
    eggSh3.style.opacity = (0.22 * sp * prog(su, .35, .8)).toFixed(3);
    L.shadowEllipse(190, 1203, 92, 9, 0.30, 6);            // 巣の下
    L.shadowEllipse(PH3.x + 96, PH3.y + 62, 100, 9, 0.34, 6);   // スマホの下
    // 白い卵に、暖かい色の部屋の照り返しをのせる（のせないと、卵だけが冷たい灰色に見えて浮く）
    // 夜明けのあいだは濃く、朝になったら半分ほどに（朝まで濃いままだと、白い卵が黄ばんで見える）
    P.tintEgg(L, egg3, b, [255, Q('tg3', 244), Q('tb3', WARM[2])], Q('tw', 0.5) * lit + Q('twd', 0.5) * dawn);
    L.vignette(480, 1100, 620, 1450, lerp(VIG, 0.08, lit));
    sky3.set(d, t);
    // 時計：23時20分 → 6時40分
    setClock(23 + 20 / 60 + (7 + 20 / 60) * d);
    // カメラ：早送りの場面なので、ほぼ据え置きで、少しだけ寄る。画面の左のふちに合わせたまま寄る（台の左のはしは、ふちから 23px ほど内側に居つづける）。
    // ベッドは、はじめから画面の右の外まで続く大きさで映す。元の絵では、ベッドの右の柱・ふとんの右の輪郭・枕の右の角が、絵の右はしの近くに集まっている。
    // 部屋の全部を映してから寄ると、柱が細い切れはしになって残り、終わりには、ふとんの右の輪郭が画面の右のふちにちょうど重なった。
    // 1.10倍から始めると、こんどは枕の角が右のふちに触れた。1.14倍なら、枕は角の 35px ほど手前で、ななめに切れる
    const mv = ease.io2(prog(v, 0, 2.4));
    // 寄るときの中心の高さは、札より上に置く（カーテンの棒が、札から離れる向きへ動く。棒の玉と札のすき間は 40px より広い）
    P.camera(S3, 0, Q('c3y', 340), lerp(Q('z3a', 1.14), Q('z3', 1.17), mv), 0, Q('c3y', 340), true);
  }

  // =====================================================================
  // 場面4：朝。卵と決まりの言葉
  // =====================================================================
  const S4 = P.mkShot('s4');
  bgImg(S4.lit, 'bg4');
  // ただよう、ほこりの粒（朝の光の中。卵のうしろに置くので、卵には重ならない）
  const motes = []; { const r = K.rng(21); for (let i = 0; i < 26; i++) { const s = 4 + r() * 7; const el = div(S4.lit, `position:absolute;left:0;top:0;width:${s}px;height:${s}px;border-radius:50%;background:#FFFFFF;box-shadow:0 0 ${s * 1.2}px ${s * .5}px rgba(255,255,255,.85);opacity:0`); motes.push({ el, x: 500 + r() * 600, y: 690 + r() * 430, vx: -8 - r() * 16, vy: -4 - r() * 12, ph: r() * 7, tw: 1.2 + r() * 2, a: .35 + r() * .6 }); } }
  // 卵と巣の大きさ（EW4）と置き場所。巣の底は、台の上の面の手前（y 1278）に合わせる。
  // 卵と巣の画像は、台（背景の絵）とは別の層なので、カメラの倍率とは別に、大きさを決められる。
  // 台を大きく映す（1.41倍〜）ので、卵の画像は、そのぶん小さく置く。大きいままだと、息でいちばんふくらんだときに、
  // 卵のてっぺんが、壁の光の上のふちのすぐ下（17px）まで来て、てっぺんが光のふちに触れそうに見えた
  const EW4 = Q('ew4', 470), K4 = EW4 / 540, EX4 = 540 - EW4 / 2, EY4 = 1278 - EW4;
  const eggSh4 = P.eggShadow(S4.lit, EX4 + 70 * K4, EY4 + 24 * K4, EW4, 30 * K4, 0.20);
  const egg4 = P.eggImg(S4.lit, EX4, EY4, EW4);
  const drawBrand = P.mkBrand(S4.ui);
  const SHADE4 = [Q('sh', 234), Q('sh', 234) - 8, Q('sh', 234) - 22];   // 日かげの明るさ（日なたは 255＝背景の絵の色そのまま）。暗くしすぎると、前の場面より壁が沈む。明るくしすぎると、窓の形の光が見えなくなる
  const SUN4 = SHADE4.map(c => 255 - c);
  // 窓の外の木の枝（影だけが壁に映る）。葉は、枝にそって左右に付く。
  // いまは使っていない（濃さ 0）。「窓の形の光＋葉の影」は広告の見本でよく見る組み合わせで、この話には木が出てこないので、光だけにした。?leaf=0.62 で出せる
  const SPRIG = (() => {
    const r = K.rng(77), at = u => { const a = [0, 0], c = [-230, 20], b = [-470, 250]; return [(1 - u) * (1 - u) * a[0] + 2 * u * (1 - u) * c[0] + u * u * b[0], (1 - u) * (1 - u) * a[1] + 2 * u * (1 - u) * c[1] + u * u * b[1]]; };
    const lf = [];
    for (let i = 0; i < 9; i++) { const u = 0.12 + i * 0.105, [x, y] = at(u), side = i % 2 ? 1 : -1; lf.push({ x, y, len: 96 + r() * 52, wd: 26 + r() * 14, a: (side > 0 ? 62 : -118) + (r() - .5) * 30 + 28, ph: r() * 7 }); }
    return lf;
  })();
  const rr = (c, x, y, w, h, r) => { c.beginPath(); c.moveTo(x + r, y); c.arcTo(x + w, y, x + w, y + h, r); c.arcTo(x + w, y + h, x, y + h, r); c.arcTo(x, y + h, x, y, r); c.arcTo(x, y, x + w, y, r); c.closePath(); c.fill(); };
  const TABLE4 = [[146, 1158], [934, 1158], [1026, 1280], [54, 1280]];   // 台の上の面

  function r4(t) {
    const w = t - T3;
    // 卵：アプリの白い卵と同じ、ゆっくりした息（1回）。動かすのは息だけ。吐ききる前に動画が終わるので、最後のコマまで動いている
    const b = P.breathe(egg4, 0.5 - 0.5 * Math.cos(2 * Math.PI * clamp((w - 0.15) / Q('br4', 3.4))));
    const L = S4.lm; L.begin(SHADE4);
    // 窓の形の日ざしが、壁に映る。光のかたちは、ごくゆっくり動く
    const dx = -18 * w / 3, dy = 6 * w / 3;
    L.shape(c => {
      c.save(); c.translate(452 + dx, Q('wl4', 751) + dy); c.transform(1, 0, -0.16, 1, 0, 0);   // 光の上のふちは、「Moffy」の字の下のはしに重ならない高さにする
      rr(c, 0, 0, 300, 300, 10); rr(c, 320, 0, 300, 300, 10); rr(c, 0, 320, 300, 330, 10); rr(c, 320, 320, 300, 330, 10);
      c.restore();
      // 枝と葉の影（光が抜ける）
      c.globalCompositeOperation = 'destination-out'; c.globalAlpha = Q('leaf', 0);
      c.save(); c.translate(1128 + dx, 704 + dy); c.rotate((3.4 * Math.sin(w * 1.5) + 1.6 * Math.sin(w * 2.6 + 1)) * Math.PI / 180);
      c.lineWidth = 10; c.lineCap = 'round'; c.beginPath(); c.moveTo(0, 0); c.quadraticCurveTo(-230, 20, -470, 250); c.stroke();
      for (const l of SPRIG) {
        c.save(); c.translate(l.x, l.y); c.rotate((l.a + 12 * Math.sin(w * 2.1 + l.ph) + 5 * Math.sin(w * 3.7 + l.ph * 2)) * Math.PI / 180);
        c.beginPath(); c.moveTo(0, 0); c.quadraticCurveTo(l.len * .5, -l.wd, l.len, 0); c.quadraticCurveTo(l.len * .5, l.wd, 0, 0); c.fill(); c.restore();
      }
      c.restore();
      // 台より下には映さない（日ざしが映るのは壁）
      c.globalAlpha = 1; c.fillRect(-200, 1147, 1500, 900);
    }, SUN4, 1, 7);
    // 台の上と卵には、日が当たっている（卵と巣は、アプリの画像の色そのままになる）
    L.poly(TABLE4, SUN4, 1, 9);
    P.lightEgg(L, egg4, b, SUN4, 1);
    P.tintEgg(L, egg4, b, WARM, Q('tw4', 0));               // 最後の場面の卵は、アプリの画像の色のまま（色みをのせるなら ?tw4=0.5 などで試せる）
    // 卵の下の、台に落ちる影
    L.shadowEllipse(540 + 20 * K4, 1278 - 14 * K4, 250 * K4, 22 * K4, 0.30, 14);
    L.shadowEllipse(540 + 136 * K4, 1278 - 6 * K4, 200 * K4, 18 * K4, 0.14, 26);
    L.vignette(540, 900, 700, 1500, 0.08);
    for (const m of motes) {
      const x = m.x + m.vx * w + 12 * Math.sin(w * .9 + m.ph), y = m.y + m.vy * w + 9 * Math.sin(w * .7 + m.ph * 1.7);
      m.el.style.opacity = (0.7 * m.a * (0.55 + 0.45 * Math.sin(w * m.tw + m.ph)) * clamp(w * 3) * clamp((1140 - y) / 40)).toFixed(3);
      T(m.el, `translate(${x.toFixed(2)}px,${y.toFixed(2)}px)`);
    }
    drawBrand(w);
    // カメラ：ごくゆっくり寄る
    // 最後のコマまで同じ速さで寄る（リールは頭へ戻って繰り返すので、終わりで止めない）。
    // 台は、はじめから左右とも画面の外まで続くように映す。元の絵の台は、絵の幅いっぱい（左右に 26px ずつ壁が見える）に描いてある。
    // 1.10倍から寄ると、台の丸い角のいちばん外の所が、画面のふちのすぐ外に来て、台の横の面の下の丸みまで見えた（入りきらなかったように見える）。
    // 1.18倍から寄ると、こんどは、脚の外の線が、寄りきったときに画面のふちから 8px の所に来た。
    // 1.27倍から寄ると、脚の外の線は画面の外になったが、台の奥の丸い角が、下がりはじめた所で、画面の左右のふちに切られた
    // （ふちの所で、線が 13px 下がって見える。角が見えきっても、外に出きってもいない）。
    // 元の絵で測ると、台の上の面の奥の線がまっすぐなのは、横 156〜924 のあいだ。1.41倍から寄れば、画面に入るのは、そのあいだだけになる。
    // このとき、脚の内側の線は、画面のふちから 60〜73px 内側。下の横木の上の線（元の絵で縦 1644）は、画面の下のふちの外
    // （寄るときの中心を、縦 934 より上に置いたとき。それより下に置くと、横木の線が、下のふちのすぐ内側に来る）。
    // 倍率を決めるときは、こうして、元の絵の線の場所を先に全部測ってから、どの線も「ふちから 40px より内側」か「外」になる値を選ぶ
    P.camera(S4, 540, Q('c4y', 930), Q('z4a', 1.41) + Q('z4b', 0.04) * prog(w, 0, 2.95), 540, Q('c4y', 930), true);
  }

  P.safeOverlay();
  await P.start([S1, S2, S3, S4], [r1, r2, r3, r4], P.mkTag());
})().catch(e => { console.log('場面の準備でエラー: ' + (e && e.stack || e)); });

// 汎用の部品（どの動画でも使い回せる）。動きの計算、乱数、色、文字、紙の質感、光の地図。
// ページは「時刻 t を渡すと、その瞬間の絵になる」ように作る。CSS のアニメーションは使わない
// （1コマずつ撮るので、時刻から計算できる動きだけにする）。
(function () {
  const K = {};

  // ---- 数の扱い ----
  K.clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x));
  K.lerp = (a, b, t) => a + (b - a) * t;
  // 時刻 t が a〜b のどこにいるか（0〜1）
  K.prog = (t, a, b) => K.clamp((t - a) / (b - a));
  K.remap = (t, a, b, c, d, ease) => K.lerp(c, d, (ease || (x => x))(K.prog(t, a, b)));

  // ---- 動きの緩急（イージング）----
  K.ease = {
    lin: t => t,
    in2: t => t * t, out2: t => 1 - (1 - t) * (1 - t), io2: t => t < .5 ? 2 * t * t : 1 - Math.pow(-2 * t + 2, 2) / 2,
    in3: t => t * t * t, out3: t => 1 - Math.pow(1 - t, 3), io3: t => t < .5 ? 4 * t * t * t : 1 - Math.pow(-2 * t + 2, 3) / 2,
    out4: t => 1 - Math.pow(1 - t, 4), out5: t => 1 - Math.pow(1 - t, 5),
    ioSine: t => -(Math.cos(Math.PI * t) - 1) / 2,
    // 行きすぎてから戻る（ぽんと弾む）
    outBack: (t, s = 1.70158) => 1 + (s + 1) * Math.pow(t - 1, 3) + s * Math.pow(t - 1, 2),
  };
  // ばね：0 から 1 へ、ゆれながら落ち着く。freq＝ゆれの速さ、damp＝おさまる速さ
  K.spring = (t, freq = 3, damp = 6) => t <= 0 ? 0 : 1 - Math.exp(-damp * t) * Math.cos(2 * Math.PI * freq * t);
  // 一発の衝撃：0 → ゆれ → 0（当たった瞬間のゆれに使う）
  K.shake = (t, freq = 9, damp = 9) => t <= 0 ? 0 : Math.exp(-damp * t) * Math.sin(2 * Math.PI * freq * t);

  // ---- 乱数（毎回同じ結果になるもの）----
  K.rng = seed => { let a = seed >>> 0; return () => { a |= 0; a = a + 0x6D2B79F5 | 0; let t = Math.imul(a ^ a >>> 15, 1 | a); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296; }; };
  const hash = (i, seed) => { let x = Math.sin(i * 127.1 + seed * 311.7) * 43758.5453; return x - Math.floor(x); };
  // なめらかにゆらぐ値（−1〜1）。手ぶれや、ただよう粒に使う
  K.noise = (x, seed = 0) => { const i = Math.floor(x), f = x - i, u = f * f * (3 - 2 * f); return (K.lerp(hash(i, seed), hash(i + 1, seed), u)) * 2 - 1; };

  // ---- 色 ----
  K.hex = h => { h = h.replace('#', ''); return [parseInt(h.slice(0, 2), 16), parseInt(h.slice(2, 4), 16), parseInt(h.slice(4, 6), 16)]; };
  K.mix = (c1, c2, t) => { const a = typeof c1 === 'string' ? K.hex(c1) : c1, b = typeof c2 === 'string' ? K.hex(c2) : c2; return [0, 1, 2].map(i => a[i] + (b[i] - a[i]) * t); };
  K.rgb = (c, al) => { const [r, g, b] = (typeof c === 'string' ? K.hex(c) : c).map(v => Math.round(K.clamp(v, 0, 255))); return al === undefined ? `rgb(${r},${g},${b})` : `rgba(${r},${g},${b},${al})`; };
  // いくつかの色を、0〜1 の位置で順につなぐ（空の色の移り変わりなど）
  K.ramp = (stops, t) => { t = K.clamp(t); for (let i = 1; i < stops.length; i++) if (t <= stops[i][0]) { const [a, ca] = stops[i - 1], [b, cb] = stops[i]; return K.mix(ca, cb, (t - a) / (b - a || 1)); } return K.hex(stops[stops.length - 1][1]); };

  // ---- 要素を作る ----
  K.svgNS = 'http://www.w3.org/2000/svg';
  K.div = (parent, css = '', html = '') => { const d = document.createElement('div'); d.style.cssText = css; if (html) d.innerHTML = html; if (parent) parent.appendChild(d); return d; };
  K.T = (el, s) => { el.style.transform = s; };

  // ---- 文字（太くて丸みのある字）----
  // 丸ゴシックのフォントが無いパソコンでも、丸ゴシックに見える字を作る：
  // 細い字（weight 200）に、同じ色の太くて丸いふち（字の大きさの 0.10 倍）を付ける。
  // 丸いペンで骨組みをなぞった形になるので、線の太さがそろい、端と角が丸くなる。
  // 元の字を太く（500）してふちを付けると、「時」「間」「育」のような画数の多い字の中がつぶれる。
  // K.FONT を差し替えれば、ほかのフォント（Zen Maru Gothic など）に替えられる。
  //
  // 画数の多い字は、ふちを太くすると、細い字が元でも中の白い所が埋まる（横の線どうしが近いから）。
  // そういう字には「だ円のペン」を使う：pen = [横の半径, 縦の半径]（字の大きさに対する割合）。
  // 横に長いだ円でなぞるので、横の線は細く、縦の線は太くなる。売っている太い書体が、画数の多い字でしているのと同じ工夫。
  // だ円は、横にずらした丸いふちを何枚も重ねて作る（丸の半径を、ずらした量に合わせて小さくしていく）。
  K.FONT = { family: "'Noto Sans JP'", weight: 200, round: 0.10 };
  K.textSVG = (str, o = {}) => {
    const size = o.size || 80, fill = o.fill || '#4A3B2E', w = o.w || 1080, h = o.h || Math.round(size * 1.5);
    const f = o.font || K.FONT, round = (o.round !== undefined ? o.round : f.round) * size;
    const ls = o.ls !== undefined ? o.ls : 0;
    // str は文字列か、[文字, 手前の詰め(em), だ円のペン] の配列（「、」のあとの空きを詰めるとき・画数の多い字を描くときに使う）
    const items = Array.isArray(str) ? str : [[str]];
    const layer = (off, sw) => `<text x="${o.cx !== undefined ? o.cx : w / 2}" y="${o.base !== undefined ? o.base : Math.round(h * 0.5 + size * 0.36)}" text-anchor="${o.anchor || 'middle'}"${off ? ` transform="translate(${off.toFixed(3)},0)"` : ''} ` +
      `style="font-family:${f.family};font-weight:${o.weight || f.weight};font-size:${size}px;fill:${fill};stroke:${fill};stroke-width:${round}px;stroke-linejoin:round;stroke-linecap:round;paint-order:stroke fill;letter-spacing:${ls}px">` +
      items.map(([s, dx, pen]) => { const v = sw(pen); return `<tspan dx="${(dx || 0) * size}"${v === undefined ? '' : v === null ? ' style="fill:none;stroke:none"' : ` style="stroke-width:${v.toFixed(3)}px"`}>${s}</tspan>`; }).join('') + `</text>`;
    // まん中の1枚：ふつうの字は丸いふち、だ円のペンの字は、縦の半径の丸
    let out = layer(0, pen => pen ? 2 * pen[1] * size : undefined);
    // だ円のペンの字だけを、横にずらして重ねる（ほかの字は、場所だけ取って描かない）
    const pens = []; for (const it of items) if (it[2] && !pens.includes(it[2])) pens.push(it[2]);
    for (const pn of pens) {
      const a = pn[0] * size, b = pn[1] * size, c2 = a * a - b * b; if (c2 <= 0) continue;
      const m = c2 / a, N = 4;
      for (let i = 1; i <= N; i++) for (const sg of [-1, 1]) { const x0 = sg * m * i / N; out += layer(x0, pen => pen === pn ? 2 * b * Math.sqrt(Math.max(0, 1 - x0 * x0 / c2)) : null); }
    }
    return `<svg xmlns="${K.svgNS}" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}" style="position:absolute;left:${o.x !== undefined ? o.x : 0}px;top:${o.y !== undefined ? o.y : 0}px;overflow:visible">` + out + `</svg>`;
  };
  // 文字列を、字ごとのペンの指定つきの配列にする。rules = [[正規表現, だ円のペン], ...]（当てはまらない字は、ふつうの丸いふち）
  // 同じ描き方の字はまとめるので、字と字のあいだの詰まり方は変わらない。
  // gaps = [[正規表現, 手前をあける量(em)], ...]：太いふちを付けると、となりの字に触れそうになる字の、手前だけをあける
  K.pens = (str, rules, gaps = []) => {
    const out = [];
    for (const ch of str) {
      const r = rules.find(([re]) => re.test(ch)), pen = r ? r[1] : undefined, g = gaps.find(([re]) => re.test(ch));
      if (!g && out.length && out[out.length - 1][2] === pen) out[out.length - 1][0] += ch; else out.push([ch, g ? g[1] : 0, pen]);
    }
    return out;
  };

  // ---- 紙の質感（ざらざら）----
  // 画面全体に重ねる。平らな色が、切り紙のように見える。
  K.paperTexture = (w, h, seed = 7, strength = 1) => {
    const c = document.createElement('canvas'); c.width = w; c.height = h; const x = c.getContext('2d');
    const im = x.createImageData(w, h), r = K.rng(seed);
    for (let i = 0; i < w * h; i++) { const v = 128 + (r() - 0.5) * 46 * strength + (r() - 0.5) * 22 * strength; im.data[i * 4] = im.data[i * 4 + 1] = im.data[i * 4 + 2] = v; im.data[i * 4 + 3] = 255; }
    x.putImageData(im, 0, 0);
    // 紙の繊維（細い線を少し）
    x.globalAlpha = 0.05 * strength; x.lineWidth = 1;
    for (let i = 0; i < 900; i++) { const px = r() * w, py = r() * h, a = r() * Math.PI, l = 6 + r() * 26; x.strokeStyle = r() < .5 ? '#fff' : '#000'; x.beginPath(); x.moveTo(px, py); x.lineTo(px + Math.cos(a) * l, py + Math.sin(a) * l); x.stroke(); }
    return c.toDataURL('image/png');
  };

  // ---- 画像を読み込む ----
  K.loadImages = map => Promise.all(Object.entries(map).map(([k, src]) => new Promise((res, rej) => { const im = new Image(); im.onload = () => res([k, im]); im.onerror = () => rej(new Error('読み込めません: ' + src)); im.src = src; }))).then(a => Object.fromEntries(a));
  // 画像の形だけを1色で塗ったもの（影を落とすときに使う）
  K.silhouette = (img, color = '#000') => { const c = document.createElement('canvas'); c.width = img.naturalWidth; c.height = img.naturalHeight; const x = c.getContext('2d'); x.drawImage(img, 0, 0); x.globalCompositeOperation = 'source-in'; x.fillStyle = color; x.fillRect(0, 0, c.width, c.height); return c; };

  // ---- 光の地図 ----
  // 絵は「昼の色」で描いておき、その上に「どこが明るいか」の地図を掛け算で重ねる。
  // 暗い部屋・スマホの光・月明かり・朝日を、同じ絵のまま作り分けられる。
  // 使い方：const lm = K.lightmap(parent, {x,y,w,h,scale}); 毎コマ lm.begin(暗さの色) → lm.glow(...) / lm.poly(...) / lm.lightImage(...) / lm.tintImage(...) / lm.shadow...(...)
  K.lightmap = (parent, o) => {
    const s = o.scale || 0.5, c = document.createElement('canvas');
    c.width = Math.round(o.w * s); c.height = Math.round(o.h * s);
    c.style.cssText = `position:absolute;left:${o.x}px;top:${o.y}px;width:${o.w}px;height:${o.h}px;mix-blend-mode:multiply;pointer-events:none`;
    parent.appendChild(c);
    const x = c.getContext('2d');
    const api = {
      canvas: c, ctx: x,
      begin(col) { x.setTransform(1, 0, 0, 1, 0, 0); x.filter = 'none'; x.globalAlpha = 1; x.globalCompositeOperation = 'source-over'; x.fillStyle = K.rgb(col); x.fillRect(0, 0, c.width, c.height); x.setTransform(s, 0, 0, s, -o.x * s, -o.y * s); },
      // 丸い光。col は光の色、power は強さ（0〜）、rx/ry は広がり
      glow(cx, cy, rx, ry, col, power = 1, core = 0.0) {
        if (power <= 0.002) return; x.save(); x.globalCompositeOperation = 'lighter'; x.translate(cx, cy); x.scale(1, ry / rx);
        const g = x.createRadialGradient(0, 0, 0, 0, 0, rx), cc = (typeof col === 'string' ? K.hex(col) : col).map(v => v * Math.min(1, power));
        g.addColorStop(0, K.rgb(cc)); if (core > 0) g.addColorStop(core, K.rgb(cc));
        g.addColorStop(core + (1 - core) * 0.35, K.rgb(cc.map(v => v * 0.55))); g.addColorStop(core + (1 - core) * 0.68, K.rgb(cc.map(v => v * 0.16))); g.addColorStop(1, 'rgb(0,0,0)');
        x.fillStyle = g; x.beginPath(); x.arc(0, 0, rx, 0, 7); x.fill(); x.restore();
      },
      // 多角形の光（窓から差す光など）。blur でふちをぼかす
      poly(pts, col, power = 1, blur = 20) {
        if (power <= 0.002) return; x.save(); x.globalCompositeOperation = 'lighter'; x.filter = `blur(${blur * s}px)`;
        x.fillStyle = K.rgb((typeof col === 'string' ? K.hex(col) : col).map(v => v * Math.min(1, power)));
        x.beginPath(); pts.forEach(([px, py], i) => i ? x.lineTo(px, py) : x.moveTo(px, py)); x.closePath(); x.fill(); x.restore();
      },
      // 物の形の光：画像の形（透けていない所）だけを明るくする。まわりの壁は明るくならない。
      // 「光っている物」ではなく「光が当たっている物」に見せたいときに使う（丸い光を物に重ねると、物が自分で光って見える）。
      // o.shade = [x0, y0, x1, y1, k0, k1]：画像の中の (x0,y0) で k0 倍、(x1,y1) で k1 倍（0〜1 の位置）。光が当たる側を明るくする
      lightImage(img, dx, dy, dw, dh, col, power = 1, o = {}) {
        if (power <= 0.002) return;
        const iw = img.naturalWidth || img.width, ih = img.naturalHeight || img.height;
        const tmp = api._tmp || (api._tmp = document.createElement('canvas'));
        if (tmp.width !== iw || tmp.height !== ih) { tmp.width = iw; tmp.height = ih; }
        const y = tmp.getContext('2d'), cc = (typeof col === 'string' ? K.hex(col) : col).map(v => v * Math.min(1, power));
        y.globalCompositeOperation = 'source-over'; y.clearRect(0, 0, iw, ih);
        if (o.shade) { const [x0, y0, x1, y1, k0, k1] = o.shade, g = y.createLinearGradient(x0 * iw, y0 * ih, x1 * iw, y1 * ih); g.addColorStop(0, K.rgb(cc.map(v => v * k0))); g.addColorStop(1, K.rgb(cc.map(v => v * k1))); y.fillStyle = g; }
        else y.fillStyle = K.rgb(cc);
        y.fillRect(0, 0, iw, ih);
        y.globalCompositeOperation = 'destination-in'; y.drawImage(img, 0, 0, iw, ih);
        x.save(); x.globalCompositeOperation = 'lighter'; if (o.blur) x.filter = `blur(${o.blur * s}px)`;
        if (o.rot) { x.translate(dx + dw * (o.ox ?? .5), dy + dh * (o.oy ?? .96)); x.rotate(o.rot * Math.PI / 180); x.scale(o.sc || 1, o.sc || 1); x.drawImage(tmp, -dw * (o.ox ?? .5), -dh * (o.oy ?? .96), dw, dh); }
        else if (o.sc) { const ox = dx + dw * (o.ox ?? .5), oy = dy + dh * (o.oy ?? .96); x.translate(ox, oy); x.scale(o.sc, o.sc); x.drawImage(tmp, dx - ox, dy - oy, dw, dh); }
        else x.drawImage(tmp, dx, dy, dw, dh);
        x.restore();
      },
      // 物の形の色み：画像の形の中だけ、いまの光に色を掛ける（明るさは上げない。色だけを寄せる）。
      // 白い物は、まわりが暖かい色の部屋の中では、照り返しで少し暖かい色になる。それをのせないと、
      // 白い物だけが冷たい灰色に見えて、「あとから貼った」ように浮く。amount＝0 で何もしない、1 で col をそのまま掛ける。
      // 光を足す lightImage のあとに呼ぶ（掛け算なので、順番で結果が変わる）
      tintImage(img, dx, dy, dw, dh, col, amount = 1, o = {}) {
        if (amount <= 0.002) return;
        const iw = img.naturalWidth || img.width, ih = img.naturalHeight || img.height;
        const tmp = api._tmp || (api._tmp = document.createElement('canvas'));
        if (tmp.width !== iw || tmp.height !== ih) { tmp.width = iw; tmp.height = ih; }
        const y = tmp.getContext('2d'), cc = (typeof col === 'string' ? K.hex(col) : col).map(v => 255 + (v - 255) * Math.min(1, amount));
        y.globalCompositeOperation = 'source-over'; y.clearRect(0, 0, iw, ih); y.fillStyle = K.rgb(cc); y.fillRect(0, 0, iw, ih);
        y.globalCompositeOperation = 'destination-in'; y.drawImage(img, 0, 0, iw, ih);
        x.save(); x.globalCompositeOperation = 'multiply'; if (o.blur) x.filter = `blur(${o.blur * s}px)`;
        if (o.sc) { const ox = dx + dw * (o.ox ?? .5), oy = dy + dh * (o.oy ?? .96); x.translate(ox, oy); x.scale(o.sc, o.sc); x.drawImage(tmp, dx - ox, dy - oy, dw, dh); }
        else x.drawImage(tmp, dx, dy, dw, dh);
        x.restore();
      },
      // 自由な形の光：fn(ctx) で、光の当たる所を白で描く。光をさえぎる物（葉の影など）は、fn の中で
      // ctx.globalCompositeOperation = 'destination-out' にして描くと、その形だけ光が抜ける。
      // できた形を、色 col・強さ power の光として足す（blur でふちをぼかす）
      shape(fn, col, power = 1, blur = 0) {
        if (power <= 0.002) return;
        const t = api._lay || (api._lay = document.createElement('canvas'));
        if (t.width !== c.width || t.height !== c.height) { t.width = c.width; t.height = c.height; }
        const y = t.getContext('2d');
        y.setTransform(1, 0, 0, 1, 0, 0); y.globalCompositeOperation = 'source-over'; y.globalAlpha = 1; y.filter = 'none'; y.clearRect(0, 0, t.width, t.height);
        y.setTransform(s, 0, 0, s, -o.x * s, -o.y * s); y.fillStyle = '#fff'; y.strokeStyle = '#fff';
        fn(y);
        y.setTransform(1, 0, 0, 1, 0, 0); y.globalCompositeOperation = 'source-in'; y.globalAlpha = 1; y.filter = 'none';
        y.fillStyle = K.rgb((typeof col === 'string' ? K.hex(col) : col).map(v => v * Math.min(1, power))); y.fillRect(0, 0, t.width, t.height);
        x.save(); x.setTransform(1, 0, 0, 1, 0, 0); x.globalCompositeOperation = 'lighter'; if (blur) x.filter = `blur(${blur * s}px)`; x.drawImage(t, 0, 0); x.restore();
      },
      // 影（画像や図形の形を、暗く・ぼかして重ねる）
      shadowImage(img, dx, dy, dw, dh, alpha = 0.5, blur = 14) {
        if (alpha <= 0.002) return; x.save(); x.globalCompositeOperation = 'multiply'; x.filter = `blur(${blur * s}px)`; x.globalAlpha = 1;
        // 掛け算で暗くするので、白地に影の色を置く
        x.globalAlpha = alpha; x.drawImage(img, dx, dy, dw, dh); x.restore();
      },
      shadowEllipse(cx, cy, rx, ry, alpha = 0.5, blur = 14, col = '#000') {
        if (alpha <= 0.002) return; x.save(); x.globalCompositeOperation = 'multiply'; x.filter = `blur(${blur * s}px)`; x.globalAlpha = alpha; x.fillStyle = col;
        x.beginPath(); x.ellipse(cx, cy, rx, ry, 0, 0, 7); x.fill(); x.restore();
      },
      // 画面のふちを少し暗く落とす
      vignette(cx, cy, r0, r1, alpha = 0.5) {
        x.save(); x.globalCompositeOperation = 'multiply'; const g = x.createRadialGradient(cx, cy, r0, cx, cy, r1);
        g.addColorStop(0, 'rgba(255,255,255,1)'); const v = Math.round(255 * (1 - alpha)); g.addColorStop(1, `rgb(${v},${v},${v})`);
        x.fillStyle = g; x.fillRect(o.x, o.y, o.w, o.h); x.restore();
      },
    };
    return api;
  };

  window.K = K;
})();

# 背景の絵の下ごしらえ：画像生成で作った元の絵（1024×1536）を、動画の大きさ（1080×1920）に合わせる。
#   py prepare.py 元の絵のフォルダ 出力フォルダ（＝この bg フォルダ）
# 元の絵（room.png / mid.png / bed.png / close.png）は大きいので、リポジトリには入れていない。
# やること
#   1. 横幅を 1080 に合わせて拡大し、上に壁を継ぎ足す（文字の札を置く場所。壁の模様を折り返してつなぐ）
#   2. 下が足りない絵は、ふとんを折り返して継ぎ足す（下のはしで切れている水玉は、丸の形に直す）
#   3. 窓ガラス（水色で塗ってある所）の形を取り出す → 動画では、そこに空・月・朝日を映す
#   4. 手前のふとんだけを切り出す → 動画では、手前の物として少し大きく動かす（奥行き）
#   5. 置き場所の数字（ガラスの範囲、ふとんのふちの高さ）を layout.js に書き出す
import sys, os, json, cv2, numpy as np

SRC, DST = sys.argv[1], sys.argv[2]
W, H = 1080, 1920
S = W / 1024

def load(n):
    im = cv2.imread(os.path.join(SRC, n), cv2.IMREAD_COLOR)
    assert im is not None and im.shape[:2] == (1536, 1024), n
    return cv2.resize(im, (W, round(1536 * S)), interpolation=cv2.INTER_LANCZOS4)

def tri(k, band):            # 0,1,…,band-1,band-1,…,1,0,0,1,…（折り返し）
    p = k % (2 * band)
    return np.where(p < band, p, 2 * band - 1 - p)

def ext_top(im, n, band):    # 上に n 行。上から band 行（何もない壁）を折り返してつなぐ
    if n <= 0: return im
    idx = tri(np.arange(n), band)[::-1]
    return np.concatenate([im[idx], im], 0)

def ext_bottom(im, n, band): # 下に n 行。下から band 行を折り返してつなぐ
    if n <= 0: return im
    h = im.shape[0]
    idx = h - 1 - tri(np.arange(n), band)
    return np.concatenate([im, im[idx]], 0)

def place(im, off, top_band, bottom_band=300, extra_bottom=0):
    """絵を off だけ下げて置き、上と下を継ぎ足して 1080×(1920+extra_bottom) にする"""
    out = ext_top(im, off, top_band)
    need = H + extra_bottom - out.shape[0]
    out = ext_bottom(out, need, bottom_band) if need > 0 else out[:H + extra_bottom]
    return out

def complete_dots(full, h, n):
    """継ぎ足した下の n 行で、絵の下のはし（h 行目）で切れている水玉を、丸の形に直したものを返す。
    折り返しでつなぐと、まん中より下で切れている水玉は、切れた所を境に上下が対称になって、だるまの形になる
    （手前のふとんは、はじめ少し上に置くので、最初のコマの下のはしに、その形が映っていた）。
    水玉ごとに、いちばん幅の広い行（＝丸のまん中）を境にして、上半分を下へ折り返す。まわりの布は、もとの折り返しのまま"""
    out = full.copy()
    B = 140                                                    # 元の絵の、下から B 行を調べる
    dot = (full[h - B:h, :, 0] > 110).astype(np.uint8)         # 水玉（クリーム色）は青が強く、ふとん（オレンジ）は青が弱い
    num, lab, st, _ = cv2.connectedComponentsWithStats(dot, 8)
    PAD, CORE = 18, 5                                          # 水玉の左右に、どこまで手を入れるか（CORE までは全部、PAD に向けてなだらかに戻す）
    for i in range(1, num):
        x, y, w, hh, area = st[i]
        if y + hh < B or area < 200: continue                  # 下のはしに届いていない水玉は、そのまま
        widths = (lab[:, x:x + w] == i).sum(1)
        if widths[-1] >= widths.max() - 1: continue            # まん中より上で切れている水玉は、もとの折り返しで丸になる
        yc = h - B + int(round(np.median(np.where(widths >= widths.max() - 1)[0])))   # いちばん幅の広い行
        x0, x1 = max(0, x - PAD), min(W, x + w + PAD)
        xs = np.arange(x0, x1)
        wgt = np.clip(np.minimum(xs - (x - PAD), (x + w + PAD - 1) - xs) / float(PAD - CORE), 0, 1)[None, :, None]
        ys = np.arange(yc + 1, h + n)
        src = full[2 * yc + 1 - ys][:, x0:x1].astype(np.float32)
        out[yc + 1:h + n, x0:x1] = np.round(out[yc + 1:h + n, x0:x1] * (1 - wgt) + src * wgt).astype(np.uint8)
    return out

def glass_mask(im):
    """水色のガラスの形。返すのは (はっきりした形, ふちを少しぼかした形 0〜255)。
    ふちの「水色がにじんだ画素」までは覆うが、こげ茶の輪郭線は覆わない。
    （前は、形をそのまま2画素ふくらませていた。細い輪郭線の上に、でこぼこのふちがかかり、
    　明るい空を重ねたときに、桟の輪郭線が破線のように欠けて見えた）"""
    b, g, r = [im[..., i].astype(int) for i in range(3)]
    core = ((b - r > 25) & (b > 170)).astype(np.uint8) * 255
    core = cv2.morphologyEx(core, cv2.MORPH_OPEN, np.ones((3, 3), np.uint8))
    near = cv2.dilate(core, cv2.getStructuringElement(cv2.MORPH_ELLIPSE, (5, 5)))
    hard = np.where((core > 0) | ((near > 0) & (b - r > 5)), 255, 0).astype(np.uint8)   # 2画素となりまでの、青みのある画素だけを足す
    return hard, cv2.GaussianBlur(hard, (0, 0), 0.7)

def fill_glass(im, hard):
    """ガラスの水色を、まわりの木の色に塗りかえる（空を重ねたときに、ふちに水色が残らない）。輪郭線には塗らない"""
    out = im.copy()
    out[hard > 0] = (96, 150, 205)     # BGR：木の枠に近い色
    return out

def blanket_edge(im, y_from):
    """手前のふとんの上のふち（列ごとの高さ）。下から上へ見ていって、最初に出会う濃い線がふち"""
    hsv = cv2.cvtColor(im, cv2.COLOR_BGR2HSV)
    dark = hsv[..., 2] < 205             # 輪郭線（こげ茶）。ふとんのオレンジと水玉は、これより明るい
    h = im.shape[0]; edge = np.zeros(W, int)
    for x in range(W):
        col = dark[y_from:h, x]
        ys = np.where(col)[0]
        edge[x] = y_from + (ys.max() if len(ys) else 0)
    # 線の太さのぶん、外れ値をならす
    edge = cv2.medianBlur(edge.astype(np.float32).reshape(1, -1), 5).reshape(-1)
    k = 21; pad = np.pad(edge, k // 2, mode='edge'); edge = np.convolve(pad, np.ones(k) / k, mode='valid')
    return edge

def near_layer(full, edge, name, lift=6):
    """ふとんだけの絵（JPEG）と、その形（PNG の透明度）を書き出す。ふちの線は、ふとんの側に入れる"""
    y0 = int(edge.min()) - 16
    part = full[y0:]
    hh = part.shape[0]
    yy = np.arange(hh)[:, None] + y0
    m = np.clip((yy - (edge[None, :] - lift)) / 1.5, 0, 1)          # ふちで 1.5 画素かけて不透明になる
    rgba = np.zeros((hh, W, 4), np.uint8); rgba[..., :3] = 255; rgba[..., 3] = (m * 255).astype(np.uint8)
    cv2.imwrite(os.path.join(DST, name + '.jpg'), part, [cv2.IMWRITE_JPEG_QUALITY, 90])
    cv2.imwrite(os.path.join(DST, name + '_mask.png'), rgba, [cv2.IMWRITE_PNG_COMPRESSION, 9])
    return y0, hh

def save_mask(m, name):
    ys, xs = np.where(m > 8); x0, x1, y0, y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
    crop = m[y0:y1, x0:x1]
    rgba = np.zeros(crop.shape + (4,), np.uint8); rgba[..., :3] = 255; rgba[..., 3] = crop
    cv2.imwrite(os.path.join(DST, name + '.png'), rgba, [cv2.IMWRITE_PNG_COMPRESSION, 9])
    return dict(x=int(x0), y=int(y0), w=int(x1 - x0), h=int(y1 - y0))

def jpg(im, name): cv2.imwrite(os.path.join(DST, name + '.jpg'), im, [cv2.IMWRITE_JPEG_QUALITY, 91])

L = {}
EXTRA = 60       # 手前のふとんは、はじめ少し上に置くので、下に余分を持たせる

# 場面1：ベッドの寄り（左に台、まん中に枕、下にふとん）
off = 300; full = place(load('bed.png'), off, 300, extra_bottom=EXTRA)
edge = blanket_edge(full[:H + EXTRA], off + 900)
y0, hh = near_layer(complete_dots(full, H, EXTRA), edge, 'near1'); jpg(full[:H], 'bg1')
L['s1'] = dict(off=off, near=dict(y=y0, h=hh), edge=[int(edge[x]) for x in range(0, W, 60)])

# 場面2：窓と台と、手前のふとん
off = 96; full = place(load('mid.png'), off, 55, extra_bottom=EXTRA)
hard, m = glass_mask(full[:H]); g = save_mask(m, 'glass2'); full[:H] = fill_glass(full[:H], hard)
edge = blanket_edge(full[:H + EXTRA], off + 950)
y0, hh = near_layer(complete_dots(full, H, EXTRA), edge, 'near2'); jpg(full[:H], 'bg2')
L['s2'] = dict(off=off, glass=g, near=dict(y=y0, h=hh), edge=[int(edge[x]) for x in range(0, W, 60)])

# 場面3：部屋の引き
off = 380; full = place(load('room.png'), off, 150)
hard, m = glass_mask(full); g = save_mask(m, 'glass3'); full = fill_glass(full, hard); jpg(full, 'bg3')
L['s3'] = dict(off=off, glass=g)

# 場面4：朝の台（光は動画の側で付ける）
off = 340; full = place(load('close.png'), off, 300); jpg(full, 'bg4')
L['s4'] = dict(off=off)

L['scale'] = S
open(os.path.join(DST, 'layout.js'), 'w', encoding='utf-8', newline='\n').write(
    '// prepare.py が書き出した、背景の絵の置き場所の数字（手で書き換えない）\n'
    '// off＝絵を下げた量 / glass＝窓ガラスの範囲 / near＝手前のふとんの絵の位置 / edge＝ふとんのふちの高さ（60画素ごと）\n'
    'window.BG = ' + json.dumps(L, ensure_ascii=False) + ';\n')
print(json.dumps(L, indent=1))

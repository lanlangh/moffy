# 動画の検査：点滅（明るさの急な変化）と、カットの位置、同じコマの連続を数値で調べる
#   py check_video.py 動画.mp4      （Python と numpy、ffmpeg が要る）
import sys, subprocess, numpy as np
path = sys.argv[1]
W, H = 96, 192   # 縮めて読む（明るさの検査には十分）
p = subprocess.run(['ffmpeg','-v','error','-i',path,'-vf',f'scale={W}:{H}:flags=area,format=rgb24','-f','rawvideo','-'], capture_output=True)
a = np.frombuffer(p.stdout, dtype=np.uint8).reshape(-1, H, W, 3).astype(np.float64)/255
n = len(a); fps = 30
lin = np.where(a <= 0.04045, a/12.92, ((a+0.055)/1.055)**2.4)
Y = 0.2126*lin[...,0] + 0.7152*lin[...,1] + 0.0722*lin[...,2]      # 相対輝度（0〜1）
mean = Y.mean((1,2))
print(f'コマ数 {n}（{n/fps:.2f}秒）')
print('全体の明るさ（最小/最大）: %.3f / %.3f' % (mean.min(), mean.max()))
d = np.diff(mean)
big = [(i+1, d[i]) for i in range(n-1) if abs(d[i]) > 0.02]
print('全体の明るさが1コマで 0.02 より大きく変わった所:', [(i, round(i/fps,2), round(v,3)) for i,v in big])
# 点滅の検査（W3C の考え方）：1秒のあいだに、画面の25%以上の広さで、相対輝度が 0.1 以上の「上がって下がる」が3回を超えないこと。
# 暗い側が 0.8 未満のときだけ数える。ここでは 12×8 ますに分けて、ますごとに調べる。
by, bx = 12, 8
B = Y.reshape(n, by, H//by, bx, W//bx).mean((2,4))                # ますごとの明るさ
worst = 0; worst_at = None
for s in range(0, n-fps+1):
    seg = B[s:s+fps+1]
    cnt = np.zeros((by,bx), int)
    for yy in range(by):
        for xx in range(bx):
            v = seg[:,yy,xx]; last = v[0]; dirn = 0; c = 0
            lo = hi = v[0]
            for t in range(1, len(v)):
                # 向きが変わるたびに、直前の山と谷の差を見る
                if v[t] > last + 1e-4: nd = 1
                elif v[t] < last - 1e-4: nd = -1
                else: nd = dirn
                if nd != dirn and dirn != 0:
                    if abs(last - (lo if dirn > 0 else hi)) >= 0.1 and min(last, lo if dirn>0 else hi) < 0.8: c += 1
                    lo = hi = last
                dirn = nd; last = v[t]; lo = min(lo, last); hi = max(hi, last)
            cnt[yy,xx] = c
    # 「上がる」「下がる」を1回ずつ数えているので、2で割ると点滅の回数
    frac3 = ((cnt/2) > 3).mean()
    area_any = ((cnt/2) >= 1).mean()
    if frac3 > worst: worst = frac3; worst_at = s
print('1秒に3回を超えて点滅したますの割合（最大）: %.1f%%（25%%を超えると危険）' % (worst*100), '' if worst_at is None else f'位置 {worst_at/fps:.2f}秒')
# 参考：ますごとの、1コマあたりの明るさの変化が 0.1 以上だった回数
jump = (np.abs(np.diff(B, axis=0)) >= 0.1)
per_frame = jump.mean((1,2))
idx = np.where(per_frame > 0.25)[0]
print('画面の25%以上のますが、1コマで 0.1 以上変わった所（カットなど）:', [(int(i+1), round((i+1)/fps,2), round(float(per_frame[i]),2)) for i in idx])
# 同じコマが続いていないか
same = [(i+1) for i in range(n-1) if np.abs(a[i+1]-a[i]).mean() < 1e-5]
print('前のコマとまったく同じコマ:', same if same else 'なし')

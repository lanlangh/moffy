# 音の検査：音量・山・左右・帯域ごとの大きさ・音の立ち上がりの時刻（絵の合図と比べる）
#   py check_audio.py 動画.mp4 [絵の合図の時刻をカンマ区切りで]      （Python と numpy、ffmpeg が要る）
import sys, subprocess, numpy as np, json, re
path = sys.argv[1]
SR = 48000
p = subprocess.run(['ffmpeg','-v','error','-i',path,'-f','f32le','-ac','2','-ar',str(SR),'-'], capture_output=True)
a = np.frombuffer(p.stdout, np.float32).reshape(-1,2).astype(np.float64)
n = len(a); dur = n/SR
L, R = a[:,0], a[:,1]; M = (L+R)/2
db = lambda x: 20*np.log10(max(x,1e-9))
print(f'長さ {dur:.3f}秒  サンプルの山 {db(np.abs(a).max()):.2f} dBFS  全体の実効値 {db(np.sqrt((M**2).mean())):.1f} dB')
print(f'左右の相関 {np.corrcoef(L,R)[0,1]:.3f}  直流成分 L {L.mean():+.5f} R {R.mean():+.5f}')
print(f'最初の 20ms の山 {db(np.abs(a[:int(.02*SR)]).max()):.1f} dB / 最後の 20ms の山 {db(np.abs(a[-int(.02*SR):]).max()):.1f} dB（ぷつっという音が出ないか）')
# 0.5秒ごとの大きさ
w = int(0.5*SR)
print('0.5秒ごとの実効値(dB):', ' '.join(f'{db(np.sqrt((M[i:i+w]**2).mean())):.0f}' for i in range(0, n-w+1, w)))
# 帯域ごとの大きさ（スマホの小さなスピーカーは 300Hz より下がほとんど出ない）
F = np.fft.rfft(M*np.hanning(n)); f = np.fft.rfftfreq(n, 1/SR); P = np.abs(F)**2
tot = P.sum()
for lo, hi in [(20,150),(150,300),(300,1000),(1000,4000),(4000,12000),(12000,24000)]:
    print(f'  {lo:>5}〜{hi:<5}Hz : {10*np.log10(P[(f>=lo)&(f<hi)].sum()/tot+1e-12):6.1f} dB（全体に対して）')
# 300Hz より上だけにしたときの、区間ごとの大きさ（スマホのスピーカーで聞こえるか）
Fm = np.fft.rfft(M); Fm[np.fft.rfftfreq(n,1/SR) < 300] = 0; H = np.fft.irfft(Fm, n)
print('300Hz より上だけ、0.5秒ごと(dB):', ' '.join(f'{db(np.sqrt((H[i:i+w]**2).mean())):.0f}' for i in range(0, n-w+1, w)))
# 音の立ち上がり：5ms ごとのエネルギーが、直前より急に増えた所
h = int(0.005*SR); e = np.array([np.sqrt((H[i:i+h]**2).mean()) for i in range(0, n-h, h)])
ed = 20*np.log10(e+1e-6); on = []
for i in range(6, len(ed)):
    if ed[i] - ed[i-6:i-1].mean() > 9 and ed[i] > -45 and (not on or i*h/SR - on[-1] > 0.07): on.append(i*h/SR)
print('音の立ち上がり（秒）:', ' '.join(f'{t:.2f}' for t in on))
if len(sys.argv) > 2:
    cues = [float(x) for x in sys.argv[2].split(',')]
    print('絵の合図（秒）と、いちばん近い立ち上がりとの差（ミリ秒）:')
    for c in cues:
        if on:
            d = min(on, key=lambda t: abs(t-c)); print(f'  {c:.2f} → {d:.2f}（{(d-c)*1000:+.0f}ms）')

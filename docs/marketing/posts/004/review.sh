#!/bin/bash
# 点検用の画像をまとめて作る（最初の1秒・カットの前後・全体の流れ・スマホの大きさ・音の図）
#   bash review.sh <連番の画像のフォルダ> <動画.mp4> <出力フォルダ> [カットの直前のコマ番号をカンマ区切りで]
# 例（#004 のカットは 2.95秒・4.65秒・7.05秒 → 直前のコマは 88・139・211）
#   bash review.sh 作業フォルダ/frames 動画.mp4 作業フォルダ/review 88,139,211
# 連番の画像は、build.mjs に --keep を付けると残る。日本語を含むパスは ffmpeg が読めないことがあるので、英字のパスで。
set -e
F="$1"; MP4="$2"; O="$3"; CUTS="${4:-88,139,211}"; mkdir -p "$O"
N=$(ls "$F" | grep -c '^f_[0-9]*\.png$'); LAST=$((N - 1))
f() { printf '%s/f_%05d.png' "$F" "$1"; }
row() { # 何枚でも、横に並べる（幅540にそろえる）
  local out="$1"; shift; local in="" fc="" i=0
  for n in "$@"; do in="$in -i $(f "$n")"; fc="$fc[$i]scale=540:-1[s$i];"; i=$((i + 1)); done
  local cat=""; for j in $(seq 0 $((i - 1))); do cat="$cat[s$j]"; done
  ffmpeg -v error -y $in -filter_complex "${fc}${cat}hstack=$i" "$O/$out"
}
# 最初の1秒（0・1/3・2/3・1秒）
row first_second.png 0 10 20 30
# カットの前後（直前のコマと、その次のコマ）
k=0; for c in ${CUTS//,/ }; do k=$((k + 1)); row "cut_$k.png" $((c - 1)) "$c" $((c + 1)) $((c + 2)); done
# 最後の2コマと、その少し前
row ending.png $((LAST - 30)) $((LAST - 10)) $((LAST - 1)) "$LAST"
# 全体の流れ（12コマ）
STEP=$((N / 12)); [ "$STEP" -lt 1 ] && STEP=1
ffmpeg -v error -y -start_number 0 -i "$F/f_%05d.png" -vf "select='not(mod(n\,$STEP))',scale=360:640:flags=lanczos,tile=6x2" -frames:v 1 -fps_mode passthrough "$O/story.png"
# 最初と最後（そのままの大きさ）
cp "$(f 0)" "$O/first.png"; cp "$(f "$LAST")" "$O/last.png"
# スマホで見たときの大きさ（横360）。全体を4か所
ffmpeg -v error -y -i "$(f 0)" -i "$(f $((N / 4)))" -i "$(f $((N / 2)))" -i "$(f $((N * 7 / 8)))" -filter_complex "[0]scale=360:-1:flags=area[a];[1]scale=360:-1:flags=area[b];[2]scale=360:-1:flags=area[c];[3]scale=360:-1:flags=area[d];[a][b][c][d]hstack=4" "$O/small.png"
# 書き出したあとの mp4 から取り出したコマ（圧縮でくずれていないか）
ffmpeg -v error -y -ss 0 -i "$MP4" -frames:v 1 "$O/mp4_first.png"
ffmpeg -v error -y -sseof -0.1 -i "$MP4" -frames:v 1 -update 1 "$O/mp4_last.png"
# 音：波形と、周波数の図
ffmpeg -v error -y -i "$MP4" -filter_complex "showwavespic=s=1600x400:split_channels=1:colors=0x4A3B2E|0xFF8A3D" -frames:v 1 "$O/wave.png"
ffmpeg -v error -y -i "$MP4" -lavfi "showspectrumpic=s=1600x600:legend=1:scale=log:fscale=log:stop=12000" "$O/spec.png"
ls "$O"

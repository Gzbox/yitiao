#!/bin/bash
# 重新生成 README 的演示视频：dist-demo/yitiao-demo.mp4。需要 ffmpeg 和已下载的英文语言包。只生成文件，不上传。
set -euo pipefail
cd "$(dirname "$0")/.."

out="${1:-dist-demo}"
mkdir -p "$out"
frames="$(mktemp -d)"
trap 'rm -rf "$frames"' EXIT
swift run BarSnapshots --demo "$frames"
# 界面字多，用偏高的画质；yuv420p 和 faststart 是为了各家浏览器都能边下边放。
ffmpeg -y -loglevel error -framerate 30 -i "$frames/%05d.png" \
  -c:v libx264 -preset slow -crf 18 -pix_fmt yuv420p -color_primaries bt709 -color_trc bt709 -colorspace bt709 \
  -vf "scale=out_color_matrix=bt709:out_range=tv" -movflags +faststart -an "$out/yitiao-demo.mp4"
echo "==> $out/yitiao-demo.mp4"

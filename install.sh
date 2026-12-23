#!/bin/bash
# 安装或升级。已有的口令和词表不会被覆盖。
set -euo pipefail
cd "$(dirname "$0")"
BASE="${RING_BASE:-$HOME/Library/Application Support/RingDictation}"
APPS="${RING_APPS:-/Applications}"
MODEL=mlx-community/Qwen3-ASR-1.7B-8bit

[ "$(uname -m)" = arm64 ] || { echo "需要 Apple 芯片的 Mac"; exit 1; }
xcode-select -p >/dev/null 2>&1 || { echo "请先运行：xcode-select --install"; exit 1; }
for c in uv ffmpeg; do command -v $c >/dev/null || { echo "请先运行：brew install uv ffmpeg"; exit 1; }; done

umask 077
mkdir -p "$BASE/src"
cp server/server.py "$BASE/src/server.py"
for f in words common_words names aliases; do [ -e "$BASE/$f.txt" ] || cp "config/$f.txt" "$BASE/$f.txt"; done
[ -e "$BASE/token.txt" ] || openssl rand -hex 16 > "$BASE/token.txt"

echo "== 安装识别环境"
[ -x "$BASE/venv/bin/python" ] || uv venv -q --python 3.12 "$BASE/venv"
uv pip install -q --python "$BASE/venv/bin/python" mlx-audio==0.6.13 pypinyin
if [ -z "${RING_SKIP_MODEL:-}" ]; then
  echo "== 下载模型（约 2.5 GB）"
  "$BASE/venv/bin/hf" download "$MODEL" >/dev/null
fi

echo "== 编译 App"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
build() { # 源目录 可执行名 App名
  local a="$T/$3.app"; mkdir -p "$a/Contents/MacOS" "$a/Contents/Resources"
  cp "$1/Info.plist" "$a/Contents/"
  swiftc -O "$1/main.swift" -o "$a/Contents/MacOS/$2"
}
build app RingDictation RingDictation
build words-app RingWords 戒指词表
mkdir "$T/w.iconset"; swift words-app/icon.swift "$T/w.iconset"
iconutil -c icns "$T/w.iconset" -o "$T/戒指词表.app/Contents/Resources/icon.icns"
for a in RingDictation 戒指词表; do
  codesign --force --sign - "$T/$a.app"
  rm -rf "$APPS/$a.app"; cp -R "$T/$a.app" "$APPS/"; chmod -R go+rX "$APPS/$a.app"
done
echo "完成。接着运行：open -a RingDictation，然后 ./setup-phone.sh"

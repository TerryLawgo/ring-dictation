#!/bin/bash
# Install or upgrade. An existing token and word lists are kept.
# Language: asked the first time; RING_LANGUAGE=en or RING_LANGUAGE=zh sets or switches it.
set -euo pipefail
cd "$(dirname "$0")"
BASE="${RING_BASE:-$HOME/Library/Application Support/RingDictation}"
APPS="${RING_APPS:-/Applications}"
MODEL=mlx-community/Qwen3-ASR-1.7B-8bit

LANGUAGE="${RING_LANGUAGE:-}"
[ -n "$LANGUAGE" ] || LANGUAGE=$(cat "$BASE/language.txt" 2>/dev/null || true)
if [ -z "$LANGUAGE" ] && [ -t 0 ]; then
  echo "Choose a language / 选择语言"
  echo "  1) English"
  echo "  2) 中文（可夹英文）"
  read -r -p "1/2 [1]: " n
  [ "$n" != 2 ] || LANGUAGE=zh
fi
LANGUAGE="${LANGUAGE:-en}"
ZH=; [ "$LANGUAGE" != zh ] || ZH=1
say() { if [ -n "$ZH" ]; then echo "$2"; else echo "$1"; fi; }

[ "$(uname -m)" = arm64 ] || { say "An Apple silicon Mac is required" "需要 Apple 芯片的 Mac"; exit 1; }
xcode-select -p >/dev/null 2>&1 || { say "Run this first: xcode-select --install" "请先运行：xcode-select --install"; exit 1; }
for c in uv ffmpeg; do command -v $c >/dev/null || { say "Run this first: brew install uv ffmpeg" "请先运行：brew install uv ffmpeg"; exit 1; }; done

umask 077
mkdir -p "$BASE/src"
cp server/server.py "$BASE/src/server.py"
echo "$LANGUAGE" > "$BASE/language.txt"
CONFIG=config; [ -z "$ZH" ] || CONFIG=config/zh
for f in words common_words names aliases; do [ -e "$BASE/$f.txt" ] || cp "$CONFIG/$f.txt" "$BASE/$f.txt"; done
[ -e "$BASE/token.txt" ] || openssl rand -hex 16 > "$BASE/token.txt"

say "== Setting up the recognizer" "== 安装识别环境"
[ -x "$BASE/venv/bin/python" ] || uv venv -q --python 3.12 "$BASE/venv"
uv pip install -q --python "$BASE/venv/bin/python" mlx-audio==0.6.13 pypinyin
if [ -z "${RING_SKIP_MODEL:-}" ]; then
  say "== Downloading the model (about 2.5 GB)" "== 下载模型（约 2.5 GB）"
  "$BASE/venv/bin/hf" download "$MODEL" >/dev/null
fi

say "== Building the apps" "== 编译 App"
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT
build() { # source folder, app name
  local a="$T/$2.app"; mkdir -p "$a/Contents/MacOS" "$a/Contents/Resources"
  cp "$1/Info.plist" "$a/Contents/"
  [ -z "$ZH" ] || cp strings/zh.json "$a/Contents/Resources/strings.json"
  swiftc -O "$1/main.swift" -o "$a/Contents/MacOS/$2"
}
build app RingDictation
build words-app RingWords
build live-app RingLive
if [ -n "$ZH" ]; then
  plutil -replace NSMicrophoneUsageDescription -string "按住戒指说话时，用 Mac 的麦克风收音并实时转成文字。声音只在本机处理。" "$T/RingLive.app/Contents/Info.plist"
  plutil -replace NSBluetoothAlwaysUsageDescription -string "用来感知戒指的按下和松开。" "$T/RingLive.app/Contents/Info.plist"
fi
mkdir "$T/w.iconset"; swift words-app/icon.swift "$T/w.iconset"
iconutil -c icns "$T/w.iconset" -o "$T/RingWords.app/Contents/Resources/icon.icns"
for a in RingDictation RingWords RingLive; do
  codesign --force --sign - "$T/$a.app" 2>/dev/null
  rm -rf "${APPS:?}/${a:?}.app"; cp -R "$T/$a.app" "$APPS/"; chmod -R go+rX "$APPS/$a.app"
done
say "Done. Next: open -a RingDictation, then ./setup-phone.sh to connect your phone." "完成。接着运行：open -a RingDictation，再运行 ./setup-phone.sh 连手机。"
say "For live typing, also run: open -a RingLive" "想边说边出字，再运行：open -a RingLive"

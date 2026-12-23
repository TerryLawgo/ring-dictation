#!/bin/bash
# 生成手机设置页的二维码，30 分钟内有效。
set -euo pipefail
cd "$(dirname "$0")"
BASE="${RING_BASE:-$HOME/Library/Application Support/RingDictation}"
umask 077
openssl rand -hex 12 > "$BASE/setup_code.txt"
URL="http://$(scutil --get LocalHostName).local:8765/setup/$(cat "$BASE/setup_code.txt")"
swift tools/qr.swift "$URL" "$BASE/setup-qr.png"
open "$BASE/setup-qr.png"
echo "手机连同一个 Wi-Fi，用相机扫码。设置完可删除：$BASE/setup_code.txt"

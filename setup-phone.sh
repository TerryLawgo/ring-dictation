#!/bin/bash
# Shows a QR code for the phone setup page, valid for 30 minutes.
set -euo pipefail
cd "$(dirname "$0")"
BASE="${RING_BASE:-$HOME/Library/Application Support/RingDictation}"
umask 077
openssl rand -hex 12 > "$BASE/setup_code.txt"
URL="http://$(scutil --get LocalHostName).local:8765/setup/$(cat "$BASE/setup_code.txt")"
swift tools/qr.swift "$URL" "$BASE/setup-qr.png"
open "$BASE/setup-qr.png"
if [ "$(cat "$BASE/language.txt" 2>/dev/null)" = zh ]; then
  echo "手机连同一个 Wi-Fi，用相机扫码。设置完可删除：$BASE/setup_code.txt"
else
  echo "With your phone on the same Wi-Fi, scan the code with its camera. When done you can delete: $BASE/setup_code.txt"
fi

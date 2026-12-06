#!/bin/bash
# 사용법: ./make-icns.sh <A|B|C>  → AppIcon.icns 생성
set -euo pipefail
cd "$(dirname "$0")"
V=${1:-A}
SET=AppIcon.iconset; rm -rf $SET; mkdir $SET
for s in 16 32 128 256 512; do
  swift render.swift $V $SET/icon_${s}x${s}.png $s >/dev/null 2>&1
  swift render.swift $V $SET/icon_${s}x${s}@2x.png $((s*2)) >/dev/null 2>&1
done
iconutil -c icns $SET -o AppIcon.icns && rm -rf $SET
echo "$V" > selected.txt
echo "AppIcon.icns 생성 (시안 $V)"

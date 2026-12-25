#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p release
VERSION=$(grep '^version=' module.prop | cut -d= -f2)
ID=$(grep '^id=' module.prop | cut -d= -f2)
OUT="release/${ID}-${VERSION}.zip"
rm -f "$OUT"
zip -r "$OUT" module.prop system/ -x "*.DS_Store" -x "*__MACOSX*"
echo ""
echo "[OK] Built: $OUT"
unzip -l "$OUT"

#!/usr/bin/env bash
set -euo pipefail
ROOT="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
cd "$ROOT"

need=(module.prop service.sh customize.sh uninstall.sh scripts/net_tweak_ctl.sh scripts/net_benchmark.sh scripts/features.conf scripts/gps_on.sh scripts/gps_off.sh scripts/update_check.sh webroot/index.html webroot/app.js webroot/style.css webroot/config.js)
for f in "${need[@]}"; do
    [[ -f "$ROOT/$f" ]] || { echo "[ERROR] File wajib tidak ditemukan: $f" >&2; exit 1; }
done

GPS_SOURCE="$ROOT/configs/gps.conf"
if [[ ! -f "$GPS_SOURCE" ]]; then
    GPS_SOURCE="$ROOT/system/vendor/etc/gps.conf"
fi
[[ -f "$GPS_SOURCE" ]] || { echo "[ERROR] configs/gps.conf dan system/vendor/etc/gps.conf tidak ditemukan." >&2; exit 1; }

VERSION="$(sed -n 's/^version=//p' module.prop | head -n 1 | tr -d '\r')"
ID="$(sed -n 's/^id=//p' module.prop | head -n 1 | tr -d '\r')"
[[ -n "$VERSION" && -n "$ID" ]] || { echo "[ERROR] id/version module.prop tidak valid." >&2; exit 1; }
command -v zip >/dev/null 2>&1 || { echo "[ERROR] zip tidak tersedia. Install paket zip." >&2; exit 1; }
command -v unzip >/dev/null 2>&1 || { echo "[ERROR] unzip tidak tersedia. Install paket unzip." >&2; exit 1; }

STAGE="$(mktemp -d "${TMPDIR:-/tmp}/flashgps-stage.XXXXXX")"
cleanup() { rm -rf "$STAGE"; }
trap cleanup EXIT
mkdir -p "$STAGE/configs" "$STAGE/scripts" "$STAGE/webroot"

cp module.prop service.sh customize.sh uninstall.sh "$STAGE/"
cp scripts/net_tweak_ctl.sh scripts/net_benchmark.sh scripts/features.conf scripts/gps_on.sh scripts/gps_off.sh scripts/update_check.sh "$STAGE/scripts/"
cp webroot/index.html webroot/app.js webroot/style.css webroot/config.js "$STAGE/webroot/"
cp "$GPS_SOURCE" "$STAGE/configs/gps.conf"
: > "$STAGE/skip_mount"

chmod 0755 "$STAGE/service.sh" "$STAGE/customize.sh" "$STAGE/uninstall.sh"
chmod 0755 "$STAGE/scripts/"*.sh
chmod 0644 "$STAGE/module.prop" "$STAGE/skip_mount" "$STAGE/configs/gps.conf" "$STAGE/scripts/features.conf" "$STAGE/webroot/"*

mkdir -p release
OUT="$ROOT/release/${ID}-${VERSION}.zip"
rm -f "$OUT"
(
    cd "$STAGE"
    zip -q -r "$OUT" module.prop service.sh customize.sh uninstall.sh skip_mount configs scripts webroot
)

unzip -tq "$OUT"
LIST="$(unzip -Z1 "$OUT")"
if printf '%s\n' "$LIST" | grep -Eq '(^|/)(system|docs)/|(^|/)[^/]+\.md$|(^|/)build\.sh$|(^|/)\.git(/|$)|\.zip$|\.log$|\.tmp$'; then
    echo "[ERROR] Paket memuat file/direktori terlarang:" >&2
    printf '%s\n' "$LIST" >&2
    rm -f "$OUT"
    exit 1
fi

required_entries=(
    module.prop service.sh customize.sh uninstall.sh skip_mount
    configs/gps.conf
    scripts/net_tweak_ctl.sh scripts/net_benchmark.sh scripts/features.conf scripts/gps_on.sh scripts/gps_off.sh scripts/update_check.sh
    webroot/index.html webroot/app.js webroot/style.css webroot/config.js
)
for entry in "${required_entries[@]}"; do
    printf '%s\n' "$LIST" | grep -Fxq "$entry" || { echo "[ERROR] Entri paket hilang: $entry" >&2; rm -f "$OUT"; exit 1; }
done

echo "[OK] Paket bersih: $OUT"
echo "[INFO] Isi ZIP:"
printf '%s\n' "$LIST" | sort

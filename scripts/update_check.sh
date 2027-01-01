#!/system/bin/sh
# FlashGPS Update Check — notify only. Tidak download, tidak eksekusi apa pun dari manifest.
# Override test: $STATE_DIR/update_override_file (berisi JSON GitHub releases/latest)

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
MODDIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
MOD_ID=$(sed -n 's/^id=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1 | tr -d '\r')
[ -n "$MOD_ID" ] || MOD_ID="flashgps_gps_optimize"
STATE_DIR="/data/adb/${MOD_ID}_state"
STATUS_FILE="$STATE_DIR/update_status.json"
OVERRIDE_FILE="$STATE_DIR/update_override_file"
API_URL="https://api.github.com/repos/adianherawan/FlashGPS-Optimizer/releases/latest"

json_esc() {
    printf '%s' "$1" | tr '\r\n' '  ' | sed 's/\\/\\\\/g; s/"/\\"/g'
}

write_status() {
    mkdir -p "$STATE_DIR" 2>/dev/null
    printf '%s\n' "$1" > "$STATUS_FILE"
}

is_newer() {
    awk -v latest="$1" -v installed="$2" 'BEGIN {
        sub(/^v/, "", latest); sub(/^v/, "", installed)
        n = split(latest, L, "."); m = split(installed, I, ".")
        max = (n > m) ? n : m
        for (i = 1; i <= max; i++) {
            lv = L[i] + 0; iv = I[i] + 0
            if (lv > iv) exit 0
            if (lv < iv) exit 1
        }
        exit 1
    }'
}

emit_error() {
    _err="$1"
    _installed=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1 | tr -d '\r')
    _checked=$(date '+%F %T' 2>/dev/null)
    [ -n "$_checked" ] || _checked="unknown"
    _json=$(printf '{"installed":"%s","latest":"","has_update":0,"html_url":"","published_at":"","checked_at":"%s","error":"%s"}' \
        "$(json_esc "$_installed")" "$(json_esc "$_checked")" "$(json_esc "$_err")")
    write_status "$_json"
    printf '%s\n' "$_json"
    return 1
}

installed_version=$(sed -n 's/^version=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1 | tr -d '\r')
if [ -z "$installed_version" ]; then
    emit_error "module.prop version tidak terbaca"
    exit 1
fi

if [ -f "$OVERRIDE_FILE" ]; then
    response=$(cat "$OVERRIDE_FILE" 2>/dev/null)
    [ -n "$response" ] || { emit_error "override file kosong"; exit 1; }
else
    if ! command -v curl >/dev/null 2>&1; then
        emit_error "curl tidak tersedia"
        exit 1
    fi
    response=$(curl -fsSL --proto =https --max-time 10 "$API_URL" 2>/dev/null)
    _curl_rc=$?
    if [ "$_curl_rc" -ne 0 ]; then
        emit_error "curl gagal (exit $_curl_rc)"
        exit 1
    fi
    [ -n "$response" ] || { emit_error "respon kosong"; exit 1; }
fi

latest_version=$(printf '%s\n' "$response" | grep -oE '"tag_name"[[:space:]]*:[[:space:]]*"[^"]*"' | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/')
html_url=$(printf '%s\n' "$response" | grep -oE '"html_url"[[:space:]]*:[[:space:]]*"[^"]*"' | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/')
published_at=$(printf '%s\n' "$response" | grep -oE '"published_at"[[:space:]]*:[[:space:]]*"[^"]*"' | head -n 1 | sed 's/.*"\([^"]*\)"$/\1/')

if [ -z "$latest_version" ]; then
    emit_error "tag_name tidak ditemukan di respon"
    exit 1
fi

has_update=0
if is_newer "$latest_version" "$installed_version"; then
    has_update=1
fi

checked_at=$(date '+%F %T' 2>/dev/null)
[ -n "$checked_at" ] || checked_at="unknown"

_json=$(printf '{"installed":"%s","latest":"%s","has_update":%d,"html_url":"%s","published_at":"%s","checked_at":"%s","error":""}' \
    "$(json_esc "$installed_version")" \
    "$(json_esc "$latest_version")" \
    "$has_update" \
    "$(json_esc "$html_url")" \
    "$(json_esc "$published_at")" \
    "$(json_esc "$checked_at")")

write_status "$_json"
printf '%s\n' "$_json"
exit 0

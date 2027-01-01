#!/system/bin/sh

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
MODDIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
MOD_ID=$(sed -n 's/^id=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1 | tr -d '\r')
[ -n "$MOD_ID" ] || MOD_ID="flashgps_gps_optimize"

STATE_DIR="/data/adb/${MOD_ID}_state"
RUNTIME_GPS="$STATE_DIR/gps.conf"
DST="/vendor/etc/gps.conf"

is_mounted() {
    while IFS=' ' read -r _id _parent _dev _root _mountpoint _rest; do
        [ "$_mountpoint" = "$DST" ] && return 0
    done < /proc/self/mountinfo
    return 1
}

same_file_object() {
    [ -f "$1" ] && [ -f "$2" ] || return 1
    _left=$(stat -c '%d:%i' "$1" 2>/dev/null) || return 1
    _right=$(stat -c '%d:%i' "$2" 2>/dev/null) || return 1
    [ -n "$_left" ] && [ "$_left" = "$_right" ]
}

if ! is_mounted; then
    exit 0
fi

if [ ! -f "$RUNTIME_GPS" ] || ! same_file_object "$RUNTIME_GPS" "$DST"; then
    echo "Mount $DST bukan bind-mount milik FlashGPS; tidak dilepas."
    exit 1
fi

_umount_output=$(umount "$DST" 2>&1)
_umount_rc=$?
if [ "$_umount_rc" -ne 0 ]; then
    echo "Gagal unmount $DST: $_umount_output"
    exit 1
fi

if is_mounted; then
    echo "Target $DST masih ter-mount setelah umount."
    exit 1
fi

exit 0

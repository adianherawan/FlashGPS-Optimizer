#!/system/bin/sh

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
MODDIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
MOD_ID=$(sed -n 's/^id=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1 | tr -d '\r')
[ -n "$MOD_ID" ] || MOD_ID="flashgps_gps_optimize"

STATE_DIR="/data/adb/${MOD_ID}_state"
RUNTIME_GPS="$STATE_DIR/gps.conf"
DST="/vendor/etc/gps.conf"
TMP_GPS="${RUNTIME_GPS}.tmp.$$"

if [ -f "$MODDIR/configs/gps.conf" ]; then
    SRC="$MODDIR/configs/gps.conf"
elif [ -f "$MODDIR/system/vendor/etc/gps.conf" ]; then
    SRC="$MODDIR/system/vendor/etc/gps.conf"
else
    echo "File sumber gps.conf tidak ditemukan di modul."
    exit 1
fi

[ -f "$DST" ] || { echo "Target $DST tidak ditemukan atau bukan file biasa."; exit 1; }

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

mkdir -p "$STATE_DIR" || { echo "Gagal membuat state directory $STATE_DIR."; exit 1; }

# If any mount already covers the target, only accept our own exact bind mount.
if is_mounted; then
    if [ -f "$RUNTIME_GPS" ] && same_file_object "$RUNTIME_GPS" "$DST"; then
        exit 0
    fi
    echo "Target $DST sudah di-mount oleh sumber lain; mount tersebut tidak disentuh."
    exit 1
fi

rm -f "$TMP_GPS"
cp "$SRC" "$TMP_GPS" || { echo "Gagal menyalin $SRC ke runtime sementara."; rm -f "$TMP_GPS"; exit 1; }
chown 0:0 "$TMP_GPS" || { echo "Gagal chown 0:0 pada runtime gps.conf."; rm -f "$TMP_GPS"; exit 1; }
chmod 0644 "$TMP_GPS" || { echo "Gagal chmod 0644 pada runtime gps.conf."; rm -f "$TMP_GPS"; exit 1; }

if ! command -v chcon >/dev/null 2>&1; then
    echo "Perintah chcon tidak tersedia; SELinux context tidak dapat dipastikan."
    rm -f "$TMP_GPS"
    exit 1
fi
if ! chcon --reference="$DST" "$TMP_GPS" 2>/dev/null; then
    chcon u:object_r:vendor_configs_file:s0 "$TMP_GPS" 2>/dev/null || {
        echo "Gagal menerapkan SELinux context vendor_configs_file ke runtime gps.conf."
        rm -f "$TMP_GPS"
        exit 1
    }
fi

_actual_context=$(ls -Z "$TMP_GPS" 2>/dev/null | awk '{print $1}')
case "$_actual_context" in
    u:object_r:vendor_configs_file:s0) ;;
    *)
        echo "SELinux context runtime tidak sesuai: ${_actual_context:-tidak terbaca}."
        rm -f "$TMP_GPS"
        exit 1
        ;;
esac

mv -f "$TMP_GPS" "$RUNTIME_GPS" || { echo "Gagal memasang runtime gps.conf."; rm -f "$TMP_GPS"; exit 1; }

_mount_output=$(mount -o bind "$RUNTIME_GPS" "$DST" 2>&1)
_mount_rc=$?
if [ "$_mount_rc" -ne 0 ]; then
    echo "Gagal bind-mount $RUNTIME_GPS ke $DST: $_mount_output"
    exit 1
fi

if ! is_mounted; then
    echo "Verifikasi bind-mount gagal: target $DST tidak ter-mount."
    exit 1
fi

if ! same_file_object "$RUNTIME_GPS" "$DST"; then
    umount "$DST" >/dev/null 2>&1 || true
    echo "Verifikasi bind-mount gagal: inode tidak cocok; mount dibersihkan."
    exit 1
fi

exit 0

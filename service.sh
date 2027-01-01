#!/system/bin/sh

MODDIR=${0%/*}
[ "$MODDIR" = "$0" ] && MODDIR="."
MOD_ID=$(sed -n 's/^id=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1 | tr -d '\r')
[ -n "$MOD_ID" ] || MOD_ID="flashgps_gps_optimize"
STATE_DIR="/data/adb/${MOD_ID}_state"

(
    _waited=0
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; do
        # Maximum wait: 6 minutes. Timeout exits without applying any sysctl.
        [ "$_waited" -ge 180 ] && exit 0
        sleep 2
        _waited=$((_waited + 1))
    done

    sleep 5
    mkdir -p "$STATE_DIR" 2>/dev/null || exit 1
    _stamp=$(date '+%F %T' 2>/dev/null)
    printf '[%s] boot_completed=1; applying module settings\n' "${_stamp:-unknown-time}" >> "$STATE_DIR/service.log"

    if sh "$MODDIR/scripts/net_tweak_ctl.sh" apply >> "$STATE_DIR/service.log" 2>&1; then
        _stamp=$(date '+%F %T' 2>/dev/null)
        printf '[%s] apply completed\n' "${_stamp:-unknown-time}" >> "$STATE_DIR/service.log"
    else
        _rc=$?
        _stamp=$(date '+%F %T' 2>/dev/null)
        printf '[%s] ERROR apply failed (exit %s)\n' "${_stamp:-unknown-time}" "$_rc" >> "$STATE_DIR/service.log"
    fi
) &

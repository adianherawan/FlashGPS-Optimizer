#!/system/bin/sh
# FlashGPS Network Benchmark Engine - transaction-safe CLI prototype.
# This script never edits config.env and never touches GPS files.

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
MODDIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
MOD_ID=$(sed -n 's/^id=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1 | tr -d '\r')
[ -n "$MOD_ID" ] || MOD_ID=flashgps_gps_optimize
STATE_DIR="/data/adb/${MOD_ID}_state"
BACKUP_FILE="$STATE_DIR/backup.env"
CONFIG_FILE="$STATE_DIR/config.env"
BENCH_DIR="$STATE_DIR/benchmark"
LOCK_DIR="$BENCH_DIR/lock"
IPERF_BIN="${FLASHGPS_IPERF_BIN:-/data/data/com.termux/files/usr/bin/iperf3}"
IPERF_SERVER="${FLASHGPS_IPERF_SERVER:-23.111.14.119}"
PING_TARGET="${FLASHGPS_PING_TARGET:-1.1.1.1}"
BOOT_ID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)

PARAM_KEYS="
net.core.default_qdisc
net.ipv4.tcp_congestion_control
net.ipv4.tcp_fastopen
net.ipv4.tcp_slow_start_after_idle
net.ipv4.tcp_mtu_probing
net.ipv4.tcp_keepalive_time
net.ipv4.tcp_keepalive_intvl
net.ipv4.tcp_keepalive_probes
net.ipv4.tcp_fin_timeout
net.core.rmem_max
net.core.wmem_max
net.ipv4.tcp_rmem
net.ipv4.tcp_wmem
"

SESSION_DIR=
SNAPSHOT_FILE=
ACTIVE=0
LOCKED=0
PING_PID=

say() { printf '%s\n' "$*"; }
err() { printf '[ERROR] %s\n' "$*" >&2; }
key_to_path() { printf '/proc/sys/%s' "$(printf '%s' "$1" | tr '.' '/')"; }
normalize() { printf '%s' "$1" | tr '\t' ' ' | sed 's/^ *//; s/ *$//; s/  */ /g'; }
read_sysctl() {
    _p=$(key_to_path "$1")
    [ -r "$_p" ] || return 1
    normalize "$(cat "$_p" 2>/dev/null)"
}
read_backup() {
    _key="$1"
    [ -r "$BACKUP_FILE" ] || return 1
    while IFS='=' read -r _k _v; do
        if [ "$_k" = "$_key" ]; then printf '%s' "$_v"; return 0; fi
    done < "$BACKUP_FILE"
    return 1
}
write_sysctl_checked() {
    _key="$1"; _val="$2"; _path=$(key_to_path "$_key")
    [ -w "$_path" ] || { err "sysctl tidak writable: $_key"; return 1; }
    printf '%s\n' "$_val" > "$_path" 2>/dev/null || { err "gagal menulis $_key"; return 1; }
    _actual=$(read_sysctl "$_key") || return 1
    _expected=$(normalize "$_val")
    [ "$_actual" = "$_expected" ] || { err "readback $_key aktual='$_actual' target='$_expected'"; return 1; }
    return 0
}
route_sig() {
    _line=$(ip route get "$1" 2>/dev/null | head -n 1)
    [ -n "$_line" ] || return 1
    _dev=$(printf '%s\n' "$_line" | awk '{for(i=1;i<=NF;i++) if($i=="dev") {print $(i+1); exit}}')
    _src=$(printf '%s\n' "$_line" | awk '{for(i=1;i<=NF;i++) if($i=="src") {print $(i+1); exit}}')
    [ -n "$_dev" ] && [ -n "$_src" ] || return 1
    printf '%s %s' "$_dev" "$_src"
}

preflight() {
    [ "$(id -u 2>/dev/null)" = 0 ] || { err 'jalankan melalui su/root'; return 1; }
    [ "$(getprop sys.boot_completed 2>/dev/null)" = 1 ] || { err 'boot belum selesai'; return 1; }
    [ -x "$IPERF_BIN" ] || { err "iperf3 tidak executable: $IPERF_BIN"; return 1; }
    "$IPERF_BIN" --version >/dev/null 2>&1 || { err 'iperf3 tidak dapat dijalankan'; return 1; }
    [ -r "$BACKUP_FILE" ] || { err "backup sysctl belum tersedia: $BACKUP_FILE"; return 1; }
    [ -n "$BOOT_ID" ] || { err 'boot_id tidak tersedia'; return 1; }

    _missing=0
    for _k in $PARAM_KEYS; do
        _v=$(read_backup "$_k")
        if [ -z "$_v" ]; then err "nilai backup tidak tersedia: $_k"; _missing=1; fi
        _cur=$(read_sysctl "$_k")
        if [ -z "$_cur" ]; then err "sysctl tidak terbaca: $_k"; _missing=1; fi
    done
    [ "$_missing" = 0 ] || return 1

    _inet=$(route_sig "$PING_TARGET") || { err "route Internet tidak tersedia ke $PING_TARGET"; return 1; }
    _iperf=$(route_sig "$IPERF_SERVER") || { err "route iperf tidak tersedia ke $IPERF_SERVER"; return 1; }
    _inet_dev=${_inet%% *}; _iperf_dev=${_iperf%% *}
    _inet_src=${_inet#* }; _iperf_src=${_iperf#* }
    [ "$_inet_dev" = "$_iperf_dev" ] || { err "route target Internet ($_inet_dev) berbeda dari iperf ($_iperf_dev)"; return 1; }
    [ "$_inet_src" = "$_iperf_src" ] || { err 'source IP route Internet dan iperf berbeda'; return 1; }

    _avail=$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)
    case " $_avail " in *' bbr '*) ;; *) err 'BBR tidak tersedia'; return 1 ;; esac
    case " $_avail " in *' bbr3 '*) _bbr3=available ;; *) _bbr3=unavailable ;; esac

    _ping=$(ping -c 2 -W 2 "$PING_TARGET" 2>&1)
    printf '%s\n' "$_ping" | grep -q 'bytes from' || { err "ping preflight gagal ke $PING_TARGET"; return 1; }

    say 'PREFLIGHT=PASS'
    say "IPERF3=$IPERF_BIN"
    say "SERVER=$IPERF_SERVER:5201"
    say "ROUTE_DEV=$_inet_dev"
    say "SOURCE_IP=$_inet_src"
    say "AVAILABLE_CC=$_avail"
    say "BBR3=$_bbr3"
    say "GPS_OPTIMIZE=$(grep '^GPS_OPTIMIZE=' "$CONFIG_FILE" 2>/dev/null | tail -n 1 | cut -d= -f2)"
    say 'CONFIG_WRITE=NONE'
    say 'GPS_WRITE=NONE'
}

restore_file() {
    _file="$1"
    [ -r "$_file" ] || { err "snapshot tidak ditemukan: $_file"; return 1; }
    _file_boot=$(sed -n 's/^BOOT_ID=//p' "$_file" | head -n 1)
    [ -n "$BOOT_ID" ] && [ "$_file_boot" = "$BOOT_ID" ] || { err 'snapshot berasal dari boot berbeda; tidak diterapkan'; return 2; }
    _failed=0
    while IFS='=' read -r _k _v; do
        case "$_k" in BOOT_ID|GPS_OPTIMIZE_BEFORE) continue ;; esac
        [ -n "$_k" ] || continue
        if ! write_sysctl_checked "$_k" "$_v"; then _failed=1; fi
    done < "$_file"
    [ "$_failed" = 0 ] || { err 'restore snapshot tidak lengkap'; return 1; }
    return 0
}

restore_boot_values() {
    _failed=0
    for _k in $PARAM_KEYS; do
        _v=$(read_backup "$_k") || { err "backup kosong: $_k"; _failed=1; continue; }
        if ! write_sysctl_checked "$_k" "$_v"; then _failed=1; fi
    done
    [ "$_failed" = 0 ]
}

recover_stale_lock() {
    [ -d "$LOCK_DIR" ] || return 0
    _old_pid=$(cat "$LOCK_DIR/pid" 2>/dev/null)
    _old_boot=$(cat "$LOCK_DIR/boot_id" 2>/dev/null)
    _old_snapshot=$(cat "$LOCK_DIR/snapshot" 2>/dev/null)
    if [ -n "$_old_pid" ] && [ "$_old_boot" = "$BOOT_ID" ] && kill -0 "$_old_pid" 2>/dev/null; then
        _old_cmdline=$(tr '\000' ' ' < "/proc/$_old_pid/cmdline" 2>/dev/null)
        case "$_old_cmdline" in
            *net_benchmark.sh*)
                err "benchmark masih berjalan (PID $_old_pid)"
                return 1
                ;;
            *)
                say "[RECOVERY] PID $_old_pid bukan net_benchmark.sh (kemungkinan PID reuse); lock dianggap stale."
                ;;
        esac
    fi
    if [ "$_old_boot" = "$BOOT_ID" ] && [ -n "$_old_snapshot" ] && [ -r "$_old_snapshot" ]; then
        say '[RECOVERY] Memulihkan snapshot dari sesi benchmark sebelumnya.'
        restore_file "$_old_snapshot" || return 1
    else
        say '[RECOVERY] Lock berasal dari proses/boot lama; konfigurasi persisten tidak diubah.'
    fi
    rm -rf "$LOCK_DIR"
}

acquire_lock() {
    mkdir -p "$BENCH_DIR" || return 1
    recover_stale_lock || return 1
    if ! mkdir "$LOCK_DIR" 2>/dev/null; then err 'gagal memperoleh benchmark lock'; return 1; fi
    printf '%s\n' "$$" > "$LOCK_DIR/pid"
    printf '%s\n' "$BOOT_ID" > "$LOCK_DIR/boot_id"
    LOCKED=1
}

snapshot_now() {
    SESSION_DIR="$BENCH_DIR/session_$(date '+%Y%m%d_%H%M%S' 2>/dev/null)_$$"
    mkdir -p "$SESSION_DIR/raw" || return 1
    SNAPSHOT_FILE="$SESSION_DIR/live_sysctl.env"
    : > "$SNAPSHOT_FILE"
    printf 'BOOT_ID=%s\n' "$BOOT_ID" >> "$SNAPSHOT_FILE"
    _gps=$(grep '^GPS_OPTIMIZE=' "$CONFIG_FILE" 2>/dev/null | tail -n 1 | cut -d= -f2)
    printf 'GPS_OPTIMIZE_BEFORE=%s\n' "${_gps:-unknown}" >> "$SNAPSHOT_FILE"
    for _k in $PARAM_KEYS; do
        _v=$(read_sysctl "$_k") || { err "gagal snapshot $_k"; return 1; }
        printf '%s=%s\n' "$_k" "$_v" >> "$SNAPSHOT_FILE"
    done
    printf '%s\n' "$SNAPSHOT_FILE" > "$LOCK_DIR/snapshot"
    printf '%s\n' "$SESSION_DIR" > "$BENCH_DIR/latest"
    printf '%s\n' "$(date '+%F %T' 2>/dev/null)" > "$SESSION_DIR/started_at"
    printf '%s\n' "$_gps" > "$SESSION_DIR/gps_optimize_before"
    printf '%s\n' "$_inet" > "$SESSION_DIR/route_signature"
    return 0
}

restore_session() {
    [ -n "$SNAPSHOT_FILE" ] || SNAPSHOT_FILE=$(cat "$LOCK_DIR/snapshot" 2>/dev/null)
    [ -n "$SNAPSHOT_FILE" ] || { err 'snapshot session tidak diketahui'; return 1; }
    restore_file "$SNAPSHOT_FILE"
}

progress() {
    _state="$1"; _candidate="$2"; _step="$3"; _total="$4"; _detail="$5"
    printf '{"state":"%s","candidate":"%s","step":%s,"total":%s,"detail":"%s"}\n' \
        "$_state" "$_candidate" "$_step" "$_total" "$(printf '%s' "$_detail" | tr '\r\n"' '   ')" > "$SESSION_DIR/progress.json"
}

cleanup() {
    _rc=$?
    _restore_ok=1
    _was_active="$ACTIVE"
    trap - EXIT HUP INT TERM
    if [ "$_was_active" = 1 ]; then
        say '[CLEANUP] Memulihkan sysctl ke snapshot awal.'
        if [ -d "$SESSION_DIR" ]; then
            _final_state="aborted"
            case "$_rc" in
                130|143|129) _final_state="cancelled" ;;
            esac
            progress "$_final_state" "-" "${_index:-0}" "${_total:-0}" "cleanup exit=$_rc"
            printf '%s\n' "$_final_state" > "$SESSION_DIR/state"
        fi
        if restore_session; then
            ACTIVE=0
            printf '%s\n' 'restored' > "$SESSION_DIR/restore_status"
        else
            _restore_ok=0
            printf '%s\n' 'RESTORE_FAILED' > "$SESSION_DIR/restore_status"
            if [ -d "$SESSION_DIR" ]; then
                printf '%s\n' 'restore_failed' > "$SESSION_DIR/state"
            fi
            err 'restore gagal; lock dan snapshot dipertahankan untuk recovery manual.'
            _rc=1
        fi
    fi
    [ -n "$PING_PID" ] && kill -2 "$PING_PID" 2>/dev/null || true
    if [ "$LOCKED" = 1 ] && [ -d "$LOCK_DIR" ] && [ "$_restore_ok" = 1 ]; then rm -rf "$LOCK_DIR"; fi
    exit "$_rc"
}

apply_bbr() {
    _cc="$1"
    if ! write_sysctl_checked net.core.default_qdisc fq; then
        write_sysctl_checked net.core.default_qdisc fq_codel || return 1
    fi
    write_sysctl_checked net.ipv4.tcp_congestion_control "$_cc"
}
apply_latency_bundle() {
    write_sysctl_checked net.ipv4.tcp_fastopen 3 &&
    write_sysctl_checked net.ipv4.tcp_slow_start_after_idle 0 &&
    write_sysctl_checked net.ipv4.tcp_mtu_probing 1 &&
    write_sysctl_checked net.ipv4.tcp_fin_timeout 15
}
apply_wmem_floor() {
    _base=$(read_backup net.ipv4.tcp_wmem) || return 1
    set -- $_base
    _min=${1:-4096}; _def=${2:-16384}; _max=${3:-4194304}
    if [ "$_def" -lt 65536 ] && [ "$_max" -ge 65536 ]; then
        _def=65536
    fi
    if [ "$_def" = "${2:-16384}" ]; then
        WMEM_EFFECTIVE=0
        return 2
    fi
    WMEM_EFFECTIVE=1
    write_sysctl_checked net.ipv4.tcp_wmem "$_min $_def $_max"
}

apply_candidate() {
    _id="$1"
    restore_boot_values || return 1
    WMEM_EFFECTIVE=0
    case "$_id" in
        stock) ;;
        bbr_only) apply_bbr bbr || return 1 ;;
        latency_only) apply_latency_bundle || return 1 ;;
        fastopen_only) write_sysctl_checked net.ipv4.tcp_fastopen 3 || return 1 ;;
        slowstart_only) write_sysctl_checked net.ipv4.tcp_slow_start_after_idle 0 || return 1 ;;
        mtu_only) write_sysctl_checked net.ipv4.tcp_mtu_probing 1 || return 1 ;;
        fin_only) write_sysctl_checked net.ipv4.tcp_fin_timeout 15 || return 1 ;;
        balanced) apply_bbr bbr && apply_latency_bundle || return 1 ;;
        persistent60|persistent180|persistent300)
            apply_bbr bbr && apply_latency_bundle || return 1
            _ka=${_id#persistent}
            write_sysctl_checked net.ipv4.tcp_keepalive_time "$_ka" &&
            write_sysctl_checked net.ipv4.tcp_keepalive_intvl 15 &&
            write_sysctl_checked net.ipv4.tcp_keepalive_probes 4 || return 1
            ;;
        balanced_wmem)
            apply_bbr bbr && apply_latency_bundle || return 1
            apply_wmem_floor
            _wr=$?
            [ "$_wr" -eq 0 ] || [ "$_wr" -eq 2 ] || return 1
            ;;
        full_tweak)
            apply_bbr bbr && apply_latency_bundle || return 1
            write_sysctl_checked net.ipv4.tcp_keepalive_time 180 &&
            write_sysctl_checked net.ipv4.tcp_keepalive_intvl 15 &&
            write_sysctl_checked net.ipv4.tcp_keepalive_probes 4 || return 1
            apply_wmem_floor
            _wr=$?
            [ "$_wr" -eq 0 ] || [ "$_wr" -eq 2 ] || return 1
            ;;
        bbr3_balanced)
            _avail=$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)
            case " $_avail " in *' bbr3 '*) ;; *) err 'BBR3 tidak tersedia'; return 1 ;; esac
            apply_bbr bbr3 && apply_latency_bundle || return 1
            ;;
        *) err "candidate tidak dikenal: $_id"; return 1 ;;
    esac
    return 0
}

parse_ping() {
    _file="$1"
    _rtt=$(grep -E 'rtt |round-trip' "$_file" 2>/dev/null | tail -n 1)
    _vals=$(printf '%s\n' "$_rtt" | sed -n 's/.*= *\([0-9.][0-9.]*\)\/\([0-9.][0-9.]*\)\/\([0-9.][0-9.]*\)\/\([0-9.][0-9.]*\).*/\2 \4/p')
    _avg=$(printf '%s' "$_vals" | awk '{print $1}')
    _jitter=$(printf '%s' "$_vals" | awk '{print $2}')
    _loss=$(sed -n 's/.* \([0-9][0-9.]*\)% packet loss.*/\1/p' "$_file" 2>/dev/null | tail -n 1)
    _txrx=$(sed -n 's/^[[:space:]]*\([0-9][0-9]*\) packets transmitted, \([0-9][0-9]*\) received.*/\1 \2/p' "$_file" 2>/dev/null | tail -n 1)
    _tx=$(printf '%s' "$_txrx" | awk '{print $1}')
    _rx=$(printf '%s' "$_txrx" | awk '{print $2}')
    [ -n "$_avg" ] || _avg=-1
    [ -n "$_jitter" ] || _jitter=-1
    [ -n "$_loss" ] || _loss=100
    [ -n "$_tx" ] || _tx=0
    [ -n "$_rx" ] || _rx=0
    printf '%s %s %s %s %s\n' "$_avg" "$_jitter" "$_loss" "$_tx" "$_rx"
}

json_number_after() {
    _file="$1"; _object="$2"; _field="$3"
    awk -v obj="\"$_object\"" -v fld="\"$_field\"" '
        index($0,obj) {inside=1; next}
        inside && index($0,fld) {
            sub(/^.*:/,"",$0); gsub(/[ ,\t]/,"",$0); print $0; exit
        }
    ' "$_file" 2>/dev/null
}

iperf_one() {
    _direction="$1"; _candidate="$2"; _trial="$3"
    _tag="${_candidate}_${_direction}_${_trial}"
    _json="$SESSION_DIR/raw/${_tag}.json"
    _ping_idle_file="$SESSION_DIR/raw/${_tag}_idle.ping"
    _ping_load_file="$SESSION_DIR/raw/${_tag}_loaded.ping"

    ping -c 5 -W 2 "$PING_TARGET" > "$_ping_idle_file" 2>&1 || true
    _idle=$(parse_ping "$_ping_idle_file")
    _idle_avg=$(printf '%s' "$_idle" | awk '{print $1}')
    _idle_jitter=$(printf '%s' "$_idle" | awk '{print $2}')
    _idle_loss=$(printf '%s' "$_idle" | awk '{print $3}')
    _idle_tx=$(printf '%s' "$_idle" | awk '{print $4}')
    _idle_rx=$(printf '%s' "$_idle" | awk '{print $5}')

    ping -i 0.2 "$PING_TARGET" > "$_ping_load_file" 2>&1 &
    PING_PID=$!
    sleep 1
    if [ "$_direction" = upload ]; then
        "$IPERF_BIN" -c "$IPERF_SERVER" -n "$TEST_BYTES" -P 1 -J --connect-timeout 5000 > "$_json" 2> "$SESSION_DIR/raw/${_tag}.err"
        _iperf_rc=$?
    else
        "$IPERF_BIN" -c "$IPERF_SERVER" -n "$TEST_BYTES" -P 1 -R -J --connect-timeout 5000 > "$_json" 2> "$SESSION_DIR/raw/${_tag}.err"
        _iperf_rc=$?
    fi
    kill -2 "$PING_PID" 2>/dev/null || true
    wait "$PING_PID" 2>/dev/null || true
    PING_PID=
    [ "$_iperf_rc" -eq 0 ] || { err "iperf3 gagal: $_tag (exit $_iperf_rc)"; return 1; }

    _bps=$(json_number_after "$_json" sum_received bits_per_second)
    _retr=$(json_number_after "$_json" sum_sent retransmits)
    case "$_bps" in ''|*[!0-9.]* ) err "throughput JSON tidak terbaca: $_tag"; return 1 ;; esac
    [ -n "$_retr" ] || _retr=0
    _mbps=$(awk -v b="$_bps" 'BEGIN {printf "%.3f", b/1000000}')
    _loaded=$(parse_ping "$_ping_load_file")
    _loaded_avg=$(printf '%s' "$_loaded" | awk '{print $1}')
    _loaded_jitter=$(printf '%s' "$_loaded" | awk '{print $2}')
    _loaded_loss=$(printf '%s' "$_loaded" | awk '{print $3}')
    _loaded_tx=$(printf '%s' "$_loaded" | awk '{print $4}')
    _loaded_rx=$(printf '%s' "$_loaded" | awk '{print $5}')
    _actual_cc=$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)

    printf '%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s\n' \
        "$_candidate" "$_trial" "$_direction" "$_mbps" \
        "$_idle_avg" "$_idle_jitter" "$_idle_loss" "$_idle_tx" "$_idle_rx" \
        "$_loaded_avg" "$_loaded_jitter" "$_loaded_loss" "$_loaded_tx" "$_loaded_rx" \
        "$_retr" "$_actual_cc" >> "$SESSION_DIR/results.csv"
    return 0
}

make_summary() {
    _input="$SESSION_DIR/results.csv"
    _output="$SESSION_DIR/summary.csv"
    awk -F, '
        function median_of(arr, c, n,    tmp, i, j, t) {
            for (i = 1; i <= n; i++) tmp[i] = arr[c, i]
            for (i = 1; i <= n; i++)
                for (j = i + 1; j <= n; j++)
                    if (tmp[i] > tmp[j]) { t = tmp[i]; tmp[i] = tmp[j]; tmp[j] = t }
            if (n % 2 == 1) return tmp[(n + 1) / 2]
            return (tmp[n / 2] + tmp[n / 2 + 1]) / 2
        }
        function stddev_of(arr, c, n, mean,    i, sum, d) {
            if (n < 2) return 0
            sum = 0
            for (i = 1; i <= n; i++) { d = arr[c, i] - mean; sum += d * d }
            return sqrt(sum / (n - 1))
        }
        function calc_conf(n, cvu, cvd) {
            if (n < 2) return "none"
            if (n == 2) return "low"
            if (n == 3) { if (cvu < 20 && cvd < 20) return "medium"; return "low" }
            if (cvu < 15 && cvd < 15) return "high"
            if (cvu < 25 && cvd < 25) return "medium"
            return "low"
        }
        BEGIN { minJ = -1; minLJ = -1; minP = -1 }
        NR == 1 { next }
        {
            c = $1; dir = $3; mb = $4 + 0
            ia = $5 + 0; ij = $6 + 0
            itx = $8 + 0; irx = $9 + 0
            la = $10 + 0; lj = $11 + 0
            ltx = $13 + 0; lrx = $14 + 0
            rt = $15 + 0
            if (dir == "upload") { un[c]++; up_s[c, un[c]] = mb }
            else { dn_n[c]++; dn_s[c, dn_n[c]] = mb }
            if (ia > 0) { idle_n[c]++; idle_s[c, idle_n[c]] = ia }
            if (ij >= 0) { ijit[c] += ij; ijit_n[c]++ }
            if (la > 0) { load_n[c]++; load_s[c, load_n[c]] = la }
            if (lj >= 0) { ljit[c] += lj; ljit_n[c]++ }
            tx_tot[c] += itx + ltx
            rx_tot[c] += irx + lrx
            retrans[c] += rt
            if (!(c in seen)) { seen[c] = 1; order[++count] = c }
        }
        END {
            for (i = 1; i <= count; i++) {
                c = order[i]
                n = un[c]; s = 0; for (j = 1; j <= n; j++) s += up_s[c, j]
                up_m[c] = n > 0 ? s / n : 0
                up_cv[c] = (n > 1 && up_m[c] > 0) ? stddev_of(up_s, c, n, up_m[c]) / up_m[c] * 100 : 0
                up_med[c] = n > 0 ? median_of(up_s, c, n) : 0

                n = dn_n[c]; s = 0; for (j = 1; j <= n; j++) s += dn_s[c, j]
                dn_m[c] = n > 0 ? s / n : 0
                dn_cv[c] = (n > 1 && dn_m[c] > 0) ? stddev_of(dn_s, c, n, dn_m[c]) / dn_m[c] * 100 : 0
                dn_med[c] = n > 0 ? median_of(dn_s, c, n) : 0

                geom[c] = sqrt(up_m[c] * dn_m[c])

                n = idle_n[c]; s = 0; for (j = 1; j <= n; j++) s += idle_s[c, j]
                idle_avg[c] = n > 0 ? s / n : 0

                n = load_n[c]; s = 0; for (j = 1; j <= n; j++) s += load_s[c, j]
                loaded_avg[c] = n > 0 ? s / n : 0

                jitter_avg[c] = ijit_n[c] > 0 ? ijit[c] / ijit_n[c] : -1
                loaded_jit[c] = ljit_n[c] > 0 ? ljit[c] / ljit_n[c] : -1
                loss_pct[c] = tx_tot[c] > 0 ? (tx_tot[c] - rx_tot[c]) / tx_tot[c] * 100 : -1

                min_n = un[c] < dn_n[c] ? un[c] : dn_n[c]
                conf[c] = calc_conf(min_n, up_cv[c], dn_cv[c])

                if (geom[c] > maxG) maxG = geom[c]
                if (idle_avg[c] > 0 && (minI == 0 || idle_avg[c] < minI)) minI = idle_avg[c]
                if (jitter_avg[c] >= 0 && (minJ < 0 || jitter_avg[c] < minJ)) minJ = jitter_avg[c]
                if (loaded_avg[c] > 0 && (minL == 0 || loaded_avg[c] < minL)) minL = loaded_avg[c]
                if (loaded_jit[c] >= 0 && (minLJ < 0 || loaded_jit[c] < minLJ)) minLJ = loaded_jit[c]
                if (loss_pct[c] >= 0 && (minP < 0 || loss_pct[c] < minP)) minP = loss_pct[c]
                if (i == 1 || retrans[c] < minR) minR = retrans[c]
            }
            print "candidate,upload_mbps,download_mbps,geomean_mbps,idle_avg_ms,idle_jitter_ms,loaded_avg_ms,loaded_jitter_ms,packet_loss_pct,retransmits,score,eligibility,cv_upload_pct,cv_download_pct,packets_tx,packets_rx,confidence,up_median_mbps,dn_median_mbps"
            for (i = 1; i <= count; i++) {
                c = order[i]
                G = geom[c]; I = idle_avg[c]; J = jitter_avg[c]
                L = loaded_avg[c]; LJ = loaded_jit[c]; P = loss_pct[c]; R = retrans[c]
                t = (maxG > 0 ? G / maxG : 0) * 100
                li = (I > 0 && minI > 0 ? minI / I * 100 : 0)
                ji = (J >= 0 && minJ >= 0 ? (minJ == 0 ? (J == 0 ? 100 : 0) : minJ / J * 100) : 0)
                ll = (L > 0 && minL > 0 ? minL / L * 100 : 0)
                jl = (LJ >= 0 && minLJ >= 0 ? (minLJ == 0 ? (LJ == 0 ? 100 : 0) : minLJ / LJ * 100) : 0)
                lp = (P < 0 ? 0 : (P <= 0 ? 100 : (P >= 5 ? 0 : 100 - P / 5 * 100)))
                rr = (R <= 0 && minR <= 0 ? 100 : (R > 0 ? minR / R * 100 : 100))
                score = 0.30 * t + 0.10 * li + 0.10 * ji + 0.20 * ll + 0.10 * jl + 0.10 * lp + 0.10 * rr
                eligible = "RANKED"
                if (I <= 0 || L <= 0 || J < 0 || LJ < 0) eligible = "INSUFFICIENT_PING_METRICS"
                if (P < 0) eligible = "INSUFFICIENT_PACKET_DATA"
                if (c ~ /^persistent/ || c == "full_tweak") eligible = "NOT_RANKED_KEEPALIVE_NOT_MEASURED"
                if (c == "fastopen_only" || c == "slowstart_only" || c == "mtu_only" || c == "fin_only") eligible = "DIAGNOSTIC_ONLY_PARAMETER_ISOLATION"
                if (c == "bbr3_balanced") eligible = "MANUAL_REVIEW_BBR3"
                if (c == "balanced_wmem") eligible = "REVIEW_WMEM_EFFECT"
                printf "%s,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.3f,%.0f,%.2f,%s,%.2f,%.2f,%d,%d,%s,%.3f,%.3f\n", c,up_m[c],dn_m[c],G,I,J,L,LJ,P,R,score,eligible,up_cv[c],dn_cv[c],tx_tot[c],rx_tot[c],conf[c],up_med[c],dn_med[c]
            }
        }
    ' "$_input" > "$_output"

    awk -F, '
        NR == 1 { next }
        $12 == "RANKED" {
            if ($11 + 0 > best) { best = $11 + 0; best_id = $1; best_conf = $17 }
            if ($4 + 0 > best_thr) { best_thr = $4 + 0; best_thr_id = $1 }
            if (!resp_seen || $7 + 0 < best_resp) { best_resp = $7 + 0; best_resp_id = $1; resp_seen = 1 }
            cv = ($13 + $14) / 2
            if (!stab_seen || cv + 0 < best_stab + 0) { best_stab = cv; best_stab_id = $1; stab_seen = 1 }
        }
        END {
            if (best_id == "") {
                print "{\"candidate\":null,\"score\":0,\"confidence\":\"none\",\"note\":\"Tidak ada kandidat yang memenuhi syarat ranking.\"}"
                exit
            }
            printf "{\"candidate\":\"%s\",\"score\":%.2f,\"confidence\":\"%s\",\"categories\":{\"best_throughput\":{\"candidate\":\"%s\",\"geomean_mbps\":%.3f},\"best_responsiveness\":{\"candidate\":\"%s\",\"loaded_avg_ms\":%.3f},\"best_stability\":{\"candidate\":\"%s\",\"cv_avg_pct\":%.2f}},\"note\":\"Ranking statistik internal; tinjau raw samples dan kondisi radio sebelum apply.\"}\n", best_id, best, best_conf, best_thr_id, best_thr, best_resp_id, best_resp, best_stab_id, best_stab
        }
    ' "$_output" > "$SESSION_DIR/recommendation.json"
}

run_benchmark() {
    _mode="$1"
    case "$_mode" in
        quick) REPEATS=2; TEST_BYTES=4M; CANDIDATES='stock bbr_only latency_only balanced'; ESTIMATE='64 MiB maksimum' ;;
        full)
            [ "$2" = confirm-data ] || { err 'Full benchmark memakai hingga sekitar 672 MiB. Jalankan: run full confirm-data'; return 1; }
            REPEATS=3; TEST_BYTES=8M
            CANDIDATES='stock bbr_only latency_only fastopen_only slowstart_only mtu_only fin_only balanced persistent60 persistent180 persistent300 balanced_wmem full_tweak bbr3_balanced'
            ESTIMATE='sekitar 624-672 MiB; kandidat WMEM dapat dilewati bila tidak mengubah nilai'
            ;;
        diag)
            _diag_list="$2"
            _diag_repeats="$3"
            [ -n "$_diag_list" ] || { err 'gunakan: run diag <cand1,cand2> <repeats>'; return 1; }
            [ -n "$_diag_repeats" ] || { err 'gunakan: run diag <cand1,cand2> <repeats>'; return 1; }
            case "$_diag_repeats" in
                [1-9]|10) ;;
                *) err 'repeats harus 1-10'; return 1 ;;
            esac
            CANDIDATES=$(printf '%s' "$_diag_list" | tr ',' ' ')
            REPEATS="$_diag_repeats"
            TEST_BYTES=4M
            _c=0
            for _x in $CANDIDATES; do
                case "$_x" in
                    stock|bbr_only|latency_only|fastopen_only|slowstart_only|mtu_only|fin_only|balanced|persistent60|persistent180|persistent300|balanced_wmem|full_tweak|bbr3_balanced) ;;
                    *) err "kandidat tidak dikenal: $_x"; return 1 ;;
                esac
                _c=$((_c + 1))
            done
            [ "$_c" -ge 1 ] || { err 'minimal satu kandidat'; return 1; }
            ESTIMATE="$((_c * REPEATS * 8)) MiB maksimum (4M per arah x 2 arah x $REPEATS repeats)"
            ;;
        *) err 'gunakan run quick, run full confirm-data, atau run diag <cand1,cand2> <repeats>'; return 1 ;;
    esac

    preflight || return 1
    acquire_lock || return 1
    snapshot_now || { rm -rf "$LOCK_DIR"; LOCKED=0; return 1; }
    ACTIVE=1
    trap cleanup EXIT HUP INT TERM
    printf 'candidate,trial,direction,throughput_mbps,idle_avg_ms,idle_jitter_ms,idle_loss_pct,idle_tx,idle_rx,loaded_avg_ms,loaded_jitter_ms,loaded_loss_pct,loaded_tx,loaded_rx,retransmits,actual_cc\n' > "$SESSION_DIR/results.csv"
    printf '%s\n' "mode=$_mode" "repeats=$REPEATS" "bytes_per_direction=$TEST_BYTES" "data_estimate=$ESTIMATE" > "$SESSION_DIR/test_plan.txt"
    _route_before=$(cat "$SESSION_DIR/route_signature" 2>/dev/null)
    _route_after=$(route_sig "$PING_TARGET") || { err 'route menghilang sebelum benchmark'; return 1; }
    [ "$_route_before" = "$_route_after" ] || { err 'route berubah setelah snapshot'; return 1; }

    set -- $CANDIDATES
    _candidate_count=$#
    _total=$((_candidate_count * REPEATS))
    _index=0
    _trial=1
    while [ "$_trial" -le "$REPEATS" ]; do
        if [ $((_trial % 2)) -eq 1 ]; then
            _ordered_candidates="$CANDIDATES"
        else
            _ordered_candidates=$(printf '%s\n' "$CANDIDATES" | awk '{for(i=NF;i>=1;i--) {printf "%s%s", $i, (i>1?" ":"\n")}}')
        fi
        for _candidate in $_ordered_candidates; do
            _index=$((_index + 1))
            progress running "$_candidate" "$_index" "$_total" "apply candidate; trial=$_trial"
            say "[STEP $_index/$_total] candidate=$_candidate trial=$_trial"
            if ! apply_candidate "$_candidate"; then err "apply candidate gagal: $_candidate"; return 1; fi
            if [ "$_candidate" = balanced_wmem ] && [ "${WMEM_EFFECTIVE:-0}" = 0 ]; then
                printf '%s\n' 'SKIPPED_NO_EFFECT' > "$SESSION_DIR/${_candidate}.status"
                say "[SKIP] $_candidate: WMEM Floor tidak mengubah tcp_wmem kernel."
                restore_boot_values || return 1
                continue
            fi
            _actual_cc=$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)
            for _direction in upload download; do
                progress running "$_candidate" "$_index" "$_total" "trial=$_trial direction=$_direction"
                _now_route=$(route_sig "$PING_TARGET") || { err 'route Internet hilang saat benchmark'; return 1; }
                _now_iperf_route=$(route_sig "$IPERF_SERVER") || { err 'route iperf hilang saat benchmark'; return 1; }
                [ "$_now_route" = "$_route_before" ] && [ "$_now_iperf_route" = "$_route_before" ] || { err 'route/source IP berubah saat benchmark; sesi dihentikan'; return 1; }
                iperf_one "$_direction" "$_candidate" "$_trial" || return 1
                _after_route=$(route_sig "$PING_TARGET") || { err 'route Internet hilang setelah pengujian'; return 1; }
                _after_iperf_route=$(route_sig "$IPERF_SERVER") || { err 'route iperf hilang setelah pengujian'; return 1; }
                [ "$_after_route" = "$_route_before" ] && [ "$_after_iperf_route" = "$_route_before" ] || { err 'route/source IP berubah selama pengujian; sesi dihentikan'; return 1; }
            done
            printf 'TESTED cc=%s wmem_effective=%s\n' "$_actual_cc" "${WMEM_EFFECTIVE:-0}" > "$SESSION_DIR/${_candidate}.status"
            restore_boot_values || { err "gagal restore stock antar-kandidat setelah $_candidate"; return 1; }
        done
        _trial=$((_trial + 1))
    done

    make_summary
    restore_session || return 1
    ACTIVE=0
    printf '%s\n' 'restored' > "$SESSION_DIR/restore_status"
    printf '%s\n' 'completed' > "$SESSION_DIR/state"
    progress complete - "$_total" "$_total" 'benchmark selesai; snapshot awal dipulihkan'
    _gps_after=$(grep '^GPS_OPTIMIZE=' "$CONFIG_FILE" 2>/dev/null | tail -n 1 | cut -d= -f2)
    _gps_before=$(cat "$SESSION_DIR/gps_optimize_before" 2>/dev/null)
    if [ "$_gps_after" != "$_gps_before" ]; then err 'GPS_OPTIMIZE berubah di luar benchmark; periksa konfigurasi'; fi
    rm -rf "$LOCK_DIR"
    LOCKED=0
    trap - EXIT HUP INT TERM
    say "BENCHMARK_COMPLETE=$SESSION_DIR"
    say "SUMMARY=$SESSION_DIR/summary.csv"
    say "RECOMMENDATION=$SESSION_DIR/recommendation.json"
    say "GPS_OPTIMIZE_BEFORE=$_gps_before"
    say "GPS_OPTIMIZE_AFTER=$_gps_after"
}

show_status() {
    if [ -d "$LOCK_DIR" ]; then
        _pid=$(cat "$LOCK_DIR/pid" 2>/dev/null)
        _lock_state=locked
    else
        _pid=null
        _lock_state=idle
    fi
    _latest=$(cat "$BENCH_DIR/latest" 2>/dev/null)
    _state=none
    [ -n "$_latest" ] && [ -f "$_latest/state" ] && _state=$(cat "$_latest/state")
    printf '{"lock":"%s","pid":"%s","latest_state":"%s","latest_session":"%s"}\n' \
        "$_lock_state" "$_pid" "$_state" "$(printf '%s' "$_latest" | sed 's/"/\\"/g')"
}

cancel_run() {
    [ -d "$LOCK_DIR" ] || { err 'tidak ada benchmark aktif'; return 1; }
    _pid=$(cat "$LOCK_DIR/pid" 2>/dev/null)
    [ -n "$_pid" ] || { err 'PID benchmark tidak tercatat'; return 1; }
    _cmdline=$(tr '\000' ' ' < "/proc/$_pid/cmdline" 2>/dev/null)
    case "$_cmdline" in *net_benchmark.sh*) ;; *) err 'PID lock tidak menunjuk net_benchmark.sh'; return 1 ;; esac
    kill -INT "$_pid" 2>/dev/null || { err 'gagal mengirim sinyal cancel'; return 1; }
    say "CANCEL_SENT pid=$_pid; proses akan restore melalui trap."
}

cmd_progress() {
    _latest=$(cat "$BENCH_DIR/latest" 2>/dev/null)
    _lock_state=idle
    _pid=null
    if [ -d "$LOCK_DIR" ]; then
        _lock_state=locked
        _pid=$(cat "$LOCK_DIR/pid" 2>/dev/null)
        [ -n "$_pid" ] || _pid=null
    fi
    _sess_json=$(printf '%s' "$_latest" | sed 's/"/\\"/g')
    if [ -n "$_latest" ] && [ -f "$_latest/progress.json" ]; then
        _prog=$(cat "$_latest/progress.json" 2>/dev/null | tr -d '\n')
        printf '{"lock":"%s","pid":"%s","session":"%s","progress":%s}\n' \
            "$_lock_state" "$_pid" "$_sess_json" "${_prog:-null}"
    else
        printf '{"lock":"%s","pid":"%s","session":"%s","progress":null}\n' \
            "$_lock_state" "$_pid" "$_sess_json"
    fi
}

cmd_history() {
    printf '{"sessions":['
    _first=1
    _dirs=$(find "$BENCH_DIR" -maxdepth 1 -type d -name 'session_*' 2>/dev/null | sort -r)
    for _d in $_dirs; do
        [ -d "$_d" ] || continue
        _started=$(cat "$_d/started_at" 2>/dev/null | tr '\n' ' ' | sed 's/"/\\"/g')
        _mode=$(sed -n 's/^mode=//p' "$_d/test_plan.txt" 2>/dev/null | head -n 1)
        [ -n "$_mode" ] || _mode=unknown
        _state=$(cat "$_d/state" 2>/dev/null)
        [ -n "$_state" ] || _state=unknown
        _restore=$(cat "$_d/restore_status" 2>/dev/null)
        [ -n "$_restore" ] || _restore=unknown
        _rec=$(cat "$_d/recommendation.json" 2>/dev/null)
        _cand=$(printf '%s' "$_rec" | awk '{if (match($0, /"candidate":"[^"]*"/)) {s=substr($0,RSTART,RLENGTH); gsub(/"candidate":"|"/,"",s); print s; exit}}')
        _score=$(printf '%s' "$_rec" | awk '{if (match($0, /"score":[0-9.]+/)) {s=substr($0,RSTART,RLENGTH); sub(/"score":/,"",s); print s; exit}}')
        _conf=$(printf '%s' "$_rec" | awk '{if (match($0, /"confidence":"[^"]*"/)) {s=substr($0,RSTART,RLENGTH); gsub(/"confidence":"|"/,"",s); print s; exit}}')
        if [ -n "$_cand" ]; then _cand_json="\"$_cand\""; else _cand_json=null; fi
        [ -n "$_score" ] || _score=0
        if [ -n "$_conf" ]; then _conf_json="\"$_conf\""; else _conf_json=null; fi
        [ "$_first" -eq 1 ] || printf ','
        _first=0
        _d_json=$(printf '%s' "$_d" | sed 's/"/\\"/g')
        printf '{"path":"%s","started_at":"%s","mode":"%s","state":"%s","restore_status":"%s","candidate":%s,"score":%s,"confidence":%s}' \
            "$_d_json" "$_started" "$_mode" "$_state" "$_restore" "$_cand_json" "$_score" "$_conf_json"
    done
    printf ']}\n'
}

cmd_session() {
    _p="$1"
    [ -d "$_p" ] || { err "sesi tidak ditemukan: $_p"; return 1; }
    _mode=$(sed -n 's/^mode=//p' "$_p/test_plan.txt" 2>/dev/null | head -n 1)
    _repeats=$(sed -n 's/^repeats=//p' "$_p/test_plan.txt" 2>/dev/null | head -n 1)
    _bytes=$(sed -n 's/^bytes_per_direction=//p' "$_p/test_plan.txt" 2>/dev/null | head -n 1)
    _started=$(cat "$_p/started_at" 2>/dev/null | tr '\n' ' ')
    _state=$(cat "$_p/state" 2>/dev/null)
    _restore=$(cat "$_p/restore_status" 2>/dev/null)
    _rec=$(cat "$_p/recommendation.json" 2>/dev/null)
    _summary_json='[]'
    if [ -f "$_p/summary.csv" ]; then
        _hnf=$(head -1 "$_p/summary.csv" 2>/dev/null | awk -F, '{print NF}')
        if [ "$_hnf" = "19" ]; then
            _summary_json=$(awk -F, '
                BEGIN {printf "["; first=1}
                NR>1 {
                    if (!first) printf ","; first=0
                    gsub(/"/, "", $1); gsub(/"/, "", $12); gsub(/"/, "", $17)
                    printf "{\"candidate\":\"%s\",\"upload\":%s,\"download\":%s,\"geomean\":%s,\"idle_avg\":%s,\"idle_jitter\":%s,\"loaded_avg\":%s,\"loaded_jitter\":%s,\"loss\":%s,\"retransmits\":%s,\"score\":%s,\"eligibility\":\"%s\",\"cv_upload\":%s,\"cv_download\":%s,\"packets_tx\":%s,\"packets_rx\":%s,\"confidence\":\"%s\",\"up_median\":%s,\"dn_median\":%s}", $1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17,$18,$19
                }
                END {print "]"}' "$_p/summary.csv" 2>/dev/null)
        fi
    fi
    printf '{"path":"%s","started_at":"%s","mode":"%s","repeats":"%s","bytes_per_direction":"%s","state":"%s","restore_status":"%s","recommendation":%s,"summary":%s}\n' \
        "$(printf '%s' "$_p" | sed 's/"/\\"/g')" "$_started" "$_mode" "$_repeats" "$_bytes" "$_state" "$_restore" \
        "${_rec:-null}" "${_summary_json:-[]}"
}

cmd_launch() {
    _mode="$1"
    shift
    case "$_mode" in
        quick|full|diag) ;;
        *) printf '{"error":"mode tidak dikenal: %s"}\n' "$_mode"; return 1 ;;
    esac
    if [ "$_mode" = full ]; then
        [ "${1:-}" = confirm-data ] || { printf '{"error":"full butuh argumen confirm-data"}\n'; return 1; }
    fi
    if [ "$_mode" = diag ]; then
        [ -n "${1:-}" ] && [ -n "${2:-}" ] || { printf '{"error":"diag butuh <candidates> <repeats>"}\n'; return 1; }
    fi
    if [ -d "$LOCK_DIR" ]; then
        printf '{"error":"benchmark sudah berjalan"}\n'
        return 1
    fi
    mkdir -p "$BENCH_DIR" 2>/dev/null || { printf '{"error":"gagal membuat BENCH_DIR"}\n'; return 1; }
    _log="$BENCH_DIR/launch_$(date '+%Y%m%d_%H%M%S' 2>/dev/null)_$$.log"
    ( sh "$0" run "$_mode" "$@" > "$_log" 2>&1 < /dev/null & )
    sleep 1
    printf '{"launched":true,"mode":"%s","log":"%s"}\n' "$_mode" "$(printf '%s' "$_log" | sed 's/"/\\"/g')"
}

case "${1:-help}" in
    preflight) preflight ;;
    run)
        [ $# -ge 2 ] || { err 'gunakan run quick|full confirm-data|diag <list> <repeats>'; exit 1; }
        _run_mode="$2"
        shift 2
        run_benchmark "$_run_mode" "$@"
        ;;
    status) show_status ;;
    cancel) cancel_run ;;
    progress) cmd_progress ;;
    history) cmd_history ;;
    session)
        [ $# -ge 2 ] || { echo '{"error":"gunakan: session <path>"}'; exit 1; }
        cmd_session "$2"
        ;;
    launch)
        [ $# -ge 2 ] || { echo '{"error":"gunakan: launch <quick|full|diag> [args]"}'; exit 1; }
        _launch_mode="$2"
        shift 2
        cmd_launch "$_launch_mode" "$@"
        ;;
    restore)
        if [ -d "$LOCK_DIR" ]; then
            _pid=$(cat "$LOCK_DIR/pid" 2>/dev/null)
            _cmdline=$(tr '\000' ' ' < "/proc/$_pid/cmdline" 2>/dev/null)
            case "$_cmdline" in *net_benchmark.sh*) err "benchmark masih berjalan (PID $_pid); gunakan cancel"; exit 1 ;; esac
        fi
        recover_stale_lock
        ;;
    *)
        say 'FlashGPS Network Benchmark Engine'
        say '  preflight                  pemeriksaan tool/route tanpa perubahan'
        say '  run quick                  4 kandidat, 2 pengulangan, ~64 MiB maksimum'
        say '  run full confirm-data      semua kandidat, ~624-672 MiB maksimum'
        say '  status                     status sesi terakhir'
        say '  cancel                     batalkan sesi dan jalankan rollback'
        say '  restore                    pulihkan snapshot sesi yang terhenti'
        say '  run diag <list> <repeats>  subset kandidat dengan repeats custom'
        say '  progress                   JSON progres sesi terakhir + lock state'
        say '  history                    daftar sesi di benchmark/'
        say '  session <path>             detail JSON satu sesi'
        say '  launch <mode> [args]       jalankan run di belakang (return cepat)'
        ;;
esac

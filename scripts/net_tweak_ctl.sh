#!/system/bin/sh

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
MODDIR=$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)
MOD_ID=$(sed -n 's/^id=//p' "$MODDIR/module.prop" 2>/dev/null | head -n 1 | tr -d '\r')
[ -n "$MOD_ID" ] || MOD_ID="flashgps_gps_optimize"

STATE_DIR="/data/adb/${MOD_ID}_state"
BACKUP_FILE="$STATE_DIR/backup.env"
BOOT_ID_FILE="$STATE_DIR/boot_id"
CONFIG_FILE="$STATE_DIR/config.env"
FEATURES_FILE="$MODDIR/scripts/features.conf"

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

key_to_path() {
    printf '/proc/sys/%s' "$(printf '%s' "$1" | tr '.' '/')"
}

json_esc() {
    printf '%s' "$1" | tr '\r\n' '  ' | sed 's/\\/\\\\/g; s/"/\\"/g'
}

as_bit() {
    [ "$1" = "1" ] && echo 1 || echo 0
}

write_sysctl() {
    [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] || return 1
    key="$1"
    val="$2"
    path=$(key_to_path "$key")
    [ -w "$path" ] || return 1
    printf '%s\n' "$val" > "$path" 2>/dev/null
}

get_backup_val() {
    target="$1"
    [ -f "$BACKUP_FILE" ] || return 1
    while IFS='=' read -r k v; do
        if [ "$k" = "$target" ]; then
            printf '%s' "$v"
            return 0
        fi
    done < "$BACKUP_FILE"
    return 1
}

restore_key() {
    val=$(get_backup_val "$1")
    [ -n "$val" ] && write_sysctl "$1" "$val" >/dev/null 2>&1 || true
}

ensure_backup() {
    mkdir -p "$STATE_DIR"
    cur_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
    old_boot=$(cat "$BOOT_ID_FILE" 2>/dev/null)
    if [ ! -f "$BACKUP_FILE" ] || [ -z "$cur_boot" ] || [ "$cur_boot" != "$old_boot" ]; then
        : > "$BACKUP_FILE"
        for k in $PARAM_KEYS; do
            p=$(key_to_path "$k")
            if [ -r "$p" ]; then
                v=$(tr '\t' ' ' < "$p" 2>/dev/null)
                printf '%s=%s\n' "$k" "$v" >> "$BACKUP_FILE"
            fi
        done
        [ -n "$cur_boot" ] && printf '%s\n' "$cur_boot" > "$BOOT_ID_FILE"
    fi
}

ensure_config() {
    mkdir -p "$STATE_DIR"
    if [ ! -f "$CONFIG_FILE" ]; then
        cat <<'CONF_DEF' > "$CONFIG_FILE"
NET_BBR=1
NET_TCP_LATENCY=1
NET_KEEPALIVE=0
NET_KEEPALIVE_TIME=180
NET_WMEM_FLOOR=0
GPS_OPTIMIZE=1
CONF_DEF
    fi
}

get_conf() {
    target="$1"
    fallback="$2"
    if [ -f "$CONFIG_FILE" ]; then
        while IFS='=' read -r k v; do
            if [ "$k" = "$target" ]; then
                printf '%s' "$v"
                return 0
            fi
        done < "$CONFIG_FILE"
    fi
    printf '%s' "$fallback"
}

set_conf() {
    key="$1"
    val="$2"
    ensure_config
    tmp="${CONFIG_FILE}.tmp.$$"
    grep -v "^${key}=" "$CONFIG_FILE" > "$tmp" 2>/dev/null || true
    printf '%s=%s\n' "$key" "$val" >> "$tmp"
    mv "$tmp" "$CONFIG_FILE"
}

network_benchmark_guard() {
    _bench_lock="$STATE_DIR/benchmark/lock"
    if [ -d "$_bench_lock" ]; then
        _lock_boot=$(cat "$_bench_lock/boot_id" 2>/dev/null)
        _cur_boot=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null)
        if [ -n "$_lock_boot" ] && [ -n "$_cur_boot" ] && [ "$_lock_boot" != "$_cur_boot" ]; then
            return 0
        fi
        printf '{"error":"Network Benchmark sedang berjalan atau memerlukan recovery; perubahan profil jaringan ditahan."}\n'
        return 1
    fi
    return 0
}

load_net_config() {
    ensure_config
    NET_BBR=$(get_conf "NET_BBR" "1")
    NET_TCP_LATENCY=$(get_conf "NET_TCP_LATENCY" "1")
    NET_KEEPALIVE=$(get_conf "NET_KEEPALIVE" "0")
    NET_KEEPALIVE_TIME=$(get_conf "NET_KEEPALIVE_TIME" "180")
    NET_WMEM_FLOOR=$(get_conf "NET_WMEM_FLOOR" "0")
    case "$NET_KEEPALIVE_TIME" in
        60|180|300) ;;
        *) NET_KEEPALIVE_TIME=180 ;;
    esac
}

apply_network() {
    network_benchmark_guard || return 1
    ensure_backup
    load_net_config

    # 1. TCP BBR + FQ
    if [ "$NET_BBR" = "1" ]; then
        avail_cc=$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)
        case " $avail_cc " in
            *" bbr "*)
                write_sysctl "net.core.default_qdisc" "fq" || write_sysctl "net.core.default_qdisc" "fq_codel"
                write_sysctl "net.ipv4.tcp_congestion_control" "bbr"
                ;;
            *)
                write_sysctl "net.core.default_qdisc" "fq_codel"
                ;;
        esac
    else
        restore_key "net.core.default_qdisc"
        restore_key "net.ipv4.tcp_congestion_control"
    fi

    # 2. Fast Open, Slow-Start After Idle, MTU Probing, FIN Timeout
    if [ "$NET_TCP_LATENCY" = "1" ]; then
        write_sysctl "net.ipv4.tcp_fastopen" "3"
        write_sysctl "net.ipv4.tcp_slow_start_after_idle" "0"
        write_sysctl "net.ipv4.tcp_mtu_probing" "1"
        write_sysctl "net.ipv4.tcp_fin_timeout" "15"
    else
        restore_key "net.ipv4.tcp_fastopen"
        restore_key "net.ipv4.tcp_slow_start_after_idle"
        restore_key "net.ipv4.tcp_mtu_probing"
        restore_key "net.ipv4.tcp_fin_timeout"
    fi

    # 3. Keepalive Seluler
    if [ "$NET_KEEPALIVE" = "1" ]; then
        write_sysctl "net.ipv4.tcp_keepalive_time" "$NET_KEEPALIVE_TIME"
        write_sysctl "net.ipv4.tcp_keepalive_intvl" "15"
        write_sysctl "net.ipv4.tcp_keepalive_probes" "4"
    else
        restore_key "net.ipv4.tcp_keepalive_time"
        restore_key "net.ipv4.tcp_keepalive_intvl"
        restore_key "net.ipv4.tcp_keepalive_probes"
    fi

    # 4. Pertahankan batas buffer asli kernel; hanya naikkan default tcp_wmem bila di bawah 64 KB
    restore_key "net.core.rmem_max"
    restore_key "net.core.wmem_max"
    restore_key "net.ipv4.tcp_rmem"
    if [ "$NET_WMEM_FLOOR" = "1" ]; then
        bwmem=$(get_backup_val "net.ipv4.tcp_wmem")
        if [ -n "$bwmem" ]; then
            set -- $bwmem
            w_min="${1:-4096}"
            w_def="${2:-16384}"
            w_max="${3:-4194304}"
            if [ "$w_def" -lt 65536 ] && [ "$w_max" -ge 65536 ]; then
                w_def=65536
            fi
            write_sysctl "net.ipv4.tcp_wmem" "$w_min $w_def $w_max"
        fi
    else
        restore_key "net.ipv4.tcp_wmem"
    fi
}

run_feature_script_checked() {
    rel="$1"
    [ -n "$rel" ] || return 0
    case "$rel" in
        /*|*..*) echo "Path skrip tidak valid: $rel"; return 1 ;;
    esac
    full="$MODDIR/$rel"
    [ -f "$full" ] || { echo "Skrip tidak ditemukan: $rel"; return 1; }
    out=$(sh "$full" 2>&1)
    rc=$?
    if [ "$rc" -ne 0 ]; then
        [ -n "$out" ] && printf '%s
' "$out" || echo "Skrip gagal (exit $rc)"
        return 1
    fi
    return 0
}

feature_log() {
    mkdir -p "$STATE_DIR" 2>/dev/null || return 1
    _stamp=$(date '+%F %T' 2>/dev/null)
    [ -n "$_stamp" ] || _stamp="unknown-time"
    printf '[%s] %s\n' "$_stamp" "$*" >> "$STATE_DIR/feature.log"
}

run_feature_script() {
    rel="$1"
    [ -n "$rel" ] || return 0
    out=$(run_feature_script_checked "$rel" 2>&1)
    rc=$?
    if [ "$rc" -ne 0 ]; then
        feature_log "ERROR feature script $rel failed (exit $rc): $out"
        return 1
    fi
    return 0
}

apply_features() {
    [ -f "$FEATURES_FILE" ] || return 0
    failed=0
    while IFS='|' read -r fkey ftitle fdesc fon foff; do
        case "$fkey" in ''|'#'*) continue ;; esac
        fkey=$(printf '%s' "$fkey" | tr -cd 'A-Z0-9_')
        [ -n "$fkey" ] || continue
        fdefault=0
        case "$fkey" in GPS_OPTIMIZE) fdefault=1 ;; esac
        fval=$(get_conf "$fkey" "$fdefault")
        if [ "$fval" = "1" ]; then
            _feature_script="$fon"
        else
            _feature_script="$foff"
        fi
        if ! run_feature_script "$_feature_script"; then
            failed=1
        fi
    done < "$FEATURES_FILE"
    return "$failed"
}

restore_clean() {
    failed=0
    if [ -f "$BACKUP_FILE" ]; then
        while IFS='=' read -r k v; do
            [ -n "$k" ] && write_sysctl "$k" "$v" >/dev/null 2>&1 || true
        done < "$BACKUP_FILE"
    fi
    if [ -f "$FEATURES_FILE" ]; then
        while IFS='|' read -r fkey ftitle fdesc fon foff; do
            case "$fkey" in ''|'#'*) continue ;; esac
            if ! run_feature_script "$foff"; then
                failed=1
            fi
        done < "$FEATURES_FILE"
    fi
    if [ "$failed" -eq 0 ]; then
        rm -rf "$STATE_DIR"
    else
        feature_log "ERROR restore_clean incomplete; state/runtime files preserved for safe recovery."
    fi
    return "$failed"
}

detect_profile() {
    if [ "$NET_BBR" = "0" ] && [ "$NET_TCP_LATENCY" = "0" ] &&
       [ "$NET_KEEPALIVE" = "0" ] && [ "$NET_WMEM_FLOOR" = "0" ]; then
        PROFILE_ID="stock"
        PROFILE_LABEL="Stock"
    elif [ "$NET_BBR" = "1" ] && [ "$NET_TCP_LATENCY" = "1" ] &&
         [ "$NET_KEEPALIVE" = "0" ] && [ "$NET_WMEM_FLOOR" = "0" ]; then
        PROFILE_ID="balanced"
        PROFILE_LABEL="Balanced"
    elif [ "$NET_BBR" = "1" ] && [ "$NET_TCP_LATENCY" = "1" ] &&
         [ "$NET_KEEPALIVE" = "1" ] && [ "$NET_WMEM_FLOOR" = "0" ]; then
        PROFILE_ID="persistent"
        PROFILE_LABEL="Persistent Connection"
    else
        PROFILE_ID="custom"
        PROFILE_LABEL="Kustom"
    fi
}

verify_fail() {
    VERIFY_OK=0
    if [ -n "$VERIFY_DETAILS" ]; then
        VERIFY_DETAILS="$VERIFY_DETAILS; $1"
    else
        VERIFY_DETAILS="$1"
    fi
}

verify_value() {
    _verify_key="$1"
    _verify_expected="$2"
    _verify_path=$(key_to_path "$_verify_key")
    _verify_actual=$(tr '\t' ' ' < "$_verify_path" 2>/dev/null)
    if [ "$_verify_actual" != "$_verify_expected" ]; then
        verify_fail "$_verify_key aktual=$_verify_actual target=$_verify_expected"
    fi
}

verify_backup_value() {
    _verify_key="$1"
    _verify_expected=$(get_backup_val "$_verify_key")
    if [ -n "$_verify_expected" ]; then
        verify_value "$_verify_key" "$_verify_expected"
    else
        verify_fail "backup $_verify_key tidak tersedia"
    fi
}

verify_network() {
    VERIFY_OK=1
    VERIFY_DETAILS="Semua parameter jaringan sesuai konfigurasi."

    if [ "$NET_BBR" = "1" ]; then
        case " $avail_cc " in
            *" bbr "*)
                verify_value "net.ipv4.tcp_congestion_control" "bbr"
                case "$qd_now" in fq|fq_codel) ;; *) verify_fail "default qdisc aktual=$qd_now target=fq/fq_codel" ;; esac
                ;;
            *) verify_fail "BBR dikonfigurasi ON tetapi tidak tersedia di kernel" ;;
        esac
    else
        verify_backup_value "net.core.default_qdisc"
        verify_backup_value "net.ipv4.tcp_congestion_control"
    fi

    if [ "$NET_TCP_LATENCY" = "1" ]; then
        verify_value "net.ipv4.tcp_fastopen" "3"
        verify_value "net.ipv4.tcp_slow_start_after_idle" "0"
        verify_value "net.ipv4.tcp_mtu_probing" "1"
        verify_value "net.ipv4.tcp_fin_timeout" "15"
    else
        verify_backup_value "net.ipv4.tcp_fastopen"
        verify_backup_value "net.ipv4.tcp_slow_start_after_idle"
        verify_backup_value "net.ipv4.tcp_mtu_probing"
        verify_backup_value "net.ipv4.tcp_fin_timeout"
    fi

    if [ "$NET_KEEPALIVE" = "1" ]; then
        verify_value "net.ipv4.tcp_keepalive_time" "$NET_KEEPALIVE_TIME"
        verify_value "net.ipv4.tcp_keepalive_intvl" "15"
        verify_value "net.ipv4.tcp_keepalive_probes" "4"
    else
        verify_backup_value "net.ipv4.tcp_keepalive_time"
        verify_backup_value "net.ipv4.tcp_keepalive_intvl"
        verify_backup_value "net.ipv4.tcp_keepalive_probes"
    fi

    verify_backup_value "net.core.rmem_max"
    verify_backup_value "net.core.wmem_max"
    verify_backup_value "net.ipv4.tcp_rmem"
    _expected_wmem=$(get_backup_val "net.ipv4.tcp_wmem")
    if [ -n "$_expected_wmem" ] && [ "$NET_WMEM_FLOOR" = "1" ]; then
        set -- $_expected_wmem
        _wmin="${1:-4096}"
        _wdef="${2:-16384}"
        _wmax="${3:-4194304}"
        if [ "$_wdef" -lt 65536 ] && [ "$_wmax" -ge 65536 ]; then _wdef=65536; fi
        _expected_wmem="$_wmin $_wdef $_wmax"
    fi
    if [ -n "$_expected_wmem" ]; then
        verify_value "net.ipv4.tcp_wmem" "$_expected_wmem"
    else
        verify_fail "backup net.ipv4.tcp_wmem tidak tersedia"
    fi

    if [ "$VERIFY_OK" = "1" ]; then
        VERIFY_DETAILS="Semua sysctl sesuai profil; buffer asli kernel dipertahankan."
    fi
}

cmd_profile() {
    network_benchmark_guard || return 1
    _profile="$1"
    case "$_profile" in
        balanced)
            set_conf "NET_BBR" "1"
            set_conf "NET_TCP_LATENCY" "1"
            set_conf "NET_KEEPALIVE" "0"
            set_conf "NET_KEEPALIVE_TIME" "180"
            set_conf "NET_WMEM_FLOOR" "0"
            ;;
        stock)
            set_conf "NET_BBR" "0"
            set_conf "NET_TCP_LATENCY" "0"
            set_conf "NET_KEEPALIVE" "0"
            set_conf "NET_KEEPALIVE_TIME" "180"
            set_conf "NET_WMEM_FLOOR" "0"
            ;;
        persistent)
            set_conf "NET_BBR" "1"
            set_conf "NET_TCP_LATENCY" "1"
            set_conf "NET_KEEPALIVE" "1"
            set_conf "NET_KEEPALIVE_TIME" "180"
            set_conf "NET_WMEM_FLOOR" "0"
            ;;
        experimental)
            printf '{"error":"Profil Experimental belum dapat diterapkan. Tunggu benchmark BBR3 dan validasi kompatibilitas."}\n'
            return 1
            ;;
        *)
            printf '{"error":"Profil tidak dikenal. Gunakan balanced, stock, atau persistent."}\n'
            return 1
            ;;
    esac
    apply_network
    cmd_status
}

cmd_monitor() {
    _monitor_target="1.1.1.1"
    _monitor_route=$(ip route get "$_monitor_target" 2>/dev/null | awk '{for (i=1;i<=NF;i++) if ($i=="dev") {print $(i+1); exit}}')
    [ -n "$_monitor_route" ] || _monitor_route="-"

    _rx1=0; _tx1=0; _rx2=0; _tx2=0
    if [ "$_monitor_route" != "-" ] && [ -r "/sys/class/net/$_monitor_route/statistics/rx_bytes" ]; then
        _rx1=$(cat "/sys/class/net/$_monitor_route/statistics/rx_bytes" 2>/dev/null)
        _tx1=$(cat "/sys/class/net/$_monitor_route/statistics/tx_bytes" 2>/dev/null)
    fi

    _ping_out=$(ping -c 5 -W 2 "$_monitor_target" 2>&1 || true)
    _rtt_line=$(printf '%s\n' "$_ping_out" | grep -E 'rtt |round-trip' | tail -n 1)
    _rtt_vals=$(printf '%s\n' "$_rtt_line" | sed -n 's/.*= *//p')
    _idle_avg=$(printf '%s' "$_rtt_vals" | cut -d/ -f2)
    _jitter=$(printf '%s' "$_rtt_vals" | cut -d/ -f4 | sed 's/[[:space:]]*ms$//')
    _loss=$(printf '%s\n' "$_ping_out" | sed -n 's/.* \([0-9][0-9.]*\)% packet loss.*/\1/p' | tail -n 1)
    [ -n "$_idle_avg" ] || _idle_avg="-"
    [ -n "$_jitter" ] || _jitter="-"
    [ -n "$_loss" ] || _loss="100"

    # Passive interface throughput sample; this is traffic rate, not a speed test.
    if [ "$_monitor_route" != "-" ] && [ -r "/sys/class/net/$_monitor_route/statistics/rx_bytes" ]; then
        _rx1=$(cat "/sys/class/net/$_monitor_route/statistics/rx_bytes" 2>/dev/null)
        _tx1=$(cat "/sys/class/net/$_monitor_route/statistics/tx_bytes" 2>/dev/null)
    fi
    sleep 2
    if [ "$_monitor_route" != "-" ] && [ -r "/sys/class/net/$_monitor_route/statistics/rx_bytes" ]; then
        _rx2=$(cat "/sys/class/net/$_monitor_route/statistics/rx_bytes" 2>/dev/null)
        _tx2=$(cat "/sys/class/net/$_monitor_route/statistics/tx_bytes" 2>/dev/null)
    fi
    _rx_delta=$((_rx2 - _rx1)); _tx_delta=$((_tx2 - _tx1))
    [ "$_rx_delta" -ge 0 ] 2>/dev/null || _rx_delta=0
    [ "$_tx_delta" -ge 0 ] 2>/dev/null || _tx_delta=0
    _rx_mbps=$(awk -v d="$_rx_delta" 'BEGIN {printf "%.2f", d*8/2/1000000}')
    _tx_mbps=$(awk -v d="$_tx_delta" 'BEGIN {printf "%.2f", d*8/2/1000000}')

    _tcp_stats=$(awk '
        $1 == "Tcp:" {
            if (!header) { for (i=2; i<=NF; i++) idx[$i]=i; header=1; next }
            else { r=$(idx["RetransSegs"]); o=$(idx["OutSegs"]); printf "%d %d\n", r+0, o+0; exit }
        }
    ' /proc/net/snmp 2>/dev/null)
    _tcp_retrans=$(printf '%s' "$_tcp_stats" | awk '{print $1}')
    _tcp_out=$(printf '%s' "$_tcp_stats" | awk '{print $2}')
    [ -n "$_tcp_retrans" ] || _tcp_retrans=0
    [ -n "$_tcp_out" ] || _tcp_out=0

    if [ "$_monitor_route" = "-" ]; then
        _recommendation="Rute internet tidak terdeteksi. Periksa data seluler dan interface aktif."
    elif [ "$_idle_avg" = "-" ] || [ "$_loss" = "100" ]; then
        _recommendation="Target ping tidak terjangkau. Periksa sinyal, kuota, dan rute sebelum mengubah profil."
    else
        _poor=$(awk -v a="$_idle_avg" -v l="$_loss" 'BEGIN { if (a+0 >= 100 || l+0 >= 5) print 1; else print 0 }')
        if [ "$_poor" = "1" ]; then
            _recommendation="Latency atau packet loss sedang tinggi. Ulangi pengukuran saat sinyal stabil; jangan berganti profil hanya dari satu sampel."
        else
            _recommendation="Koneksi terjangkau. Balanced tetap menjadi titik awal; bandingkan hasil pada kondisi jaringan yang berbeda."
        fi
    fi

    printf '{"target":"%s","route_dev":"%s","idle_avg_ms":"%s","jitter_ms":"%s","packet_loss_pct":"%s","rx_mbps":"%s","tx_mbps":"%s","tcp_retrans_total":"%s","tcp_out_total":"%s","loaded_avg_ms":null,"loaded_note":"Loaded latency memerlukan pengujian dengan beban terkontrol; monitor pasif tidak menghasilkan beban.","recommendation":"%s"}\n' \
        "$_monitor_target" "$(json_esc "$_monitor_route")" "$(json_esc "$_idle_avg")" \
        "$(json_esc "$_jitter")" "$(json_esc "$_loss")" "$(json_esc "$_rx_mbps")" \
        "$(json_esc "$_tx_mbps")" "$(json_esc "$_tcp_retrans")" "$(json_esc "$_tcp_out")" \
        "$(json_esc "$_recommendation")"
}

cmd_status() {
    ensure_backup
    load_net_config

    cc_now=$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)
    avail_cc=$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)
    qd_now=$(cat /proc/sys/net/core/default_qdisc 2>/dev/null)
    fo_now=$(cat /proc/sys/net/ipv4/tcp_fastopen 2>/dev/null)
    ss_now=$(cat /proc/sys/net/ipv4/tcp_slow_start_after_idle 2>/dev/null)
    mtu_now=$(cat /proc/sys/net/ipv4/tcp_mtu_probing 2>/dev/null)
    fin_now=$(cat /proc/sys/net/ipv4/tcp_fin_timeout 2>/dev/null)
    ka_now=$(cat /proc/sys/net/ipv4/tcp_keepalive_time 2>/dev/null)
    wmem_now=$(tr '\t' ' ' < /proc/sys/net/ipv4/tcp_wmem 2>/dev/null)
    rmem_now=$(tr '\t' ' ' < /proc/sys/net/ipv4/tcp_rmem 2>/dev/null)
    route_dev=$(ip route get 1.1.1.1 2>/dev/null | awk '{for (i = 1; i <= NF; i++) if ($i == "dev") {print $(i+1); exit}}')
    [ -n "$route_dev" ] || route_dev="-"

    bbr_cnt=0
    bbr3_cnt=0
    cubic_cnt=0
    reno_cnt=0
    if command -v ss >/dev/null 2>&1; then
        counts=$(ss -ti state established 2>/dev/null | awk '{
            for (i = 1; i <= NF; i++) {
                if ($i == "bbr") b++
                else if ($i == "bbr3") b3++
                else if ($i == "cubic") c++
                else if ($i == "reno") r++
            }
        } END { printf "%d %d %d %d\n", b+0, b3+0, c+0, r+0 }')
        bbr_cnt=$(echo "$counts" | cut -d' ' -f1)
        bbr3_cnt=$(echo "$counts" | cut -d' ' -f2)
        cubic_cnt=$(echo "$counts" | cut -d' ' -f3)
        reno_cnt=$(echo "$counts" | cut -d' ' -f4)
    fi

    detect_profile
    verify_network

    printf '{\n'
    printf '  "mod_id": "%s",\n' "$(json_esc "$MOD_ID")"
    printf '  "state_dir": "%s",\n' "$(json_esc "$STATE_DIR")"
    kernel_release=$(uname -r 2>/dev/null)
    kernel_build=$(sed -n 's/^Linux version \([^ ]*\).*/\1/p' /proc/version 2>/dev/null | head -n 1)
    printf '  "kernel": "%s",\n' "$(json_esc "$kernel_release")"
    printf '  "kernel_release": "%s",\n' "$(json_esc "$kernel_release")"
    printf '  "kernel_build": "%s",\n' "$(json_esc "$kernel_build")"
    printf '  "profile": {"id":"%s","label":"%s"},\n' \
        "$(json_esc "$PROFILE_ID")" "$(json_esc "$PROFILE_LABEL")"
    printf '  "verification": {"ok":%d,"details":"%s"},\n' \
        "${VERIFY_OK:-0}" "$(json_esc "$VERIFY_DETAILS")"
    printf '  "live": {\n'
    printf '    "cc": "%s",\n' "$(json_esc "$cc_now")"
    printf '    "avail_cc": "%s",\n' "$(json_esc "$avail_cc")"
    printf '    "qdisc": "%s",\n' "$(json_esc "$qd_now")"
    printf '    "fastopen": "%s",\n' "$(json_esc "$fo_now")"
    printf '    "slow_start": "%s",\n' "$(json_esc "$ss_now")"
    printf '    "mtu_probing": "%s",\n' "$(json_esc "$mtu_now")"
    printf '    "fin_timeout": "%s",\n' "$(json_esc "$fin_now")"
    printf '    "keepalive_time": "%s",\n' "$(json_esc "$ka_now")"
    printf '    "tcp_wmem": "%s",\n' "$(json_esc "$wmem_now")"
    printf '    "tcp_rmem": "%s",\n' "$(json_esc "$rmem_now")"
    printf '    "route_dev": "%s",\n' "$(json_esc "$route_dev")"
    printf '    "bbr_sockets": %d,\n' "${bbr_cnt:-0}"
    printf '    "bbr3_sockets": %d,\n' "${bbr3_cnt:-0}"
    printf '    "cubic_sockets": %d,\n' "${cubic_cnt:-0}"
    printf '    "reno_sockets": %d\n' "${reno_cnt:-0}"
    printf '  },\n'
    printf '  "config": {\n'
    printf '    "NET_BBR": %d,\n' "$(as_bit "$NET_BBR")"
    printf '    "NET_TCP_LATENCY": %d,\n' "$(as_bit "$NET_TCP_LATENCY")"
    printf '    "NET_KEEPALIVE": %d,\n' "$(as_bit "$NET_KEEPALIVE")"
    printf '    "NET_KEEPALIVE_TIME": %d,\n' "$NET_KEEPALIVE_TIME"
    printf '    "NET_WMEM_FLOOR": %d\n' "$(as_bit "$NET_WMEM_FLOOR")"
    printf '  },\n'
    printf '  "features": [\n'
    first_feat=1
    if [ -f "$FEATURES_FILE" ]; then
        while IFS='|' read -r fkey ftitle fdesc fon foff; do
            case "$fkey" in ''|'#'*) continue ;; esac
            fkey=$(printf '%s' "$fkey" | tr -cd 'A-Z0-9_')
            [ -n "$fkey" ] || continue
            fdefault=0
            case "$fkey" in GPS_OPTIMIZE) fdefault=1 ;; esac
            fval=$(get_conf "$fkey" "$fdefault")
            [ "$fval" = "1" ] && fval=1 || fval=0
            [ "$first_feat" -eq 1 ] || printf ',\n'
            first_feat=0
            printf '    {"key":"%s","title":"%s","desc":"%s","enabled":%d}' \
                "$(json_esc "$fkey")" "$(json_esc "$ftitle")" "$(json_esc "$fdesc")" "$fval"
        done < "$FEATURES_FILE"
    fi
    printf '\n  ],\n'
    _snap_avail=0
    [ -f "$STATE_DIR/snapshots/last_snapshot" ] && _snap_avail=1
    printf '  "snapshot_available": %d\n' "$_snap_avail"
    printf '}\n'
}

cmd_set() {
    key="$1"
    val="$2"
    case "$key" in
        NET_BBR|NET_TCP_LATENCY|NET_KEEPALIVE|NET_WMEM_FLOOR|NET_KEEPALIVE_TIME)
            network_benchmark_guard || return 1
            ;;
    esac
    case "$key" in
        NET_BBR|NET_TCP_LATENCY|NET_KEEPALIVE|NET_WMEM_FLOOR)
            case "$val" in 0|1) ;; *) echo '{"error":"nilai harus 0 atau 1"}'; exit 1 ;; esac
            set_conf "$key" "$val"
            apply_network
            cmd_status
            ;;
        NET_KEEPALIVE_TIME)
            case "$val" in 60|180|300) ;; *) echo '{"error":"keepalive harus 60, 180, atau 300"}'; exit 1 ;; esac
            set_conf "$key" "$val"
            apply_network
            cmd_status
            ;;
        *)
            found=0
            if [ -f "$FEATURES_FILE" ]; then
                while IFS='|' read -r fkey ftitle fdesc fon foff; do
                    case "$fkey" in ''|'#'*) continue ;; esac
                    if [ "$fkey" = "$key" ]; then
                        case "$val" in 0|1) ;; *) echo '{"error":"nilai harus 0 atau 1"}'; exit 1 ;; esac
                        if [ "$val" = "1" ]; then
                            _t_script="$fon"
                        else
                            _t_script="$foff"
                        fi
                        if ! _err=$(run_feature_script_checked "$_t_script"); then
                            printf '{"error":"%s"}\n' "$(json_esc "$_err")"
                            exit 1
                        fi
                        set_conf "$key" "$val"
                        found=1
                        break
                    fi
                done < "$FEATURES_FILE"
            fi
            if [ "$found" -eq 0 ]; then
                echo '{"error":"key tidak dikenal"}'
                exit 1
            fi
            cmd_status
            ;;
    esac
}

cmd_apply_recommended() {
    _session="$1"
    [ -d "$_session" ] || { printf '{"error":"sesi tidak ditemukan: %s"}\n' "$(json_esc "$_session")"; return 1; }
    _rec_file="$_session/recommendation.json"
    [ -f "$_rec_file" ] || { printf '{"error":"recommendation.json tidak ada di sesi"}\n'; return 1; }
    _cand=$(awk '{if (match($0, /"candidate":"[^"]*"/)) {s=substr($0,RSTART,RLENGTH); gsub(/"candidate":"|"/,"",s); print s; exit}}' "$_rec_file")
    [ -n "$_cand" ] || { printf '{"error":"candidate tidak terbaca dari recommendation.json"}\n'; return 1; }
    [ "$_cand" = "null" ] && { printf '{"error":"tidak ada kandidat yang direkomendasikan"}\n'; return 1; }
    case "$_cand" in
        stock|bbr_only|latency_only|balanced|persistent60|persistent180|persistent300|full_tweak|balanced_wmem) ;;
        *) printf '{"error":"kandidat %s belum dapat diterapkan lewat WebUI (butuh v1.5)"}\n' "$_cand"; return 1 ;;
    esac
    network_benchmark_guard || return 1
    _snap_dir="$STATE_DIR/snapshots"
    mkdir -p "$_snap_dir" || return 1
    _stamp=$(date '+%Y%m%d_%H%M%S' 2>/dev/null)
    [ -n "$_stamp" ] || _stamp="unknown"
    _snap="$_snap_dir/config.before_apply_${_stamp}.env"
    cp "$CONFIG_FILE" "$_snap" || { printf '{"error":"gagal snapshot config"}\n'; return 1; }
    load_net_config
    detect_profile
    _prev_profile="$PROFILE_ID"
    case "$_cand" in
        stock)
            set_conf "NET_BBR" "0"
            set_conf "NET_TCP_LATENCY" "0"
            set_conf "NET_KEEPALIVE" "0"
            set_conf "NET_KEEPALIVE_TIME" "180"
            set_conf "NET_WMEM_FLOOR" "0"
            ;;
        bbr_only)
            set_conf "NET_BBR" "1"
            set_conf "NET_TCP_LATENCY" "0"
            set_conf "NET_KEEPALIVE" "0"
            set_conf "NET_KEEPALIVE_TIME" "180"
            set_conf "NET_WMEM_FLOOR" "0"
            ;;
        latency_only)
            set_conf "NET_BBR" "0"
            set_conf "NET_TCP_LATENCY" "1"
            set_conf "NET_KEEPALIVE" "0"
            set_conf "NET_KEEPALIVE_TIME" "180"
            set_conf "NET_WMEM_FLOOR" "0"
            ;;
        balanced)
            set_conf "NET_BBR" "1"
            set_conf "NET_TCP_LATENCY" "1"
            set_conf "NET_KEEPALIVE" "0"
            set_conf "NET_KEEPALIVE_TIME" "180"
            set_conf "NET_WMEM_FLOOR" "0"
            ;;
        persistent60)
            set_conf "NET_BBR" "1"
            set_conf "NET_TCP_LATENCY" "1"
            set_conf "NET_KEEPALIVE" "1"
            set_conf "NET_KEEPALIVE_TIME" "60"
            set_conf "NET_WMEM_FLOOR" "0"
            ;;
        persistent180)
            set_conf "NET_BBR" "1"
            set_conf "NET_TCP_LATENCY" "1"
            set_conf "NET_KEEPALIVE" "1"
            set_conf "NET_KEEPALIVE_TIME" "180"
            set_conf "NET_WMEM_FLOOR" "0"
            ;;
        persistent300)
            set_conf "NET_BBR" "1"
            set_conf "NET_TCP_LATENCY" "1"
            set_conf "NET_KEEPALIVE" "1"
            set_conf "NET_KEEPALIVE_TIME" "300"
            set_conf "NET_WMEM_FLOOR" "0"
            ;;
        full_tweak)
            set_conf "NET_BBR" "1"
            set_conf "NET_TCP_LATENCY" "1"
            set_conf "NET_KEEPALIVE" "1"
            set_conf "NET_KEEPALIVE_TIME" "180"
            set_conf "NET_WMEM_FLOOR" "1"
            ;;
        balanced_wmem)
            set_conf "NET_BBR" "1"
            set_conf "NET_TCP_LATENCY" "1"
            set_conf "NET_KEEPALIVE" "0"
            set_conf "NET_KEEPALIVE_TIME" "180"
            set_conf "NET_WMEM_FLOOR" "1"
            ;;
    esac
    apply_network
    load_net_config
    detect_profile
    avail_cc=$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)
    qd_now=$(cat /proc/sys/net/core/default_qdisc 2>/dev/null)
    verify_network
    if [ "$VERIFY_OK" != "1" ]; then
        if [ -f "$_snap" ]; then
            cp "$_snap" "$CONFIG_FILE"
            apply_network
            load_net_config
            detect_profile
            avail_cc=$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)
            qd_now=$(cat /proc/sys/net/core/default_qdisc 2>/dev/null)
            verify_network
            if [ "$VERIFY_OK" != "1" ]; then
                printf '{"error":"apply dan rollback gagal verifikasi","verification":{"ok":0,"details":"%s"}}\n' "$(json_esc "$VERIFY_DETAILS")"
                return 1
            fi
            printf '{"error":"verifikasi gagal setelah apply; rollback berhasil","verification":{"ok":0,"details":"%s"}}\n' "$(json_esc "$VERIFY_DETAILS")"
            return 1
        fi
        printf '{"error":"verifikasi gagal dan snapshot tidak tersedia","verification":{"ok":0,"details":"%s"}}\n' "$(json_esc "$VERIFY_DETAILS")"
        return 1
    fi
    printf '%s\n' "$_snap" > "$_snap_dir/last_snapshot"
    printf '%s\n' "$_session" > "$_snap_dir/last_apply_session"
    printf '%s\n' "$_prev_profile" > "$_snap_dir/previous_profile"
    printf '{"ok":1,"applied_candidate":"%s","session":"%s","previous_profile_id":"%s","current_profile_id":"%s","current_profile_label":"%s","verification":{"ok":1,"details":"%s"}}\n' \
        "$_cand" "$(json_esc "$_session")" "$_prev_profile" "$PROFILE_ID" "$(json_esc "$PROFILE_LABEL")" "$(json_esc "$VERIFY_DETAILS")"
}

cmd_restore_previous() {
    _snap_dir="$STATE_DIR/snapshots"
    _last_snap_file="$_snap_dir/last_snapshot"
    [ -f "$_last_snap_file" ] || { printf '{"error":"tidak ada snapshot apply sebelumnya"}\n'; return 1; }
    _snap=$(cat "$_last_snap_file" 2>/dev/null)
    [ -f "$_snap" ] || { printf '{"error":"file snapshot tidak ditemukan"}\n'; return 1; }
    network_benchmark_guard || return 1
    cp "$_snap" "$CONFIG_FILE" || { printf '{"error":"gagal restore config dari snapshot"}\n'; return 1; }
    apply_network
    load_net_config
    detect_profile
    avail_cc=$(cat /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null)
    qd_now=$(cat /proc/sys/net/core/default_qdisc 2>/dev/null)
    verify_network
    if [ "$VERIFY_OK" != "1" ]; then
        printf '{"error":"restore berhasil tapi verifikasi gagal","verification":{"ok":0,"details":"%s"}}\n' "$(json_esc "$VERIFY_DETAILS")"
        return 1
    fi
    rm -f "$_last_snap_file" "$_snap_dir/previous_profile" "$_snap_dir/last_apply_session"
    printf '{"ok":1,"restored_profile_id":"%s","restored_profile_label":"%s","verification":{"ok":1,"details":"%s"}}\n' \
        "$PROFILE_ID" "$(json_esc "$PROFILE_LABEL")" "$(json_esc "$VERIFY_DETAILS")"
}

cmd_update_status() {
    _status_file="$STATE_DIR/update_status.json"
    _dismiss_file="$STATE_DIR/update_dismissed_version"
    if [ -f "$_status_file" ]; then
        _raw=$(cat "$_status_file" 2>/dev/null | tr -d '\n')
    else
        _raw='{"installed":"","latest":"","has_update":0,"html_url":"","published_at":"","checked_at":"","error":"belum pernah cek"}'
    fi
    _dismissed=""
    if [ -f "$_dismiss_file" ]; then
        _dismissed=$(cat "$_dismiss_file" 2>/dev/null | tr -d '\r\n')
    fi
    printf '{"status":%s,"dismissed":"%s"}\n' "$_raw" "$(json_esc "$_dismissed")"
}

cmd_update_dismiss() {
    _version="$1"
    case "$_version" in
        ''|*[!A-Za-z0-9._-]*) echo '{"error":"version tidak valid"}'; return 1 ;;
    esac
    mkdir -p "$STATE_DIR" 2>/dev/null
    printf '%s\n' "$_version" > "$STATE_DIR/update_dismissed_version"
    printf '{"ok":1,"dismissed":"%s"}\n' "$(json_esc "$_version")"
}

case "${1:-status}" in
    status)
        cmd_status
        ;;
    apply)
        apply_network
        apply_features
        ;;
    set)
        [ $# -ge 3 ] || { echo '{"error":"gunakan: set <KEY> <VAL>"}'; exit 1; }
        cmd_set "$2" "$3"
        ;;
    profile)
        [ $# -ge 2 ] || { echo '{"error":"gunakan: profile <balanced|stock|persistent>"}'; exit 1; }
        cmd_profile "$2"
        ;;
    verify)
        cmd_status
        ;;
    monitor)
        cmd_monitor
        ;;
    preset_on)
        network_benchmark_guard || exit 1
        set_conf "NET_BBR" "1"
        set_conf "NET_TCP_LATENCY" "1"
        set_conf "NET_KEEPALIVE" "1"
        set_conf "NET_WMEM_FLOOR" "1"
        apply_network
        cmd_status
        ;;
    preset_stock)
        network_benchmark_guard || exit 1
        set_conf "NET_BBR" "0"
        set_conf "NET_TCP_LATENCY" "0"
        set_conf "NET_KEEPALIVE" "0"
        set_conf "NET_WMEM_FLOOR" "0"
        apply_network
        cmd_status
        ;;
    ping)
        ping -c 4 -W 2 1.1.1.1 2>&1 || true
        ;;
    restore_clean)
        network_benchmark_guard || exit 1
        restore_clean
        ;;
    apply-recommended)
        [ $# -ge 2 ] || { echo '{"error":"gunakan: apply-recommended <session_path>"}'; exit 1; }
        cmd_apply_recommended "$2"
        ;;
    restore-previous)
        cmd_restore_previous
        ;;
    update-check)
        [ -f "$MODDIR/scripts/update_check.sh" ] || { echo '{"error":"update_check.sh tidak ada"}'; exit 1; }
        sh "$MODDIR/scripts/update_check.sh"
        ;;
    update-status)
        cmd_update_status
        ;;
    update-dismiss)
        [ $# -ge 2 ] || { echo '{"error":"gunakan: update-dismiss <version>"}'; exit 1; }
        cmd_update_dismiss "$2"
        ;;
    benchmark)
        [ -f "$MODDIR/scripts/net_benchmark.sh" ] || { echo '{"error":"net_benchmark.sh tidak ditemukan"}'; exit 1; }
        shift
        sh "$MODDIR/scripts/net_benchmark.sh" "$@"
        ;;
    *)
        echo '{"error":"perintah tidak dikenal"}'
        exit 1
        ;;
esac

#!/system/bin/sh
# >>> net_latency_webui hook >>>
[ -f "${0%/*}/scripts/net_tweak_ctl.sh" ] && sh "${0%/*}/scripts/net_tweak_ctl.sh" restore_clean >/dev/null 2>&1
# <<< net_latency_webui hook <<<

#!/system/bin/sh

# Default: directories 0755, regular files 0644.
set_perm_recursive "$MODPATH" 0 0 0755 0644

# Scripts executed by KernelSU or the WebUI backend must be executable.
for _script in \
    "$MODPATH/service.sh" \
    "$MODPATH/uninstall.sh" \
    "$MODPATH/scripts/net_tweak_ctl.sh" \
    "$MODPATH/scripts/gps_on.sh" \
    "$MODPATH/scripts/gps_off.sh" \
    "$MODPATH/scripts/update_check.sh"
do
    [ -f "$_script" ] && set_perm "$_script" 0 0 0755
done

[ -f "$MODPATH/module.prop" ] && set_perm "$MODPATH/module.prop" 0 0 0644
[ -f "$MODPATH/skip_mount" ] && set_perm "$MODPATH/skip_mount" 0 0 0644
[ -d "$MODPATH/configs" ] && set_perm_recursive "$MODPATH/configs" 0 0 0755 0644
[ -d "$MODPATH/webroot" ] && set_perm_recursive "$MODPATH/webroot" 0 0 0755 0644

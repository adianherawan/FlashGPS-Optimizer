# Install Guide - FlashGPS GPS Optimize

## Prerequisites
- KernelSU or Magisk installed
- Root access
- Qualcomm device (optimized for veux / SD695)

## Method A: KernelSU Manager (Recommended)
1. Open KernelSU Manager
2. Tab Modules
3. Tap Install from storage
4. Select flashgps_gps_optimize-v1.0.zip
5. Wait for notification
6. Reboot

## Method B: ksud CLI
adb push flashgps_gps_optimize-v1.0.zip /sdcard/
adb shell su -c "ksud module install /sdcard/flashgps_gps_optimize-v1.0.zip"
adb reboot

## Verify After Reboot
adb shell su -c "head -5 /vendor/etc/gps.conf"
Expected: SUPL_HOST=supl.google.com, INTERMEDIATE_POS=1

## Swap from Old Module
adb shell su -c "ksud module remove analisa_gps_optimize"
adb shell su -c "ksud module install /sdcard/flashgps_gps_optimize-v1.0.zip"
adb reboot

## Restore
KernelSU Manager -> Modules -> flashgps_gps_optimize -> Remove -> Reboot

# MANUAL - FlashGPS GPS Optimize

## 1. Ringkasan
KernelSU module untuk optimasi /vendor/etc/gps.conf untuk Qualcomm (veux / SD695). Overlay filesystem - file asli di /vendor tidak diubah.

## 2. Arsitektur
- KernelSU extract zip ke /data/adb/modules/flashgps_gps_optimize/
- Reboot -> post-fs-data mount overlay /vendor/etc/gps.conf
- GPS HAL baca config saat startup

## 3. Yang Dioptimasi (11 titik)
- NTP_SERVER: id.pool.ntp.org + 5 fallback
- XTRA_SERVER_1..3: added 3 servers
- INTERMEDIATE_POS: 1 (was 0)
- ACCURACY_THRES: 50m (was 5000m default)
- SUPL_VER: 0x20000 (was 0x10000)
- SUPL_MODE: 0x3 (was not set)
- SUPL_HOST/PORT: supl.google.com:7276
- MO_SUPL_HOST/PORT: same
- CAPABILITIES: 0x37 (was 0x17)
- LPP_PROFILE: 3 (was 2)
- A_GLONASS_POS_PROTOCOL_SELECT: 0x4 (was 0)

## 4. Verifikasi
adb shell su -c "head -5 /vendor/etc/gps.conf"
adb shell su -c "cat /vendor/etc/gps.conf" | grep SUPL_HOST
adb shell "dumpsys location | grep 'last location' | grep gps"
Expected: hAcc=4-10m

## 5. Troubleshooting
Lihat docs/TROUBLESHOOTING.md

## 6. Status
Version: v1.0 | Device: veux (SD695) | Kernel: 5.4.302 | Root: KernelSU | Tested: hAcc=4.5m

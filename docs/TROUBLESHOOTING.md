# Troubleshooting

## Common Issues

| Gejala | Penyebab | Solusi |
|---|---|---|
| Module tidak muncul | Zip salah struktur | Re-zip: cd project, zip -r ../out.zip module.prop system/ |
| gps.conf masih original | Overlay tidak aktif | Cek disable file, hapus, reboot |
| GPS lock lambat | A_GLONASS_POS_PROTOCOL_SELECT=0x4 tidak didukung | Ganti ke 0x2, rebuild, reinstall |
| GPS tidak lock | Config rusak | Restore dari /sdcard backup |
| Battery drain | XTRA download awal | Tunggu 1-2 jam |
| ksud not found | CLI tidak di PATH | Pakai KernelSU Manager app |

## Verify

adb shell su -c "ls /data/adb/modules/flashgps_gps_optimize/"
adb shell su -c "mount | grep gps.conf"
adb shell su -c "head -5 /vendor/etc/gps.conf"

## Restore

KernelSU Manager -> Modules -> flashgps_gps_optimize -> Remove -> Reboot

CLI:
adb shell su -c "ksud module remove flashgps_gps_optimize"
adb reboot

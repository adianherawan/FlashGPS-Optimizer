# FlashGPS GPS Optimize

KernelSU module untuk optimasi `/vendor/etc/gps.conf` di perangkat Qualcomm (veux / SD695 / Redmi Note 11 Pro 5G, POCO X4 Pro 5G).

## Untuk siapa

Pengguna Grab Driver (atau aplikasi lain yang bergantung GPS) yang ingin:
- Cold start GPS lebih cepat (5-15 detik, vs default 30-60 detik)
- Akurasi lebih tinggi (5-10m vs default 15-30m)
- Multi-constellation aktif (GPS + GLONASS + BeiDou + Galileo)
- SUPL 2.0 + XTRA ephemeris server

## Install Cepat

1. Install via **KernelSU Manager** - pilih zip ini
2. **Reboot**
3. Verify: `ls /data/adb/modules/flashgps_gps_optimize/` - folder ada

Detail lengkap: [INSTALL.md](INSTALL.md)

## Download

[flashgps_gps_optimize-v1.0.zip](https://github.com/adianherawan/FlashGPS-Optimizer/releases/download/v1.0/flashgps_gps_optimize-v1.0.zip)


## File Struktur

| Path | Deskripsi |
|---|---|
| `module.prop` | KernelSU metadata |
| `system/vendor/etc/gps.conf` | Config GPS optimized |
| `build.sh` | Script zip builder |
| `INSTALL.md` | Step-by-step install |
| `MANUAL.md` | Arsitektur, flow, troubleshooting |
| `CHANGELOG.md` | History versi |
| `docs/DIFF.md` | Perubahan vs original |
| `docs/TROUBLESHOOTING.md` | Gejala -> solusi |

## Yang Dioptimasi

| Setting | Original | Optimized |
|---|---|---|
| `NTP_SERVER` | `time.xtracloud.net` | `id.pool.ntp.org` + 5 fallback |
| `XTRA_SERVER_1..3` | tidak ada | 3 server |
| `INTERMEDIATE_POS` | 0 | 1 |
| `ACCURACY_THRES` | default 5000m | 50m |
| `SUPL_VER` | 0x10000 (1.0) | 0x20000 (2.0) |
| `SUPL_MODE` | tidak set | 0x3 (MSA+MSB) |
| `SUPL_HOST/PORT` | tidak ada | supl.google.com:7276 |
| `CAPABILITIES` | 0x17 | 0x37 (+ MO_SESSION) |
| `LPP_PROFILE` | 2 (Control Plane) | 3 (User+Control) |
| `A_GLONASS_POS_PROTOCOL_SELECT` | 0 (disabled) | 0x4 (LPP User Plane) |

## License

MIT - lihat [LICENSE](LICENSE).

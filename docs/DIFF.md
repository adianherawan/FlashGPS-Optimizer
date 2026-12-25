# DIFF - Original vs Optimized

| # | Setting | Original | Optimized |
|---|---|---|---|
| 1 | NTP_SERVER | time.xtracloud.net | id.pool.ntp.org + 5 fallback |
| 2 | XTRA_SERVER | not set | 3 servers |
| 3 | INTERMEDIATE_POS | 0 | 1 |
| 4 | ACCURACY_THRES | 5000m | 50m |
| 5 | SUPL_VER | 0x10000 | 0x20000 |
| 6 | SUPL_MODE | not set | 0x3 |
| 7 | SUPL_HOST | not set | supl.google.com |
| 8 | SUPL_PORT | not set | 7276 |
| 9 | MO_SUPL_HOST | not set | supl.google.com |
| 10 | MO_SUPL_PORT | not set | 7276 |
| 11 | CAPABILITIES | 0x17 | 0x37 |
| 12 | LPP_PROFILE | 2 | 3 |
| 13 | A_GLONASS_POS_PROTOCOL_SELECT | 0 | 0x4 |

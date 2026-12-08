# Benchmarks
`zig build bench -Doptimize=ReleaseFast` compares texzel with:

| Library | Decodes | Encodes |
|---|---|---|
| [bcdec](https://github.com/iOrange/bcdec) | BC1 to BC7 | |
| [etcdec](https://github.com/iOrange/etcdec) | ETC1, ETC2, EAC | |
| [stb_dxt](https://github.com/nothings/stb) | | BC1, BC3, BC4, BC5 |
| [bc7enc](https://github.com/richgel999/bc7enc) (rgbcx, bc7decomp) | BC1, BC3, BC4, BC5, BC7 | BC1, BC3, BC4, BC5, BC7 |
| [etcpak](https://github.com/wolfpld/etcpak) | BC3, BC4, BC7, ETC1, ETC2, EAC | BC1, BC3, BC4, BC5, BC7, ETC1, ETC2, EAC |
| [astcenc](https://github.com/ARM-software/astc-encoder) | ASTC | |

Times are per image, single threaded, into a reused output. Encoders are scored by decoding with bcdec or etcdec, not texzel.

Arguments filter rows, `--min-ms` sets each measurement's length (default 300), `--threaded` gives texzel's encoders every core, and `--markdown` prints the tables below:
```
zig build bench -Doptimize=ReleaseFast -- etc2 "decode bc7" --min-ms=100
```

The libraries are only fetched for the bench. etcpak's BC1 and BC5 decoders aren't timed, as they skip rows.

These results are from an Intel Core i9-14900K, pinned to one performance core.

## Decoding

Decoders must give the same pixels, so only speed counts. The fastest time in each row is bold.

| Decode | Image | texzel | Against | Output |
|---|---|---|---|---|
| BC1 | ziggy | **0.074 ms** | bcdec: 0.088 ms, texzel 1.19x faster<br>rgbcx: 0.198 ms, texzel 2.68x faster | within 1 |
| BC1 | zero | **0.075 ms** | bcdec: 0.088 ms, texzel 1.17x faster<br>rgbcx: 0.162 ms, texzel 2.16x faster | within 1 |
| BC1 | ziggy, with alpha | **0.074 ms** | bcdec: 0.086 ms, texzel 1.17x faster<br>rgbcx: 0.153 ms, texzel 2.07x faster | within 1 |
| BC2 | ziggy | 0.184 ms | bcdec: **0.153 ms**, texzel 1.20x slower | within 1 |
| BC2 | alpha_gradient | 0.317 ms | bcdec: **0.268 ms**, texzel 1.18x slower | within 1 |
| BC3 | ziggy | 0.224 ms | bcdec: 0.166 ms, texzel 1.35x slower<br>rgbcx: 0.265 ms, texzel 1.18x faster<br>etcpak: **0.118 ms**, texzel 1.90x slower | within 1 |
| BC3 | alpha_gradient | 0.389 ms | bcdec: 0.297 ms, texzel 1.31x slower<br>rgbcx: 0.475 ms, texzel 1.22x faster<br>etcpak: **0.223 ms**, texzel 1.74x slower | within 1 |
| BC4 | ziggy | 0.106 ms | bcdec: 0.075 ms, texzel 1.41x slower<br>rgbcx: 0.103 ms, about the same<br>etcpak: **0.058 ms**, texzel 1.83x slower | identical |
| BC5 | ziggy | 0.168 ms | bcdec: **0.148 ms**, texzel 1.14x slower<br>rgbcx: 0.163 ms, about the same | identical |
| BC6 | night, unsigned | 2.25 ms | bcdec: **1.86 ms**, texzel 1.21x slower | identical |
| BC6 | night, signed | 3.05 ms | bcdec: **2.39 ms**, texzel 1.28x slower | identical |
| BC7 | ziggy | 0.943 ms | bcdec: 0.973 ms, about the same<br>bc7decomp: **0.832 ms**, texzel 1.13x slower<br>etcpak: 0.973 ms, about the same | identical |
| BC7 | alpha_gradient | **1.71 ms** | bcdec: 1.83 ms, texzel 1.07x faster<br>bc7decomp: 2.12 ms, texzel 1.24x faster<br>etcpak: 1.85 ms, texzel 1.08x faster | identical |
| ETC1 | ziggy | 0.667 ms | etcdec: 0.482 ms, texzel 1.38x slower<br>etcpak: **0.433 ms**, texzel 1.54x slower | identical |
| ETC1 | night | 1.35 ms | etcdec: 0.957 ms, texzel 1.41x slower<br>etcpak: **0.693 ms**, texzel 1.95x slower | identical |
| ETC2 RGB | ziggy | 0.714 ms | etcdec: 0.461 ms, texzel 1.55x slower<br>etcpak: **0.408 ms**, texzel 1.75x slower | identical |
| ETC2 RGB | night | 1.36 ms | etcdec: 0.912 ms, texzel 1.49x slower<br>etcpak: **0.653 ms**, texzel 2.09x slower | identical |
| ETC2 RGBA1 | ziggy | 0.506 ms | etcdec: **0.270 ms**, texzel 1.87x slower | identical |
| ETC2 RGBA8 | ziggy | 0.811 ms | etcdec: 0.591 ms, texzel 1.37x slower<br>etcpak: **0.507 ms**, texzel 1.60x slower | identical |
| ETC2 RGBA8 | alpha_gradient | 0.766 ms | etcdec: 0.720 ms, texzel 1.06x slower<br>etcpak: **0.494 ms**, texzel 1.55x slower | identical |
| EAC R11 | ziggy | **0.131 ms** | etcdec: 0.136 ms, about the same<br>etcpak: 0.229 ms, texzel 1.74x faster | within 1 |
| EAC RG11 | ziggy | **0.206 ms** | etcdec: 0.270 ms, texzel 1.31x faster<br>etcpak: 0.451 ms, texzel 2.19x faster | within 1 |
| ASTC 4x4 | ziggy | **0.231 ms** | astcenc: 0.770 ms, texzel 3.34x faster | identical |
| ASTC 6x5 | ziggy | **0.297 ms** | astcenc: 0.659 ms, texzel 2.22x faster | identical |
| ASTC 8x8 | ziggy | **0.260 ms** | astcenc: 0.557 ms, texzel 2.14x faster | identical |
| ASTC 12x12 | ziggy | **0.395 ms** | astcenc: 0.616 ms, texzel 1.56x faster | identical |
| ASTC 6x6 | night | 2.78 ms | astcenc: **2.63 ms**, texzel 1.06x slower | identical |
| ASTC 5x4 | alpha_gradient | 2.64 ms | astcenc: **2.55 ms**, about the same | identical |
| ASTC 10x8 | alpha_gradient | **1.47 ms** | astcenc: 1.85 ms, texzel 1.26x faster | identical |
| ASTC HDR 4x4 | night | 5.91 ms | astcenc: **4.14 ms**, texzel 1.43x slower | identical |
| ASTC HDR 6x6 | night | 4.60 ms | astcenc: **3.11 ms**, texzel 1.48x slower | identical |
| ASTC HDR 12x12 | night | 3.58 ms | astcenc: **2.42 ms**, texzel 1.48x slower | identical |
| ASTC HDR 6x6 | alpha_gradient | 3.43 ms | astcenc: **2.50 ms**, texzel 1.37x slower | identical |

BC1 to BC3 differ by 1 as texzel widens endpoints to 8 bits before blending, bcdec after (both are in spec). EAC differs by 1 in rounding 11 bits to 16.

## Encoding

Encoders trade speed for quality. Each texzel setting is ranked on both against the other encoders, 1 being fastest or best. The last column names any encoder that's faster and at least as good.

Quality is PSNR over the channels the format stores, higher is better, with RGB and alpha apart. BC6 is RMSE of log2(1 + value), lower is better, as HDR has no peak.

| Encode | Image | texzel | Time | Quality | Speed rank | Quality rank | Faster and as good |
|---|---|---|---|---|---|---|---|
| BC1 | ziggy | default | 0.674 ms | rgb 44.63 dB  a lossless | 5 of 7 | 1 of 7 | nothing |
| BC1 | night | default | 7.01 ms | rgb 39.74 dB  a lossless | 5 of 7 | 4 of 7 | stb_dxt highqual |
| BC2 | ziggy | default | 1.34 ms | rgb 49.56 dB  a lossless | 1 of 1 | 1 of 1 | nothing to compare |
| BC2 | alpha_gradient | default | 5.75 ms | rgb 48.77 dB  a 34.35 dB | 1 of 1 | 1 of 1 | nothing to compare |
| BC3 | ziggy | default | 1.95 ms | rgb 49.56 dB  a lossless | 5 of 7 | 3 of 7 | nothing |
| BC3 | alpha_gradient | default | 6.83 ms | rgb 48.77 dB  a lossless | 5 of 7 | 6 of 7 | stb_dxt, stb_dxt highqual, rgbcx level 0 |
| BC4 | ziggy | default | 0.675 ms | 57.77 dB | 4 of 4 | 1 of 4 | nothing |
| BC5 | ziggy | default | 1.30 ms | 60.43 dB | 4 of 4 | 1 of 4 | nothing |
| BC6 | night | fast | 265 ms | RMSE 0.00452 | 1 of 1 | 1 of 1 | nothing to compare |
| BC6 | night | basic | 382 ms | RMSE 0.00442 | 1 of 1 | 1 of 1 | nothing to compare |
| BC6 | night | slow | 2039 ms | RMSE 0.00437 | 1 of 1 | 1 of 1 | nothing to compare |
| BC7 | night | opaque_fast | 703 ms | rgb 47.03 dB  a 57.22 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | night | opaque_basic | 1445 ms | rgb 47.09 dB  a 57.66 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | night | opaque_slow | 4212 ms | rgb 47.18 dB  a 58.88 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | ziggy | alpha_fast | 560 ms | rgb 65.06 dB  a 77.21 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | ziggy | alpha_basic | 1030 ms | rgb 66.38 dB  a 77.26 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | ziggy | alpha_slow | 2771 ms | rgb 67.25 dB  a 77.26 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | alpha_gradient | alpha_fast | 1086 ms | rgb 56.53 dB  a 61.15 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | alpha_gradient | alpha_basic | 2084 ms | rgb 58.66 dB  a 59.61 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | alpha_gradient | alpha_slow | 5994 ms | rgb 58.67 dB  a 59.62 dB | 5 of 5 | 1 of 5 | nothing |
| ETC1 | ziggy | default | 16.7 ms | 34.17 dB | 2 of 2 | 1 of 2 | nothing |
| ETC1 | night | default | 33.4 ms | 38.96 dB | 2 of 2 | 1 of 2 | nothing |
| ETC2 RGB | ziggy | default | 19.1 ms | 47.47 dB | 3 of 3 | 1 of 3 | nothing |
| ETC2 RGB | night | default | 62.2 ms | 39.36 dB | 3 of 3 | 1 of 3 | nothing |
| ETC2 RGBA1 | ziggy | default | 12.7 ms | rgb 41.80 dB  a lossless | 1 of 1 | 1 of 1 | nothing to compare |
| ETC2 RGBA8 | ziggy | default | 19.4 ms | rgb 47.47 dB  a lossless | 3 of 3 | 1 of 3 | nothing |
| ETC2 RGBA8 | alpha_gradient | default | 64.9 ms | rgb 48.28 dB  a lossless | 3 of 3 | 1 of 3 | nothing |
| EAC R11 | ziggy | default | 3.98 ms | 55.98 dB | 2 of 2 | 1 of 2 | nothing |
| EAC RG11 | ziggy | default | 7.30 ms | 58.65 dB | 2 of 2 | 1 of 2 | nothing |

BC2, BC6 and ETC2 RGBA1 have nothing to compare against yet. BC1 quality skips transparent texels, as only texzel uses BC1's transparent mode.

### Every encoder

Fastest first. The fastest and best of each group are bold, and texzel is in italics.

| Encode | Image | Encoder | Time | Quality |
|---|---|---|---|---|
| BC1 | ziggy | etcpak | **0.024 ms** | rgb 27.79 dB  a 1.37 dB |
| | | stb_dxt | 0.335 ms | rgb 44.22 dB  a 1.37 dB |
| | | stb_dxt highqual | 0.335 ms | rgb 44.22 dB  a 1.37 dB |
| | | rgbcx level 0 | 0.373 ms | rgb 44.22 dB  a 1.37 dB |
| | | *texzel* | 0.674 ms | **rgb 44.63 dB  a lossless** |
| | | rgbcx level 10 | 3.09 ms | rgb 44.37 dB  a 1.37 dB |
| | | rgbcx level 18 | 16.3 ms | rgb 44.37 dB  a 1.37 dB |
| BC1 | night | etcpak | **0.113 ms** | rgb 37.45 dB  a lossless |
| | | rgbcx level 0 | 3.77 ms | rgb 39.73 dB  a lossless |
| | | stb_dxt | 5.56 ms | rgb 39.66 dB  a lossless |
| | | stb_dxt highqual | 6.18 ms | rgb 39.79 dB  a lossless |
| | | *texzel* | 7.01 ms | rgb 39.74 dB  a lossless |
| | | rgbcx level 10 | 86.4 ms | rgb 40.27 dB  a lossless |
| | | rgbcx level 18 | 512 ms | **rgb 40.39 dB  a lossless** |
| BC2 | ziggy | *texzel* | 1.34 ms | rgb 49.56 dB  a lossless |
| BC2 | alpha_gradient | *texzel* | 5.75 ms | rgb 48.77 dB  a 34.35 dB |
| BC3 | ziggy | etcpak | **0.057 ms** | rgb 39.11 dB  a lossless |
| | | rgbcx level 0 | 0.484 ms | rgb 49.52 dB  a lossless |
| | | stb_dxt | 0.903 ms | rgb 49.52 dB  a lossless |
| | | stb_dxt highqual | 0.907 ms | rgb 49.52 dB  a lossless |
| | | *texzel* | 1.95 ms | rgb 49.56 dB  a lossless |
| | | rgbcx level 10 | 2.16 ms | rgb 49.84 dB  a lossless |
| | | rgbcx level 18 | 13.4 ms | **rgb 49.85 dB  a lossless** |
| BC3 | alpha_gradient | etcpak | **0.293 ms** | rgb 43.27 dB  a 47.59 dB |
| | | rgbcx level 0 | 3.56 ms | rgb 49.56 dB  a lossless |
| | | stb_dxt | 4.07 ms | rgb 48.90 dB  a lossless |
| | | stb_dxt highqual | 4.10 ms | rgb 48.90 dB  a lossless |
| | | *texzel* | 6.83 ms | rgb 48.77 dB  a lossless |
| | | rgbcx level 10 | 40.6 ms | rgb 50.21 dB  a lossless |
| | | rgbcx level 18 | 268 ms | **rgb 50.27 dB  a lossless** |
| BC4 | ziggy | etcpak | **0.029 ms** | 50.84 dB |
| | | rgbcx | 0.164 ms | 56.57 dB |
| | | stb_dxt | 0.562 ms | 56.57 dB |
| | | *texzel* | 0.675 ms | **57.77 dB** |
| BC5 | ziggy | etcpak | **0.049 ms** | 52.21 dB |
| | | rgbcx | 0.302 ms | 59.32 dB |
| | | stb_dxt | 1.08 ms | 59.32 dB |
| | | *texzel* | 1.30 ms | **60.43 dB** |
| BC6 | night | *texzel fast* | **265 ms** | RMSE 0.00452 |
| | | *texzel basic* | 382 ms | RMSE 0.00442 |
| | | *texzel slow* | 2039 ms | **RMSE 0.00437** |
| BC7 | night | etcpak | **86.5 ms** | rgb 45.31 dB  a 52.17 dB |
| | | bc7enc uber 0 | 195 ms | rgb 45.29 dB  a 52.16 dB |
| | | bc7enc uber 2 | 483 ms | rgb 45.38 dB  a 52.45 dB |
| | | bc7enc uber 4 | 669 ms | rgb 45.42 dB  a 52.51 dB |
| | | *texzel opaque_fast* | 703 ms | rgb 47.03 dB  a 57.22 dB |
| | | *texzel opaque_basic* | 1445 ms | rgb 47.09 dB  a 57.66 dB |
| | | *texzel opaque_slow* | 4212 ms | **rgb 47.18 dB  a 58.88 dB** |
| BC7 | ziggy | etcpak | **10.2 ms** | rgb 62.37 dB  a 63.73 dB |
| | | bc7enc uber 0 | 19.7 ms | rgb 62.49 dB  a 63.62 dB |
| | | bc7enc uber 2 | 69.3 ms | rgb 64.06 dB  a 62.89 dB |
| | | bc7enc uber 4 | 90.6 ms | rgb 64.94 dB  a 62.98 dB |
| | | *texzel alpha_fast* | 560 ms | rgb 65.06 dB  a 77.21 dB |
| | | *texzel alpha_basic* | 1030 ms | rgb 66.38 dB  a 77.26 dB |
| | | *texzel alpha_slow* | 2771 ms | **rgb 67.25 dB  a 77.26 dB** |
| BC7 | alpha_gradient | etcpak | **70.2 ms** | rgb 54.82 dB  a 56.58 dB |
| | | bc7enc uber 0 | 116 ms | rgb 54.78 dB  a 56.49 dB |
| | | bc7enc uber 2 | 358 ms | rgb 55.33 dB  a 56.78 dB |
| | | bc7enc uber 4 | 516 ms | rgb 55.23 dB  a 56.25 dB |
| | | *texzel alpha_fast* | 1086 ms | rgb 56.53 dB  a 61.15 dB |
| | | *texzel alpha_basic* | 2084 ms | rgb 58.66 dB  a 59.61 dB |
| | | *texzel alpha_slow* | 5994 ms | **rgb 58.67 dB  a 59.62 dB** |
| ETC1 | ziggy | etcpak | **0.172 ms** | 31.87 dB |
| | | *texzel* | 16.7 ms | **34.17 dB** |
| ETC1 | night | etcpak | **1.51 ms** | 37.80 dB |
| | | *texzel* | 33.4 ms | **38.96 dB** |
| ETC2 RGB | ziggy | etcpak no heuristics | **0.219 ms** | 31.87 dB |
| | | etcpak | 0.275 ms | 37.24 dB |
| | | *texzel* | 19.1 ms | **47.47 dB** |
| ETC2 RGB | night | etcpak | **1.81 ms** | 38.04 dB |
| | | etcpak no heuristics | 2.32 ms | 37.86 dB |
| | | *texzel* | 62.2 ms | **39.36 dB** |
| ETC2 RGBA1 | ziggy | *texzel* | 12.7 ms | rgb 41.80 dB  a lossless |
| ETC2 RGBA8 | ziggy | etcpak no heuristics | **0.235 ms** | rgb 31.87 dB  a 60.50 dB |
| | | etcpak | 0.280 ms | rgb 37.24 dB  a 60.50 dB |
| | | *texzel* | 19.4 ms | **rgb 47.47 dB  a lossless** |
| ETC2 RGBA8 | alpha_gradient | etcpak | **1.70 ms** | rgb 45.60 dB  a lossless |
| | | etcpak no heuristics | 2.90 ms | rgb 45.69 dB  a lossless |
| | | *texzel* | 64.9 ms | **rgb 48.28 dB  a lossless** |
| EAC R11 | ziggy | etcpak | **0.700 ms** | 48.44 dB |
| | | *texzel* | 3.98 ms | **55.98 dB** |
| EAC RG11 | ziggy | etcpak | **1.39 ms** | 50.64 dB |
| | | *texzel* | 7.30 ms | **58.65 dB** |

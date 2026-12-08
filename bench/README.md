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

Arguments filter rows, `--min-ms` sets each measurement's length (default 300), `--threaded` gives texzel every core, `--threads` times only the table at the end, and `--markdown` prints the tables below:
```
zig build bench -Doptimize=ReleaseFast -- etc2 "decode bc7" --min-ms=100
```

The libraries are only fetched for the bench. etcpak's BC1 and BC5 decoders aren't timed, as they skip rows.

These results are from an Intel Core i9-14900K, pinned to one performance core.

## Decoding

Decoders must give the same pixels, so only speed counts. The fastest time in each row is bold.

| Decode | Image | texzel | Against | Output |
|---|---|---|---|---|
| BC1 | ziggy | **0.073 ms** | bcdec: 0.088 ms, texzel 1.20x faster<br>rgbcx: 0.198 ms, texzel 2.70x faster | within 1 |
| BC1 | zero | **0.075 ms** | bcdec: 0.088 ms, texzel 1.18x faster<br>rgbcx: 0.171 ms, texzel 2.29x faster | within 1 |
| BC1 | ziggy, with alpha | **0.071 ms** | bcdec: 0.088 ms, texzel 1.23x faster<br>rgbcx: 0.156 ms, texzel 2.19x faster | within 1 |
| BC2 | ziggy | 0.174 ms | bcdec: **0.153 ms**, texzel 1.14x slower | within 1 |
| BC2 | alpha_gradient | 0.320 ms | bcdec: **0.264 ms**, texzel 1.21x slower | within 1 |
| BC3 | ziggy | 0.226 ms | bcdec: 0.165 ms, texzel 1.36x slower<br>rgbcx: 0.265 ms, texzel 1.17x faster<br>etcpak: **0.116 ms**, texzel 1.94x slower | within 1 |
| BC3 | alpha_gradient | 0.405 ms | bcdec: 0.296 ms, texzel 1.37x slower<br>rgbcx: 0.464 ms, texzel 1.15x faster<br>etcpak: **0.227 ms**, texzel 1.79x slower | within 1 |
| BC4 | ziggy | 0.106 ms | bcdec: 0.072 ms, texzel 1.47x slower<br>rgbcx: 0.105 ms, about the same<br>etcpak: **0.059 ms**, texzel 1.80x slower | identical |
| BC5 | ziggy | 0.170 ms | bcdec: **0.145 ms**, texzel 1.17x slower<br>rgbcx: 0.166 ms, about the same | identical |
| BC6 | night, unsigned | 2.24 ms | bcdec: **1.82 ms**, texzel 1.23x slower | identical |
| BC6 | night, signed | 3.09 ms | bcdec: **2.39 ms**, texzel 1.29x slower | identical |
| BC7 | ziggy | 0.925 ms | bcdec: 0.989 ms, texzel 1.07x faster<br>bc7decomp: **0.835 ms**, texzel 1.11x slower<br>etcpak: 0.971 ms, texzel 1.05x faster | identical |
| BC7 | alpha_gradient | **1.71 ms** | bcdec: 1.82 ms, texzel 1.06x faster<br>bc7decomp: 2.10 ms, texzel 1.22x faster<br>etcpak: 1.81 ms, texzel 1.06x faster | identical |
| ETC1 | ziggy | 0.679 ms | etcdec: 0.482 ms, texzel 1.41x slower<br>etcpak: **0.424 ms**, texzel 1.60x slower | identical |
| ETC1 | night | 1.37 ms | etcdec: 0.963 ms, texzel 1.43x slower<br>etcpak: **0.691 ms**, texzel 1.99x slower | identical |
| ETC2 RGB | ziggy | 0.712 ms | etcdec: 0.460 ms, texzel 1.55x slower<br>etcpak: **0.407 ms**, texzel 1.75x slower | identical |
| ETC2 RGB | night | 1.34 ms | etcdec: 0.932 ms, texzel 1.43x slower<br>etcpak: **0.657 ms**, texzel 2.03x slower | identical |
| ETC2 RGBA1 | ziggy | 0.494 ms | etcdec: **0.275 ms**, texzel 1.80x slower | identical |
| ETC2 RGBA8 | ziggy | 0.896 ms | etcdec: 0.586 ms, texzel 1.53x slower<br>etcpak: **0.507 ms**, texzel 1.77x slower | identical |
| ETC2 RGBA8 | alpha_gradient | 0.760 ms | etcdec: 0.717 ms, texzel 1.06x slower<br>etcpak: **0.486 ms**, texzel 1.57x slower | identical |
| EAC R11 | ziggy | **0.134 ms** | etcdec: 0.135 ms, about the same<br>etcpak: 0.224 ms, texzel 1.68x faster | within 1 |
| EAC RG11 | ziggy | **0.154 ms** | etcdec: 0.272 ms, texzel 1.77x faster<br>etcpak: 0.448 ms, texzel 2.91x faster | within 1 |
| ASTC 4x4 | ziggy | **0.230 ms** | astcenc: 0.769 ms, texzel 3.35x faster | identical |
| ASTC 6x5 | ziggy | **0.302 ms** | astcenc: 0.649 ms, texzel 2.15x faster | identical |
| ASTC 8x8 | ziggy | **0.266 ms** | astcenc: 0.557 ms, texzel 2.09x faster | identical |
| ASTC 12x12 | ziggy | **0.363 ms** | astcenc: 0.627 ms, texzel 1.73x faster | identical |
| ASTC 6x6 | night | 2.80 ms | astcenc: **2.62 ms**, texzel 1.07x slower | identical |
| ASTC 5x4 | alpha_gradient | 2.62 ms | astcenc: **2.53 ms**, about the same | identical |
| ASTC 10x8 | alpha_gradient | **1.45 ms** | astcenc: 1.85 ms, texzel 1.28x faster | identical |
| ASTC HDR 4x4 | night | 5.93 ms | astcenc: **4.13 ms**, texzel 1.43x slower | identical |
| ASTC HDR 6x6 | night | 4.60 ms | astcenc: **3.16 ms**, texzel 1.45x slower | identical |
| ASTC HDR 12x12 | night | 3.55 ms | astcenc: **2.42 ms**, texzel 1.47x slower | identical |
| ASTC HDR 6x6 | alpha_gradient | 3.58 ms | astcenc: **2.49 ms**, texzel 1.44x slower | identical |

BC1 to BC3 differ by 1 as texzel widens endpoints to 8 bits before blending, bcdec after (both are in spec). EAC differs by 1 in rounding 11 bits to 16.

## Encoding

Encoders trade speed for quality. Each texzel setting is ranked on both against the other encoders, 1 being fastest or best. The last column names any encoder that's faster and at least as good.

Quality is PSNR over the channels the format stores, higher is better, with RGB and alpha apart. BC6 is RMSE of log2(1 + value), lower is better, as HDR has no peak.

| Encode | Image | texzel | Time | Quality | Speed rank | Quality rank | Faster and as good |
|---|---|---|---|---|---|---|---|
| BC1 | ziggy | default | 0.664 ms | rgb 44.63 dB  a lossless | 5 of 7 | 1 of 7 | nothing |
| BC1 | night | default | 7.02 ms | rgb 39.74 dB  a lossless | 5 of 7 | 4 of 7 | stb_dxt highqual |
| BC2 | ziggy | default | 1.34 ms | rgb 49.56 dB  a lossless | 1 of 1 | 1 of 1 | nothing to compare |
| BC2 | alpha_gradient | default | 5.75 ms | rgb 48.77 dB  a 34.35 dB | 1 of 1 | 1 of 1 | nothing to compare |
| BC3 | ziggy | default | 1.94 ms | rgb 49.56 dB  a lossless | 5 of 7 | 3 of 7 | nothing |
| BC3 | alpha_gradient | default | 6.83 ms | rgb 48.77 dB  a lossless | 5 of 7 | 6 of 7 | stb_dxt, stb_dxt highqual, rgbcx level 0 |
| BC4 | ziggy | default | 0.679 ms | 57.77 dB | 4 of 4 | 1 of 4 | nothing |
| BC5 | ziggy | default | 1.31 ms | 60.43 dB | 4 of 4 | 1 of 4 | nothing |
| BC6 | night | fast | 265 ms | RMSE 0.00452 | 1 of 1 | 1 of 1 | nothing to compare |
| BC6 | night | basic | 380 ms | RMSE 0.00442 | 1 of 1 | 1 of 1 | nothing to compare |
| BC6 | night | slow | 1999 ms | RMSE 0.00437 | 1 of 1 | 1 of 1 | nothing to compare |
| BC7 | night | opaque_fast | 705 ms | rgb 47.03 dB  a 57.22 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | night | opaque_basic | 1451 ms | rgb 47.09 dB  a 57.66 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | night | opaque_slow | 4222 ms | rgb 47.18 dB  a 58.88 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | ziggy | alpha_fast | 569 ms | rgb 65.06 dB  a 77.21 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | ziggy | alpha_basic | 1059 ms | rgb 66.38 dB  a 77.26 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | ziggy | alpha_slow | 2873 ms | rgb 67.25 dB  a 77.26 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | alpha_gradient | alpha_fast | 1113 ms | rgb 56.53 dB  a 61.15 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | alpha_gradient | alpha_basic | 2142 ms | rgb 58.66 dB  a 59.61 dB | 5 of 5 | 1 of 5 | nothing |
| BC7 | alpha_gradient | alpha_slow | 6100 ms | rgb 58.67 dB  a 59.62 dB | 5 of 5 | 1 of 5 | nothing |
| ETC1 | ziggy | default | 17.0 ms | 34.17 dB | 2 of 2 | 1 of 2 | nothing |
| ETC1 | night | default | 33.3 ms | 38.96 dB | 2 of 2 | 1 of 2 | nothing |
| ETC2 RGB | ziggy | default | 18.7 ms | 47.47 dB | 3 of 3 | 1 of 3 | nothing |
| ETC2 RGB | night | default | 61.7 ms | 39.36 dB | 3 of 3 | 1 of 3 | nothing |
| ETC2 RGBA1 | ziggy | default | 12.7 ms | rgb 41.80 dB  a lossless | 1 of 1 | 1 of 1 | nothing to compare |
| ETC2 RGBA8 | ziggy | default | 18.9 ms | rgb 47.47 dB  a lossless | 3 of 3 | 1 of 3 | nothing |
| ETC2 RGBA8 | alpha_gradient | default | 63.0 ms | rgb 48.28 dB  a lossless | 3 of 3 | 1 of 3 | nothing |
| EAC R11 | ziggy | default | 3.91 ms | 55.98 dB | 2 of 2 | 1 of 2 | nothing |
| EAC RG11 | ziggy | default | 7.28 ms | 58.65 dB | 2 of 2 | 1 of 2 | nothing |

BC2, BC6 and ETC2 RGBA1 have nothing to compare against yet. BC1 quality skips transparent texels, as only texzel uses BC1's transparent mode.

### Every encoder

Fastest first. The fastest and best of each group are bold, and texzel is in italics.

| Encode | Image | Encoder | Time | Quality |
|---|---|---|---|---|
| BC1 | ziggy | etcpak | **0.024 ms** | rgb 27.79 dB  a 1.37 dB |
| | | stb_dxt highqual | 0.334 ms | rgb 44.22 dB  a 1.37 dB |
| | | stb_dxt | 0.349 ms | rgb 44.22 dB  a 1.37 dB |
| | | rgbcx level 0 | 0.374 ms | rgb 44.22 dB  a 1.37 dB |
| | | *texzel* | 0.664 ms | **rgb 44.63 dB  a lossless** |
| | | rgbcx level 10 | 3.10 ms | rgb 44.37 dB  a 1.37 dB |
| | | rgbcx level 18 | 16.4 ms | rgb 44.37 dB  a 1.37 dB |
| BC1 | night | etcpak | **0.115 ms** | rgb 37.45 dB  a lossless |
| | | rgbcx level 0 | 3.69 ms | rgb 39.73 dB  a lossless |
| | | stb_dxt | 5.54 ms | rgb 39.66 dB  a lossless |
| | | stb_dxt highqual | 6.15 ms | rgb 39.79 dB  a lossless |
| | | *texzel* | 7.02 ms | rgb 39.74 dB  a lossless |
| | | rgbcx level 10 | 87.8 ms | rgb 40.27 dB  a lossless |
| | | rgbcx level 18 | 504 ms | **rgb 40.39 dB  a lossless** |
| BC2 | ziggy | *texzel* | 1.34 ms | rgb 49.56 dB  a lossless |
| BC2 | alpha_gradient | *texzel* | 5.75 ms | rgb 48.77 dB  a 34.35 dB |
| BC3 | ziggy | etcpak | **0.056 ms** | rgb 39.11 dB  a lossless |
| | | rgbcx level 0 | 0.484 ms | rgb 49.52 dB  a lossless |
| | | stb_dxt highqual | 0.901 ms | rgb 49.52 dB  a lossless |
| | | stb_dxt | 0.907 ms | rgb 49.52 dB  a lossless |
| | | *texzel* | 1.94 ms | rgb 49.56 dB  a lossless |
| | | rgbcx level 10 | 2.17 ms | rgb 49.84 dB  a lossless |
| | | rgbcx level 18 | 13.4 ms | **rgb 49.85 dB  a lossless** |
| BC3 | alpha_gradient | etcpak | **0.291 ms** | rgb 43.27 dB  a 47.59 dB |
| | | rgbcx level 0 | 3.66 ms | rgb 49.56 dB  a lossless |
| | | stb_dxt | 4.07 ms | rgb 48.90 dB  a lossless |
| | | stb_dxt highqual | 4.10 ms | rgb 48.90 dB  a lossless |
| | | *texzel* | 6.83 ms | rgb 48.77 dB  a lossless |
| | | rgbcx level 10 | 40.8 ms | rgb 50.21 dB  a lossless |
| | | rgbcx level 18 | 267 ms | **rgb 50.27 dB  a lossless** |
| BC4 | ziggy | etcpak | **0.029 ms** | 50.84 dB |
| | | rgbcx | 0.165 ms | 56.57 dB |
| | | stb_dxt | 0.562 ms | 56.57 dB |
| | | *texzel* | 0.679 ms | **57.77 dB** |
| BC5 | ziggy | etcpak | **0.046 ms** | 52.21 dB |
| | | rgbcx | 0.301 ms | 59.32 dB |
| | | stb_dxt | 1.08 ms | 59.32 dB |
| | | *texzel* | 1.31 ms | **60.43 dB** |
| BC6 | night | *texzel fast* | **265 ms** | RMSE 0.00452 |
| | | *texzel basic* | 380 ms | RMSE 0.00442 |
| | | *texzel slow* | 1999 ms | **RMSE 0.00437** |
| BC7 | night | etcpak | **86.2 ms** | rgb 45.31 dB  a 52.17 dB |
| | | bc7enc uber 0 | 196 ms | rgb 45.29 dB  a 52.16 dB |
| | | bc7enc uber 2 | 484 ms | rgb 45.38 dB  a 52.45 dB |
| | | bc7enc uber 4 | 670 ms | rgb 45.42 dB  a 52.51 dB |
| | | *texzel opaque_fast* | 705 ms | rgb 47.03 dB  a 57.22 dB |
| | | *texzel opaque_basic* | 1451 ms | rgb 47.09 dB  a 57.66 dB |
| | | *texzel opaque_slow* | 4222 ms | **rgb 47.18 dB  a 58.88 dB** |
| BC7 | ziggy | etcpak | **10.2 ms** | rgb 62.37 dB  a 63.73 dB |
| | | bc7enc uber 0 | 20.0 ms | rgb 62.49 dB  a 63.62 dB |
| | | bc7enc uber 2 | 70.5 ms | rgb 64.06 dB  a 62.89 dB |
| | | bc7enc uber 4 | 91.5 ms | rgb 64.94 dB  a 62.98 dB |
| | | *texzel alpha_fast* | 569 ms | rgb 65.06 dB  a 77.21 dB |
| | | *texzel alpha_basic* | 1059 ms | rgb 66.38 dB  a 77.26 dB |
| | | *texzel alpha_slow* | 2873 ms | **rgb 67.25 dB  a 77.26 dB** |
| BC7 | alpha_gradient | etcpak | **70.2 ms** | rgb 54.82 dB  a 56.58 dB |
| | | bc7enc uber 0 | 113 ms | rgb 54.78 dB  a 56.49 dB |
| | | bc7enc uber 2 | 363 ms | rgb 55.33 dB  a 56.78 dB |
| | | bc7enc uber 4 | 510 ms | rgb 55.23 dB  a 56.25 dB |
| | | *texzel alpha_fast* | 1113 ms | rgb 56.53 dB  a 61.15 dB |
| | | *texzel alpha_basic* | 2142 ms | rgb 58.66 dB  a 59.61 dB |
| | | *texzel alpha_slow* | 6100 ms | **rgb 58.67 dB  a 59.62 dB** |
| ETC1 | ziggy | etcpak | **0.170 ms** | 31.87 dB |
| | | *texzel* | 17.0 ms | **34.17 dB** |
| ETC1 | night | etcpak | **1.53 ms** | 37.80 dB |
| | | *texzel* | 33.3 ms | **38.96 dB** |
| ETC2 RGB | ziggy | etcpak no heuristics | **0.224 ms** | 31.87 dB |
| | | etcpak | 0.268 ms | 37.24 dB |
| | | *texzel* | 18.7 ms | **47.47 dB** |
| ETC2 RGB | night | etcpak | **1.81 ms** | 38.04 dB |
| | | etcpak no heuristics | 2.36 ms | 37.86 dB |
| | | *texzel* | 61.7 ms | **39.36 dB** |
| ETC2 RGBA1 | ziggy | *texzel* | 12.7 ms | rgb 41.80 dB  a lossless |
| ETC2 RGBA8 | ziggy | etcpak no heuristics | **0.237 ms** | rgb 31.87 dB  a 60.50 dB |
| | | etcpak | 0.282 ms | rgb 37.24 dB  a 60.50 dB |
| | | *texzel* | 18.9 ms | **rgb 47.47 dB  a lossless** |
| ETC2 RGBA8 | alpha_gradient | etcpak | **1.72 ms** | rgb 45.60 dB  a lossless |
| | | etcpak no heuristics | 2.90 ms | rgb 45.69 dB  a lossless |
| | | *texzel* | 63.0 ms | **rgb 48.28 dB  a lossless** |
| EAC R11 | ziggy | etcpak | **0.711 ms** | 48.44 dB |
| | | *texzel* | 3.91 ms | **55.98 dB** |
| EAC RG11 | ziggy | etcpak | **1.37 ms** | 50.64 dB |
| | | *texzel* | 7.28 ms | **58.65 dB** |

## Threads

texzel can spread blocks over an `Io`'s threads, here the 16 threads of the i9-14900K's 8 performance cores, which both columns are pinned to. Gains grow with the image, as small ones spend more of their time handing out work. The output is the same either way.

| texzel | Size | 1 thread | Threaded | Faster |
|---|---|---|---|---|
| Decode BC1 | 256 x 256 | 0.017 ms | 0.017 ms | 1.0x |
| | 1024 x 1024 | 0.286 ms | 0.070 ms | 4.1x |
| | 4096 x 4096 | 4.90 ms | 1.29 ms | 3.8x |
| Decode BC7 | 256 x 256 | 0.226 ms | 0.063 ms | 3.6x |
| | 1024 x 1024 | 3.64 ms | 0.600 ms | 6.1x |
| | 4096 x 4096 | 58.2 ms | 7.59 ms | 7.7x |
| Decode BC6 | 256 x 256 | 0.275 ms | 0.070 ms | 3.9x |
| | 1024 x 1024 | 4.46 ms | 0.814 ms | 5.5x |
| | 4096 x 4096 | 71.2 ms | 9.68 ms | 7.4x |
| Decode ASTC 4x4 | 256 x 256 | 0.030 ms | 0.021 ms | 1.4x |
| | 1024 x 1024 | 0.926 ms | 0.174 ms | 5.3x |
| | 4096 x 4096 | 14.6 ms | 2.32 ms | 6.3x |
| Decode ASTC HDR 4x4 | 256 x 256 | 0.767 ms | 0.158 ms | 4.8x |
| | 1024 x 1024 | 12.0 ms | 1.74 ms | 6.9x |
| | 4096 x 4096 | 186 ms | 26.7 ms | 7.0x |
| Encode BC1 | 256 x 256 | 0.091 ms | 0.035 ms | 2.6x |
| | 512 x 512 | 0.655 ms | 0.124 ms | 5.3x |
| | 1024 x 1024 | 2.63 ms | 0.451 ms | 5.8x |
| | 2048 x 2048 | 10.5 ms | 1.44 ms | 7.3x |
| Encode BC6, basic | 256 x 256 | 46.3 ms | 5.53 ms | 8.4x |
| | 512 x 512 | 184 ms | 19.2 ms | 9.6x |
| | 1024 x 1024 | 745 ms | 74.5 ms | 10.0x |
| | 2048 x 2048 | 2997 ms | 303 ms | 9.9x |
| Encode BC7, alpha_fast | 256 x 256 | 136 ms | 14.7 ms | 9.3x |
| | 512 x 512 | 550 ms | 58.5 ms | 9.4x |
| | 1024 x 1024 | 2187 ms | 233 ms | 9.4x |
| | 2048 x 2048 | 8682 ms | 900 ms | 9.6x |
| Encode ETC2 RGB | 256 x 256 | 7.53 ms | 1.11 ms | 6.8x |
| | 512 x 512 | 30.3 ms | 3.58 ms | 8.4x |
| | 1024 x 1024 | 121 ms | 14.5 ms | 8.3x |
| | 2048 x 2048 | 479 ms | 57.0 ms | 8.4x |

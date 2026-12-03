# Benchmarks
`zig build bench -Doptimize=ReleaseFast` times texzel against:

| Library | Decodes | Encodes |
|---|---|---|
| [bcdec](https://github.com/iOrange/bcdec) | BC1 to BC7 | |
| [etcdec](https://github.com/iOrange/etcdec) | ETC1, ETC2, EAC | |
| [stb_dxt](https://github.com/nothings/stb) | | BC1, BC3, BC4, BC5 |
| [bc7enc](https://github.com/richgel999/bc7enc) (rgbcx, bc7decomp) | BC1, BC3, BC4, BC5, BC7 | BC1, BC3, BC4, BC5, BC7 |
| [etcpak](https://github.com/wolfpld/etcpak) | BC3, BC4, BC7, ETC1, ETC2, EAC | BC1, BC3, BC4, BC5, BC7, ETC1, ETC2, EAC |
| [astcenc](https://github.com/ARM-software/astc-encoder) | ASTC | |

Encoders, texzel's included, are scored by decoding with bcdec or etcdec, so quality doesn't rely on texzel's decoder. Times are per image, single threaded, into reused buffers. Ratios are texzel's time over the other's, lower is better.

Arguments filter the rows, `--min-ms` sets each measurement's length (default 300):
```
zig build bench -Doptimize=ReleaseFast -- etc2 "decode bc7" --min-ms=100
```

The libraries are only fetched for the bench. etcpak's BC1 and BC5 decoders aren't timed, as they skip rows.

## Decoding

Ryzen 9 9950X3D, output compared with bcdec, etcdec or astcenc.

| Decode | Output | texzel vs bcdec / etcdec / astcenc |
|---|---|---|
| BC1 | within 1 | 1.05x to 1.25x |
| BC2 | within 1 | ~1.2x |
| BC3 | within 1 | 1.35x |
| BC4 | identical | ~1.45x |
| BC5 | identical | ~1.05x |
| BC6 | identical | 1.15x to 1.2x |
| BC7 | identical | 0.8x to 0.85x |
| ETC1 | identical | 1.05x to 1.2x |
| ETC2 RGB | identical | ~1.2x |
| ETC2 RGBA1 | identical | ~1.5x |
| ETC2 RGBA8 | identical | 1.1x |
| EAC R11 | within 1 | ~0.95x |
| EAC RG11 | within 1 | ~0.7x |
| ASTC, mostly simple blocks | identical | 0.4x to 0.75x |
| ASTC, detailed images | identical | 1.1x to 1.3x |
| ASTC HDR | identical | 1.3x to 1.5x |

BC1 to BC3 differ by 1 as texzel widens endpoints to 8 bits before blending, bcdec after (both are in spec). EAC differs by 1 in rounding 11 bits to 16.

## Encoding

Same machine. Quality is RGB PSNR, higher is better. Best and worst are the other encoders by quality.

| Encode | Image | texzel | Best other | Worst other | texzel vs others |
|---|---|---|---|---|---|
| BC1 | night | 5.9 ms, 39.7 dB | rgbcx level 18: 524 ms, 40.4 dB | etcpak: 0.10 ms, 37.5 dB | 0.01x to 58x |
| BC3 | alpha_gradient | 5.2 ms, 48.8 dB | rgbcx level 18: 281 ms, 50.3 dB | etcpak: 0.30 ms, 43.3 dB | 0.02x to 17x |
| BC4 | ziggy | 0.39 ms, 57.8 dB | rgbcx: 0.23 ms, 56.6 dB | etcpak: 0.03 ms, 50.8 dB | 0.54x to 13x |
| BC5 | ziggy | 0.67 ms, 60.4 dB | rgbcx: 0.36 ms, 59.3 dB | etcpak: 0.05 ms, 52.2 dB | 0.48x to 15x |
| BC7 | night, opaque_fast | 835 ms, 47.0 dB | bc7enc uber 4: 774 ms, 45.4 dB | bc7enc uber 0: 203 ms, 45.3 dB | 1.1x to 11x |
| BC7 | ziggy, alpha_fast | 682 ms, 65.1 dB | bc7enc uber 4: 108 ms, 64.9 dB | etcpak: 8.4 ms, 62.4 dB | 6.3x to 81x |
| ETC1 | night | 33 ms, 39.0 dB | etcpak: 1.5 ms, 37.8 dB | | 22x |
| ETC2 RGB | night | 59 ms, 39.4 dB | etcpak: 1.8 ms, 38.0 dB | etcpak, no heuristics: 2.4 ms, 37.9 dB | 25x to 33x |
| ETC2 RGBA8 | alpha_gradient | 57 ms, 48.3 dB | etcpak, no heuristics: 2.8 ms, 45.7 dB | etcpak: 1.8 ms, 45.6 dB | 20x to 31x |
| EAC R11 | ziggy | 2.8 ms, 56.0 dB | etcpak: 0.73 ms, 48.4 dB | | 3.8x |
| EAC RG11 | ziggy | 6.1 ms, 58.7 dB | etcpak: 1.3 ms, 50.6 dB | | 4.7x |

BC2, BC6 and ETC2 RGBA1 have nothing to compare against yet. BC1 quality skips transparent texels, as only texzel uses BC1's transparent mode. Three `refinement_passes` get BC1 night to 39.9 dB for about 20% more time.

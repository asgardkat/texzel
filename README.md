# Texzel

[![CI](https://img.shields.io/github/actions/workflow/status/asgardkat/texzel/main_ci.yml?branch=main&label=CI)](https://github.com/asgardkat/texzel/actions/workflows/main_ci.yml)
[![License](https://img.shields.io/github/license/asgardkat/texzel)](https://github.com/asgardkat/texzel/blob/main/LICENSE)
[![Zig](https://img.shields.io/badge/dynamic/regex?url=https%3A%2F%2Fraw.githubusercontent.com%2Fasgardkat%2Ftexzel%2Fmain%2Fbuild.zig.zon&search=minimum_zig_version%5Cs%2A%3D%5Cs%2A%22%28%5B%5E%22%2B%5D%2B%29&replace=%241&label=zig&color=f7a41d&logo=zig&logoColor=white)](https://github.com/asgardkat/texzel/blob/main/build.zig.zon)

A pure Zig library for encoding and decoding textures, with no dependencies.

Early days: the API may change. Please open an issue if a texture decodes wrong.

## Formats

| Format | Decode | Encode | Notes |
|---|---|---|---|
| Raw | ✅ | ✅ | Any pixel layout, with swizzles. Common ones included, like 5:6:5, 10:10:10:2, 11:11:10 float, RGB9E5 and snorm `R8S` to `RG16S` |
| BC1 | ✅ | ✅ | Alpha below 255 is encoded as transparent |
| BC2, BC3 | ✅ | ✅ | |
| BC4, BC5 | ✅ | ✅ | Signed as `bc4_snorm`, `bc5_snorm` |
| BC6 | ✅ | ✅ | Signed with `.is_signed = true` |
| BC7 | ✅ | ✅ | |
| ETC1, ETC2 RGB | ✅ | ✅ | Including the T, H and planar modes |
| ETC2 RGBA1, RGBA8 | ✅ | ✅ | RGBA1 encodes alpha below 128 as transparent |
| EAC R11, RG11 | ✅ | ✅ | Signed as `eac_r11_snorm`, `eac_rg11_snorm` |
| ASTC | ✅ | ❌ | 4x4 to 12x12. LDR (`astc_4x4`, `.srgb` option) to 8 bits, HDR (`astc_hdr_4x4`) to halves |

## Files

- `readFile` and `writeFile` handle single image files, converting pixels as needed.
- PNG: every color type and bit depth, interlaced or not, with transparency. Writes 8 bit gray, RGB or RGBA.
- BMP: 1 to 32 bit, palettes, RLE4 and RLE8, bitfield masks. Writes 24 bit, or 32 with alpha.
- TGA: true color, gray and color mapped, raw or RLE. Writes 24 bit, or 32 with alpha, RLE by default.
- EXR: scanline files, uncompressed, RLE, ZIPS or ZIP, half or float. Not PIZ, PXR24, B44, DWA, tiled, deep or multipart.
- `container.dds` reads and writes DDS: DX10 and legacy headers, arrays, cubemaps, 3D textures and mips. `Format.codec` gives each format's codec.
- `container.ktx2` reads and writes KTX2 the same way, in any format texzel decodes, including ETC, EAC and ASTC. Reads zstd and zlib supercompression, writes zlib. Not Basis Universal. `Format.fromDxgi` and `toDxgi` map between the two.

## Mips

`core.mips.generate` makes the levels below an image, down to 1 x 1, in any pixel format: averaged in float over the area each texel covers, so odd sizes work, in linear light for sRGB images (`.srgb = true`), colour weighted by alpha so clear texels don't darken edges, and clear texels given their neighbours' colour so bilinear sampling doesn't either. `core.mips.bleed` does that last part to an image of your own.

## Usage

```
zig fetch --save git+https://github.com/asgardkat/texzel
```

```zig
// build.zig
const texzel = b.dependency("texzel", .{ .target = target, .optimize = optimize });
exe_mod.addImport("texzel", texzel.module("texzel"));
```

```zig
const image = try texzel.readFile(allocator, texzel.pixel_formats.RGBA8U, file_bytes, .{});
defer image.deinit();

const bc7 = try texzel.encode(allocator, .bc7, texzel.pixel_formats.RGBA8U, image, .{});
defer allocator.free(bc7);

const back = try texzel.decode(allocator, .bc7, texzel.pixel_formats.RGBA16F, image.dimensions, bc7, .{});
defer back.deinit();

const exr = try texzel.writeFile(allocator, .exr, texzel.pixel_formats.RGBA16F, back, .{ .alpha = true });
defer allocator.free(exr);
```

Texzel tracks Zig master, see `minimum_zig_version` in [build.zig.zon](build.zig.zon).

## Benchmarks

`zig build bench -Doptimize=ReleaseFast` compares texzel with bcdec, etcdec, stb_dxt, bc7enc, etcpak and astcenc. Results are in [bench/README.md](bench/README.md).

## License

MIT, see [LICENSE](LICENSE). 

BC6 and BC7 are based on [bcdec](https://github.com/iOrange/bcdec) and [block_compression](https://github.com/hasenbanck/block_compression). KTX2's data format descriptors follow [KTX-Software](https://github.com/KhronosGroup/KTX-Software)'s dfdutils.

Third-party notices and test image licenses are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

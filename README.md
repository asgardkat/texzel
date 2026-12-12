# Texzel

[![CI](https://img.shields.io/github/actions/workflow/status/tailflare/texzel/main_ci.yml?branch=main&label=CI)](https://github.com/tailflare/texzel/actions/workflows/main_ci.yml)
[![License](https://img.shields.io/github/license/tailflare/texzel)](https://github.com/tailflare/texzel/blob/main/LICENSE)
[![Zig](https://img.shields.io/badge/dynamic/regex?url=https%3A%2F%2Fraw.githubusercontent.com%2Ftailflare%2Ftexzel%2Fmain%2Fbuild.zig.zon&search=minimum_zig_version%5Cs%2A%3D%5Cs%2A%22%28%5B%5E%22%2B%5D%2B%29&replace=%241&label=zig&color=f7a41d&logo=zig&logoColor=white)](https://github.com/tailflare/texzel/blob/main/build.zig.zon)
[![Docs](https://img.shields.io/badge/docs-docs.tailflare.com%2Ftexzel-blue)](https://docs.tailflare.com/texzel/)

A pure Zig library for GPU textures, with no dependencies.

- Encode and decode BC1 to BC7, ETC1, ETC2, EAC and ASTC, plus any raw pixel layout
- Read and write DDS and KTX2 with mips, arrays, cubemaps and volumes
- Read and write PNG, BMP, TGA and EXR, and read JPEG
- Generate mips in linear light, with alpha coverage, normal map and cubemap seam handling
- Convert any texture to any format, threaded or allocation free

Early days: the API may change. Please open an issue if a texture decodes wrong.

## Block formats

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

## File formats

| File | Read | Write | Notes |
|---|---|---|---|
| DDS | ✅ | ✅ | DX10 and legacy headers, arrays, cubemaps, 3D textures and mips |
| KTX2 | ✅ | ✅ | The same, including ETC, EAC and ASTC. Reads zstd and zlib supercompression, writes zlib. Not Basis Universal |
| PNG | ✅ | ✅ | Reads every color type and bit depth, interlaced or not. Writes 8 bit gray, RGB or RGBA |
| JPEG | ✅ | ❌ | Baseline and progressive, gray, RGB or CMYK, at any subsampling, to the same pixels as libjpeg-turbo. Not arithmetic coded, lossless or 12 bit. EXIF turns are left to you |
| EXR | ✅ | ✅ | Scanline, uncompressed, RLE, ZIPS or ZIP, half or float. Not PIZ, PXR24, B44, DWA, tiled, deep or multipart |
| BMP | ✅ | ✅ | Reads 1 to 32 bit, palettes, RLE4, RLE8 and bitfields. Writes 24 bit, or 32 with alpha |
| TGA | ✅ | ✅ | Reads true color, gray and color mapped, raw or RLE. Writes 24 bit, or 32 with alpha, RLE by default |

`readTexture` reads any of them whole, as a `core.Texture`. `readFile` reads one as pixels, and `writeFile` writes single images. `ReadOptions` caps sizes, so a bad file can't ask for gigabytes. DDS and KTX2 live in `container.dds` and `container.ktx2`.

## Usage

```
zig fetch --save git+https://github.com/tailflare/texzel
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

`encodeInto`, `decodeInto`, `encodeSurfaceInto` and `decodeSurfaceInto` work in buffers of your own and allocate nothing. `compressedSize` and `Format.imageSize` give the bytes to provide.

Texzel tracks Zig master, see `minimum_zig_version` in [build.zig.zon](build.zig.zon).

## Command line

`zig build` also makes `zig-out/bin/texzel`, which does the same from a shell:

```
texzel info sky.dds
texzel convert albedo.png albedo.dds -f bc7_srgb --mips
texzel convert normal.png normal.ktx2 -f bc5_unorm --mips --normals xy
texzel convert sky.dds sky.exr --face 2
texzel convert id.png id_padded.png --dilate 4 --key #000000
texzel pack orm.dds -r ao.png -g rough.png -b metal.png -f bc7_unorm --mips
texzel split albedo.png
texzel extract sky.dds out/
texzel compare albedo.png albedo.dds --min-psnr 40
texzel formats astc
```

`texzel help <command>` lists each command's options.

## C API

`zig build` also makes `zig-out/lib` with a shared library, `texzel`, and a static one, `texzel_static`, declared in `zig-out/include/texzel.h`. Define `TEXZEL_SHARED` on Windows when linking the DLL.

```c
texzel_texture *image, *bc7;
texzel_read(file_bytes, file_len, NULL, &image);

texzel_convert_options options = TEXZEL_CONVERT_OPTIONS_INIT;
options.format = TEXZEL_FORMAT_BC7_SRGB;
options.levels = TEXZEL_LEVELS_FULL;
texzel_convert(image, &options, &bc7);

texzel_bytes dds;
texzel_write(bc7, TEXZEL_FILE_DDS, NULL, &dds);
/* ... */
texzel_bytes_free(&dds);
texzel_texture_free(bc7);
texzel_texture_free(image);
```

Every call returns a `texzel_result`, and `texzel_result_name` says what went wrong. Format numbers never change.

## Textures

A `core.Texture` is a `core.Shape` (format, size, mips, layers, cube faces, depth, alpha mode) and its bytes. DDS and KTX2 both read and write one, so either converts to the other.

`core.Format` lists every format texzel can size, with its layout, codec, and Vulkan and DXGI numbers. `decodeSurface` and `encodeSurface` convert one surface of any of them to pixels and back, and `convertTexture` a whole texture to another format. `Images.premultiply` and `unpremultiply` change alpha mode.

## Mips

`regenerateMips` remakes a texture's lower levels in its own format. Each cube face and layer gets its own chain, with the edges faces share averaged so they don't seam, and volumes shrink in depth too. `decodeTexture` and `encodeTexture` convert every surface to `Images` and back, and `generateMips` works on those.

`core.mips.generate` makes the levels below one image or volume in any pixel format. It averages in float, in linear light for sRGB, weights colour by alpha, and bleeds colour into clear texels so filtering doesn't darken edges. `core.mips.bleed` does the last part on its own, as far out as asked, and can treat a key colour as empty instead of clear texels, for ID maps and bakes with no alpha. `.alpha_cutoff` keeps cutout textures like foliage from thinning out, and `.normals` renormalizes normal maps, rebuilding Z for two-channel ones like BC5.

## Threads

Nothing uses threads unless given an `Io`. `encodeParallel`, `decodeParallel` and the `io` in `EncodeOptions`, `DecodeOptions` and `decodeTexture` spread rows of blocks over its threads, with the same output. Large textures gain the most, see [bench/README.md](bench/README.md#threads).

## Benchmarks

`zig build bench -Doptimize=ReleaseFast` compares texzel with bcdec, etcdec, stb_dxt, bc7enc, etcpak and astcenc. Results are in [bench/README.md](bench/README.md).

## License

MIT, see [LICENSE](LICENSE). 

BC6 and BC7 are based on [bcdec](https://github.com/iOrange/bcdec) and [block_compression](https://github.com/hasenbanck/block_compression). KTX2's data format descriptors follow [KTX-Software](https://github.com/KhronosGroup/KTX-Software)'s dfdutils.

Third-party notices and test image licenses are in [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md).

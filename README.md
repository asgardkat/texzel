# Texzel

[![CI](https://img.shields.io/github/actions/workflow/status/asgardkat/texzel/main_ci.yml?branch=main&label=CI)](https://github.com/asgardkat/texzel/actions/workflows/main_ci.yml)
[![License](https://img.shields.io/github/license/asgardkat/texzel)](https://github.com/asgardkat/texzel/blob/main/LICENSE)
[![Zig](https://img.shields.io/badge/dynamic/regex?url=https%3A%2F%2Fraw.githubusercontent.com%2Fasgardkat%2Ftexzel%2Fmain%2Fbuild.zig.zon&search=minimum_zig_version%5Cs%2A%3D%5Cs%2A%22%28%5B%5E%22%2B%5D%2B%29&replace=%241&label=zig&color=f7a41d&logo=zig&logoColor=white)](https://github.com/asgardkat/texzel/blob/main/build.zig.zon)

Texzel is a pure Zig library for texture encoding/decoding (compression/decompression) with no dependencies.

It is currently focused on the BCn codecs as well as converting between different raw pixel formats.

## Supported Formats
| Format | Decode | Encode | Notes |
|---|---|---|---|
| Raw | ✅ | ✅ | Supports any arbitrary pixel layout and can swizzle when converting. Some common ones are defined for convenience. |
| BC1 (S3TC DXT1) | ✅ | ✅ | BC1a is supported, any texel with alpha < 255 will be treated as fully transparent |
| BC2 (S3TC DXT3) | ✅ | ✅ | |
| BC3 (S3TC DXT5) | ✅ | ✅ | |
| BC4 (RGTC1) | ✅ | ✅ | |
| BC5 (RGTC2) | ✅ | ✅ | |
| BC6 (BPTC_FLOAT) | ✅ | ✅ | |
| BC7 (BPTC)  | ✅ | ✅ | |

## Current State
Texzel is still very early in development and the API is not stable, the code is not particularly clean or efficient.

It works with textures I've tested but it's possible there are bugs in specific modes of specific codecs. Please open an issue if you find one!

Texzel does not currently support file formats, as such you must provide raw buffers to compress/decompress. I'm still uncertain if adding support for DDS/KTX2 etc should be in scope for this project or not.

Contributions are very welcome!

## Adding to your project
Texzel tracks Zig master, see `minimum_zig_version` in [build.zig.zon](build.zig.zon) for the version it's tested against.

1. Add texzel to your build.zig.zon
```
zig fetch --save git+https://github.com/asgardkat/texzel
```

2. Add the dependency to your project, for example:
```zig
const texzel_dependency = b.dependency("texzel", .{
  .target = target,
  .optimize = optimize,
});

exe_mod.addImport("texzel", texzel_dependency.module("texzel"));
```

## Usage Example
```zig
const allocator = ...;
const io = ...;

// Import Texzel
const texzel = @import("texzel");

// Load a raw rgba image
const raw_buffer = try std.Io.Dir.cwd().readFileAlloc(io, "resources/ziggy.rgba", allocator, .limited(16 << 20));
defer allocator.free(raw_buffer);

// Image dimensions
const dimensions = texzel.core.Dimensions{
    .width = 512,
    .height = 512,
};

// Create a raw image data instance from the buffer
const raw_image = try texzel.rawImageFromBuffer(
    allocator,
    texzel.pixel_formats.RGBA8U,
    dimensions,
    raw_buffer,
);
defer raw_image.deinit();

// Compress to BC1
const compressed_buffer = try texzel.encode(
    allocator,
    .bc1,
    texzel.pixel_formats.RGBA8U,
    raw_image,
    .{},
);
defer allocator.free(compressed_buffer);

// Decompress to RawImage but in BGRA8U this time
const new_raw_image = try texzel.decode(
    allocator,
    .bc1,
    texzel.pixel_formats.BGRA8U,
    dimensions,
    compressed_buffer,
    .{},
);
defer new_raw_image.deinit();

// Access the new raw buffer
const new_raw_buffer = new_raw_image.asBuffer();
_ = new_raw_buffer; // Do something
```

## License
Texzel is licensed under the [MIT License](LICENSE).

Licenses for third-party software and assets can be found [here](THIRD_PARTY_LICENSES.md).

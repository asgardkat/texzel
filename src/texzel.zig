//! BCn, ETC2/EAC and ASTC, pixel conversion, whole textures, and image, DDS and KTX2 files.
//!
//! Add it to a project with `zig fetch --save git+https://github.com/tailflare/texzel`, then in `build.zig`:
//!
//! ```zig
//! const texzel = b.dependency("texzel", .{ .target = target, .optimize = optimize });
//! exe_mod.addImport("texzel", texzel.module("texzel"));
//! ```
//!
//! Read an image, compress it to BC7, and decode it back:
//!
//! ```zig
//! const image = try texzel.readFile(allocator, texzel.pixel_formats.RGBA8U, file_bytes, .{});
//! defer image.deinit();
//!
//! const bc7 = try texzel.encode(allocator, .bc7, texzel.pixel_formats.RGBA8U, image, .{});
//! defer allocator.free(bc7);
//!
//! const back = try texzel.decode(allocator, .bc7, texzel.pixel_formats.RGBA16F, image.dimensions, bc7, .{});
//! defer back.deinit();
//! ```
//!
//! Every format, file type and option is in the [README](https://github.com/tailflare/texzel#readme).

const std = @import("std");

pub const core = @import("core.zig");
pub const block = @import("block.zig");
pub const pixel_formats = @import("pixel_formats.zig");
pub const Codecs = @import("codecs.zig").Codecs;
pub const container = @import("container.zig");
const surface = @import("surface.zig");
const images = @import("images.zig");
const convert_ = @import("convert.zig");

/// A copy of `buffer`'s pixels. Call `deinit` on it.
pub fn rawImageFromBuffer(
    allocator: std.mem.Allocator,
    comptime PixelFormat: type,
    dimensions: core.Dimensions,
    buffer: []const u8,
) !*core.RawImageData(PixelFormat) {
    return core.RawImageData(PixelFormat).initFromBuffer(allocator, dimensions, buffer);
}

/// An image with undefined pixels. Call `deinit` on it.
pub fn newRawImage(
    allocator: std.mem.Allocator,
    comptime PixelFormat: type,
    dimensions: core.Dimensions,
) !*core.RawImageData(PixelFormat) {
    return core.RawImageData(PixelFormat).init(allocator, dimensions);
}

/// `image_data` compressed with `codec`, converting pixels as needed. Free it with `allocator`.
pub fn encode(
    allocator: std.mem.Allocator,
    comptime codec: Codecs,
    comptime PixelFormat: type,
    image_data: *const core.RawImageData(PixelFormat),
    options: codec.blockType().EncodeOptions,
) ![]u8 {
    return block.helpers.encodeImage(allocator, codec.blockType(), PixelFormat, image_data, options, null);
}

/// `encode`, with rows of blocks spread over `io`'s threads. The output is the same.
pub fn encodeParallel(
    allocator: std.mem.Allocator,
    io: std.Io,
    comptime codec: Codecs,
    comptime PixelFormat: type,
    image_data: *const core.RawImageData(PixelFormat),
    options: codec.blockType().EncodeOptions,
) ![]u8 {
    return block.helpers.encodeImage(allocator, codec.blockType(), PixelFormat, image_data, options, io);
}

/// `compressed_data` decoded to `PixelFormat`, or `error.SourceTooSmall`. Call `deinit` on it.
pub fn decode(
    allocator: std.mem.Allocator,
    comptime codec: Codecs,
    comptime PixelFormat: type,
    dimensions: core.Dimensions,
    compressed_data: []const u8,
    options: codec.blockType().DecodeOptions,
) !*core.RawImageData(PixelFormat) {
    return block.helpers.decodeImage(allocator, codec.blockType(), PixelFormat, dimensions, compressed_data, options, null);
}

/// `decode`, with rows of blocks spread over `io`'s threads. The output is the same.
pub fn decodeParallel(
    allocator: std.mem.Allocator,
    io: std.Io,
    comptime codec: Codecs,
    comptime PixelFormat: type,
    dimensions: core.Dimensions,
    compressed_data: []const u8,
    options: codec.blockType().DecodeOptions,
) !*core.RawImageData(PixelFormat) {
    return block.helpers.decodeImage(allocator, codec.blockType(), PixelFormat, dimensions, compressed_data, options, io);
}

/// Bytes `codec` takes for an image of `dimensions`.
pub fn compressedSize(codec: Codecs, dimensions: core.Dimensions) usize {
    return switch (codec) {
        inline else => |c| block.helpers.compressedSize(c.blockType(), dimensions),
    };
}

/// `encode` of `pixels` into `compressed`, at least `compressedSize` bytes, allocating nothing.
/// `io` spreads blocks over its threads.
pub fn encodeInto(
    comptime codec: Codecs,
    comptime PixelFormat: type,
    dimensions: core.Dimensions,
    pixels: []const PixelFormat,
    compressed: []u8,
    options: codec.blockType().EncodeOptions,
    io: ?std.Io,
) !void {
    return block.helpers.encodeInto(codec.blockType(), PixelFormat, dimensions, pixels, options, compressed, io);
}

/// `decode` into `pixels`, at least `dimensions.size()` of them, allocating nothing.
/// `io` spreads blocks over its threads.
pub fn decodeInto(
    comptime codec: Codecs,
    comptime PixelFormat: type,
    dimensions: core.Dimensions,
    compressed: []const u8,
    pixels: []PixelFormat,
    options: codec.blockType().DecodeOptions,
    io: ?std.Io,
) !void {
    return block.helpers.decodeInto(codec.blockType(), PixelFormat, dimensions, compressed, options, pixels, io);
}

/// One surface of a `core.Format` known at runtime, as `Target`. Call `deinit` on it.
pub const decodeSurface = surface.decodeSurface;
pub const DecodeSurfaceOptions = surface.DecodeOptions;
pub const DecodeSurfaceError = surface.DecodeError;
/// `decodeSurface` into pixels of your own, allocating nothing.
pub const decodeSurfaceInto = surface.decodeSurfaceInto;
pub const DecodeSurfaceIntoError = surface.DecodeIntoError;

/// An image as one surface of a `core.Format` known at runtime. Free it with `allocator`.
pub const encodeSurface = surface.encodeSurface;
pub const EncodeSurfaceOptions = surface.EncodeOptions;
pub const EncodeSurfaceError = surface.EncodeError;
/// `encodeSurface` into bytes of your own, `Format.imageSize` of them, allocating nothing.
pub const encodeSurfaceInto = surface.encodeSurfaceInto;
pub const EncodeSurfaceIntoError = surface.EncodeIntoError;

/// Every surface of a texture as pixels, for cubes, arrays and volumes.
pub const Images = images.Images;
pub const decodeTexture = images.decodeTexture;
pub const encodeTexture = images.encodeTexture;
pub const convertTexture = images.convertTexture;
/// Mips for every face, layer and volume of `Images`, or of a `core.Texture` in its own format.
pub const generateMips = images.generateMips;
pub const regenerateMips = images.regenerateMips;
pub const MipOptions = images.MipOptions;

/// A texture converted in one call: edits, colour, mips and encoding. See `ConvertOptions`.
pub const convert = convert_.convert;
pub const ConvertOptions = convert_.Options;
pub const ConvertError = convert_.Error;
pub const Edits = convert_.Edits;
pub const Channel = convert_.Channel;
/// How a format's values relate to light, and moving pixels from one to another.
pub const Transfer = convert_.Transfer;
pub const retransfer = convert_.retransfer;

/// What `writeFile` can make.
pub const FileFormat = container.FileFormat;

/// Any file texzel reads, as `PixelFormat`: the first surface of a DDS or KTX2. Call `deinit` on it.
pub const readFile = container.read;

/// Any file texzel reads, whole, as a `core.Texture`. Call `deinit` on it.
pub const readTexture = container.readTexture;

/// `image` as a `format` file. Free it with `allocator`.
pub const writeFile = container.write;

/// A whole texture as DDS or KTX2, or one surface of it as an image. Free it with `allocator`.
pub const writeTexture = container.writeTexture;
pub const TextureWriteOptions = container.TextureWriteOptions;

test {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(core);
    std.testing.refAllDecls(block);
    std.testing.refAllDecls(container);
    std.testing.refAllDecls(surface);
    std.testing.refAllDecls(images);
    std.testing.refAllDecls(convert_);
}

test "packed formats work as codec inputs and outputs" {
    const gpa = std.testing.allocator;
    const testing = @import("testing.zig");

    // BC6 straight to 11:11:10 floats matches going through half floats first
    const bc6 = try testing.readResource("night.bc6u");
    defer gpa.free(bc6);
    const dims: core.Dimensions = .{ .width = 1024, .height = 512 };
    const packed_image = try decode(gpa, .bc6, pixel_formats.B10G11R11F, dims, bc6, .{ .is_signed = false });
    defer packed_image.deinit();
    const halves = try decode(gpa, .bc6, pixel_formats.RGBA16F, dims, bc6, .{ .is_signed = false });
    defer halves.deinit();
    for (packed_image.data, halves.data) |p, h| {
        try std.testing.expectEqual(core.conversion.convertTexel(h, pixel_formats.B10G11R11F).bits, p.bits);
    }

    // BC1 encodes from 5:6:5 pixels
    var pixels: [16]pixel_formats.R5G6B5U = undefined;
    for (&pixels, 0..) |*p, i| p.* = .{ .r = @intCast(i * 2), .g = @intCast(i * 4), .b = @intCast(31 - i) };
    const image = try rawImageFromBuffer(gpa, pixel_formats.R5G6B5U, .{ .width = 4, .height = 4 }, std.mem.sliceAsBytes(&pixels));
    defer image.deinit();
    const compressed = try encode(gpa, .bc1, pixel_formats.R5G6B5U, image, .{});
    defer gpa.free(compressed);
    try std.testing.expectEqual(@as(usize, 8), compressed.len);
}

test "signed codecs take and give -1..1 floats" {
    const gpa = std.testing.allocator;
    const dims: core.Dimensions = .{ .width = 8, .height = 8 };
    const image = try newRawImage(gpa, pixel_formats.RGB16F, dims);
    defer image.deinit();
    for (image.data, 0..) |*p, i| {
        const x: f16 = @floatFromInt(i % 8);
        const y: f16 = @floatFromInt(i / 8);
        p.* = .{ .r = x / 3.5 - 1, .g = 1 - y / 3.5, .b = 0 };
    }
    inline for (.{ .bc4_snorm, .bc5_snorm, .eac_r11_snorm, .eac_rg11_snorm }) |codec| {
        const compressed = try encode(gpa, codec, pixel_formats.RGB16F, image, .{});
        defer gpa.free(compressed);
        const back = try decode(gpa, codec, pixel_formats.RGB16F, dims, compressed, .{});
        defer back.deinit();
        const two = codec == .bc5_snorm or codec == .eac_rg11_snorm;
        // A block spans 6/7 of a unit, so up to half a palette step off
        for (image.data, back.data) |want, got| {
            try std.testing.expectApproxEqAbs(want.r, got.r, 0.07);
            try std.testing.expectApproxEqAbs(if (two) want.g else 0, got.g, 0.07);
        }
    }
}

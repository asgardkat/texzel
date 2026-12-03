//! Texture encoding and decoding: BCn, ETC2/EAC and ASTC, pixel conversion, and image and DDS files.

const std = @import("std");

pub const core = @import("core.zig");
pub const block = @import("block.zig");
pub const pixel_formats = @import("pixel_formats.zig");
pub const Codecs = @import("codecs.zig").Codecs;
pub const container = @import("container.zig");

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
    return block.helpers.encodeImage(allocator, codec.blockType(), PixelFormat, image_data, options);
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
    return block.helpers.decodeImage(allocator, codec.blockType(), PixelFormat, dimensions, compressed_data, options);
}

/// What `writeFile` can make.
pub const FileFormat = container.FileFormat;

/// An EXR, or with `-Dstb=true` PNG, JPEG, BMP, TGA or GIF, as `PixelFormat`. Call `deinit` on it.
pub const readFile = container.read;

/// `image` as a `format` file. PNG needs `-Dstb=true`. Free it with `allocator`.
pub const writeFile = container.write;

test {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(core);
    std.testing.refAllDecls(block);
    std.testing.refAllDecls(container);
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

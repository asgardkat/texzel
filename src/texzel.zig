//! A texture encoding/decoding library for Zig.
//!
//! Currently covers the BCn and ETC2/EAC block codecs and converting between raw pixel formats.

const std = @import("std");

pub const core = @import("core.zig");
pub const block = @import("block.zig");
pub const pixel_formats = @import("pixel_formats.zig");
pub const Codecs = @import("codecs.zig").Codecs;

/// Creates a `RawImageData` by copying pixels out of `buffer`.
///
/// `buffer` must hold at least `dimensions.size()` pixels of `PixelFormat`.
/// Call `deinit` on the result when you're done with it.
pub fn rawImageFromBuffer(
    allocator: std.mem.Allocator,
    comptime PixelFormat: type,
    dimensions: core.Dimensions,
    buffer: []const u8,
) !*core.RawImageData(PixelFormat) {
    return core.RawImageData(PixelFormat).initFromBuffer(allocator, dimensions, buffer);
}

/// Creates a `RawImageData` with undefined contents.
///
/// Call `deinit` on the result when you're done with it.
pub fn newRawImage(
    allocator: std.mem.Allocator,
    comptime PixelFormat: type,
    dimensions: core.Dimensions,
) !*core.RawImageData(PixelFormat) {
    return core.RawImageData(PixelFormat).init(allocator, dimensions);
}

/// Compresses `image_data` with `codec`.
///
/// Pixels are converted to the codec's texel format first if needed.
/// The caller owns the returned bytes and must free them with `allocator`.
pub fn encode(
    allocator: std.mem.Allocator,
    comptime codec: Codecs,
    comptime PixelFormat: type,
    image_data: *const core.RawImageData(PixelFormat),
    options: codec.blockType().EncodeOptions,
) ![]u8 {
    return block.helpers.encodeImage(allocator, codec.blockType(), PixelFormat, image_data, options);
}

/// Decompresses `compressed_data` encoded with `codec` into a `RawImageData` of `PixelFormat`.
///
/// Returns `error.SourceTooSmall` if `compressed_data` doesn't cover `dimensions`.
/// Call `deinit` on the result when you're done with it.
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

test {
    std.testing.refAllDecls(@This());
    std.testing.refAllDecls(core);
    std.testing.refAllDecls(block);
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

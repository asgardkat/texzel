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

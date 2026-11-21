//! Helpers shared by the codec tests.

const std = @import("std");

const texzel = @import("texzel.zig");
const Codecs = texzel.Codecs;
const Dimensions = texzel.core.Dimensions;

/// Reads a file from `resources/`. Caller owns the returned memory.
pub fn readResource(name: []const u8) ![]u8 {
    var path_buf: [256]u8 = undefined;
    const path = try std.fmt.bufPrint(&path_buf, "resources/{s}", .{name});
    return std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, std.testing.allocator, .limited(64 << 20));
}

/// Decodes `resources/<name>` and checks the CRC32 of the decoded pixels.
pub fn expectDecodeHash(
    comptime codec: Codecs,
    comptime PixelFormat: type,
    name: []const u8,
    dimensions: Dimensions,
    options: codec.blockType().DecodeOptions,
    expected: u32,
) !void {
    const gpa = std.testing.allocator;

    const data = try readResource(name);
    defer gpa.free(data);

    const image = try texzel.decode(gpa, codec, PixelFormat, dimensions, data, options);
    defer image.deinit();

    try std.testing.expectEqual(expected, std.hash.Crc32.hash(image.asBuffer()));
}

/// Encodes the raw pixels in `resources/<name>` and checks the CRC32 of the compressed output.
pub fn expectEncodeHash(
    comptime codec: Codecs,
    comptime PixelFormat: type,
    name: []const u8,
    dimensions: Dimensions,
    options: codec.blockType().EncodeOptions,
    expected: u32,
) !void {
    const gpa = std.testing.allocator;

    const data = try readResource(name);
    defer gpa.free(data);

    const image = try texzel.rawImageFromBuffer(gpa, PixelFormat, dimensions, data);
    defer image.deinit();

    const compressed = try texzel.encode(gpa, codec, PixelFormat, image, options);
    defer gpa.free(compressed);

    try std.testing.expectEqual(expected, std.hash.Crc32.hash(compressed));
}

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

/// Encodes then decodes the raw pixels in `resources/<name>` and checks the PSNR over every byte is at least `min_psnr`.
///
/// `PixelFormat` must have 8 bit channels.
pub fn expectRoundTripPsnr(
    comptime codec: Codecs,
    comptime PixelFormat: type,
    name: []const u8,
    dimensions: Dimensions,
    min_psnr: f64,
) !void {
    const gpa = std.testing.allocator;

    const data = try readResource(name);
    defer gpa.free(data);

    const image = try texzel.rawImageFromBuffer(gpa, PixelFormat, dimensions, data);
    defer image.deinit();

    const compressed = try texzel.encode(gpa, codec, PixelFormat, image, .{});
    defer gpa.free(compressed);

    const decoded = try texzel.decode(gpa, codec, PixelFormat, dimensions, compressed, .{});
    defer decoded.deinit();

    const psnr = psnrOf(image.asBuffer(), decoded.asBuffer());
    if (psnr < min_psnr) {
        std.debug.print("{s} {s}: PSNR {d:.2} is below {d:.2}\n", .{ @tagName(codec), name, psnr, min_psnr });
        return error.TestExpectedEqual;
    }
}

/// PSNR in dB between two byte buffers of the same length.
pub fn psnrOf(a: []const u8, b: []const u8) f64 {
    var sum: u64 = 0;
    for (a, b) |x, y| {
        const d = @as(i64, x) - y;
        sum += @intCast(d * d);
    }
    if (sum == 0) return std.math.inf(f64);
    const mse = @as(f64, @floatFromInt(sum)) / @as(f64, @floatFromInt(a.len));
    return 10 * std.math.log10(255.0 * 255.0 / mse);
}

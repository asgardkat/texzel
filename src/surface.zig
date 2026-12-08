//! One surface of a `core.Format` known at runtime, decoded or encoded.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Codecs = @import("codecs.zig").Codecs;
const Dimensions = @import("core/Dimensions.zig");
const Format = @import("core/format.zig").Format;
const RawImageData = @import("core/raw_image_data.zig").RawImageData;
const block_helpers = @import("block/helpers.zig");
const conversion = @import("core/conversion.zig");
const pf = @import("pixel_formats.zig");

/// Why decoding a surface can fail, whether it allocates or not.
const DecodeFailure = error{
    /// Integer, depth and video formats, which only size
    UnsupportedFormat,
    /// Shorter than the surface needs
    TruncatedData,
    /// Rows closer together than one row's bytes
    InvalidPitch,
    /// Canceled through `DecodeOptions.io`
    Canceled,
};

pub const DecodeError = error{OutOfMemory} || DecodeFailure;

pub const DecodeIntoError = error{
    /// Fewer pixels than `dimensions.size()`
    DestinationTooSmall,
} || DecodeFailure;

pub const DecodeOptions = struct {
    /// Bytes between rows of texels or blocks, slice after slice. Null if rows are back to back.
    pitch: ?usize = null,
    /// Spreads block decoding over this `Io`'s threads, unless rows are pitched. The output is the same.
    io: ?std.Io = null,
};

/// `bytes` of `format` as `Target`. sRGB stays encoded. Call `deinit` on it.
pub fn decodeSurface(
    allocator: Allocator,
    comptime Target: type,
    format: Format,
    dimensions: Dimensions,
    bytes: []const u8,
    options: DecodeOptions,
) DecodeError!*RawImageData(Target) {
    const image = try RawImageData(Target).init(allocator, dimensions);
    errdefer image.deinit();
    decodeSurfaceInto(Target, format, dimensions, bytes, image.data, options) catch |err| return switch (err) {
        error.DestinationTooSmall => unreachable,
        else => |e| e,
    };
    return image;
}

/// `decodeSurface` into `pixels`, at least `dimensions.size()` of them, allocating nothing.
pub fn decodeSurfaceInto(
    comptime Target: type,
    format: Format,
    dimensions: Dimensions,
    bytes: []const u8,
    pixels: []Target,
    options: DecodeOptions,
) DecodeIntoError!void {
    const p = format.pitch(dimensions);
    const pitch = options.pitch orelse p.row;
    // Every slice's rows, one after another
    const rows = p.rows * @max(dimensions.depth, 1);
    if (pitch < p.row) return error.InvalidPitch;
    if (bytes.len < pitch * (rows - 1) + p.row) return error.TruncatedData;
    if (pixels.len < dimensions.size()) return error.DestinationTooSmall;
    if (format.codec()) |c| return decodeBlocks(Target, c, format, dimensions, p.rows, pitch, bytes, pixels, options.io);
    switch (format) {
        inline else => |f| if (comptime f.Texel()) |Texel| {
            for (0..rows) |y| {
                const row = bytes[y * pitch ..];
                for (pixels[y * dimensions.width ..][0..dimensions.width], 0..) |*out, x| {
                    const texel = std.mem.bytesToValue(Texel, row[x * @sizeOf(Texel) ..][0..@sizeOf(Texel)]);
                    out.* = conversion.convertTexel(texel, Target);
                }
            }
        } else return error.UnsupportedFormat,
    }
}

fn decodeBlocks(
    comptime Target: type,
    c: Codecs,
    format: Format,
    dimensions: Dimensions,
    slice_rows: usize,
    pitch: usize,
    bytes: []const u8,
    pixels: []Target,
    io: ?std.Io,
) DecodeIntoError!void {
    switch (c) {
        inline else => |codec| {
            const Block = codec.blockType();
            var options: Block.DecodeOptions = .{};
            if (@hasField(Block.DecodeOptions, "srgb")) options.srgb = format.isSrgb();
            if (@hasField(Block.DecodeOptions, "is_signed")) options.is_signed = format.info().numeric == .sfloat;
            const row = block_helpers.compressedSize(Block, .{ .width = dimensions.width, .height = 1 });
            const out = pixels[0..dimensions.size()];
            if (pitch == row) {
                block_helpers.decodeInto(Block, Target, dimensions, bytes, options, out, io) catch |err| return switch (err) {
                    error.Canceled => error.Canceled,
                    else => error.TruncatedData,
                };
            } else {
                // Pitched rows decode a block row at a time, straight from where they are
                const slice = dimensions.slice();
                for (0..dimensions.depth) |z| for (0..slice_rows) |r| {
                    const y = r * Block.texel_height;
                    const part: Dimensions = .{ .width = dimensions.width, .height = @intCast(@min(Block.texel_height, slice.height - y)) };
                    const at = z * slice.size() + y * slice.width;
                    block_helpers.decodeInto(Block, Target, part, bytes[(z * slice_rows + r) * pitch ..][0..row], options, out[at..][0..part.size()], null) catch return error.TruncatedData;
                };
            }
        },
    }
    // BC1 without alpha: its transparent black is plain black
    if ((format == .bc1_rgb_unorm or format == .bc1_rgb_srgb) and @hasField(Target, "a")) {
        const a = conversion.convertTexel(pf.RGBA32F{ .a = 1 }, Target).a;
        for (pixels[0..dimensions.size()]) |*t| t.a = a;
    }
}

/// Why encoding a surface can fail, whether it allocates or not.
const EncodeFailure = error{
    /// Integer, depth and video formats, and ASTC, which texzel can't encode yet
    UnsupportedFormat,
    /// Canceled through `EncodeOptions.io`
    Canceled,
};

pub const EncodeError = error{OutOfMemory} || EncodeFailure;

pub const EncodeIntoError = error{
    /// Fewer pixels than `dimensions.size()`, or fewer bytes out than `format.imageSize`
    DestinationTooSmall,
} || EncodeFailure;

pub const EncodeOptions = struct {
    /// Speed against quality, for BC6 and BC7
    quality: enum { fast, basic, slow } = .basic,
    /// Alpha's always 1, so BC7 spends every bit on colour
    opaque_: bool = false,
    /// Spreads block compression over this `Io`'s threads, and decoding where a texture's read too. The output is the same.
    io: ?std.Io = null,
};

/// `image` as `format`, `format.imageSize` bytes. sRGB formats take sRGB pixels. Free it with `allocator`.
pub fn encodeSurface(
    allocator: Allocator,
    format: Format,
    comptime Source: type,
    image: *const RawImageData(Source),
    options: EncodeOptions,
) EncodeError![]u8 {
    const out = try allocator.alloc(u8, format.imageSize(image.dimensions));
    errdefer allocator.free(out);
    encodeSurfaceInto(format, Source, image.dimensions, image.data, out, options) catch |err| return switch (err) {
        error.DestinationTooSmall => unreachable,
        else => |e| e,
    };
    return out;
}

/// `encodeSurface` of `pixels` into `out`, at least `format.imageSize` bytes, allocating nothing.
pub fn encodeSurfaceInto(
    format: Format,
    comptime Source: type,
    dimensions: Dimensions,
    pixels: []const Source,
    out: []u8,
    options: EncodeOptions,
) EncodeIntoError!void {
    if (pixels.len < dimensions.size() or out.len < format.imageSize(dimensions)) return error.DestinationTooSmall;
    if (format.codec()) |c| return encodeBlocks(c, format, Source, dimensions, pixels, out, options);
    switch (format) {
        inline else => |f| if (comptime f.Texel()) |Texel| {
            for (pixels[0..dimensions.size()], 0..) |t, i| {
                const texel = conversion.convertTexel(t, Texel);
                @memcpy(out[i * @sizeOf(Texel) ..][0..@sizeOf(Texel)], std.mem.asBytes(&texel));
            }
        } else return error.UnsupportedFormat,
    }
}

fn encodeBlocks(c: Codecs, format: Format, comptime Source: type, dimensions: Dimensions, pixels: []const Source, out: []u8, options: EncodeOptions) EncodeIntoError!void {
    switch (c) {
        inline else => |codec| {
            if (comptime std.mem.startsWith(u8, @tagName(codec), "astc")) return error.UnsupportedFormat;
            const Block = codec.blockType();
            const block_options: Block.EncodeOptions = switch (codec) {
                .bc1 => .{ .allow_alpha = format == .bc1_rgba_unorm or format == .bc1_rgba_srgb },
                .bc6 => blk: {
                    var s: Block.EncodeOptions = switch (options.quality) {
                        .fast => .fast,
                        .basic => .basic,
                        .slow => .slow,
                    };
                    s.is_signed = format == .bc6h_sfloat;
                    break :blk s;
                },
                .bc7 => switch (options.quality) {
                    .fast => if (options.opaque_) .opaque_fast else .alpha_fast,
                    .basic => if (options.opaque_) .opaque_basic else .alpha_basic,
                    .slow => if (options.opaque_) .opaque_slow else .alpha_slow,
                },
                else => .{},
            };
            return block_helpers.encodeInto(Block, Source, dimensions, pixels, block_options, out, options.io) catch |err| switch (err) {
                error.Canceled => error.Canceled,
                // Both sizes were checked already
                else => unreachable,
            };
        },
    }
}

const testing = std.testing;

test "surfaces decode like their blocks do" {
    const texzel = @import("texzel.zig");
    const read = @import("testing.zig").readResource;
    const dims: Dimensions = .{ .width = 512, .height = 512 };
    inline for (.{ .{ "ziggy.astc6x5", Format.astc_6x5_unorm, Codecs.astc_6x5 }, .{ "ziggy.bc7", Format.bc7_unorm, Codecs.bc7 } }) |case| {
        const blocks = try read(case[0]);
        defer testing.allocator.free(blocks);
        const image = try decodeSurface(testing.allocator, pf.RGBA8U, case[1], dims, blocks, .{});
        defer image.deinit();
        const direct = try texzel.decode(testing.allocator, case[2], pf.RGBA8U, dims, blocks, .{});
        defer direct.deinit();
        try testing.expectEqualSlices(u8, direct.asBuffer(), image.asBuffer());
    }

    // BC1 without alpha: its transparent black is plain black
    const block = [_]u8{ 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };
    const rgb = try decodeSurface(testing.allocator, pf.RGBA8U, .bc1_rgb_unorm, .{ .width = 4, .height = 4 }, &block, .{});
    defer rgb.deinit();
    try testing.expectEqual(pf.RGBA8U{ .r = 0, .g = 0, .b = 0, .a = 255 }, rgb.data[0]);

    // B5G6R5 has blue on top, and B8G8R8 is in memory order
    const b5g6r5 = try decodeSurface(testing.allocator, pf.RGBA8U, .b5g6r5_unorm, .{ .width = 2, .height = 1 }, &.{ 0x1F, 0x00, 0x00, 0xF8 }, .{});
    defer b5g6r5.deinit();
    try testing.expectEqualSlices(pf.RGBA8U, &.{ .{ .r = 255 }, .{ .b = 255 } }, b5g6r5.data);
    const bgr = try decodeSurface(testing.allocator, pf.RGBA8U, .b8g8r8_srgb, .{ .width = 1, .height = 1 }, &.{ 1, 2, 3 }, .{});
    defer bgr.deinit();
    try testing.expectEqual(pf.RGBA8U{ .r = 3, .g = 2, .b = 1 }, bgr.data[0]);

    try testing.expectError(error.TruncatedData, decodeSurface(testing.allocator, pf.RGBA8U, .r8g8b8_unorm, .{ .width = 2, .height = 1 }, &.{ 1, 2, 3 }, .{}));
}

test "surfaces decode from any pitch" {
    const gpa = testing.allocator;
    // Two BGRX texels a row, rows 12 bytes apart
    const bgrx = [_]u8{ 10, 20, 30, 0, 40, 50, 60, 0, 99, 99, 99, 99, 1, 2, 3, 0, 4, 5, 6, 0 };
    const image = try decodeSurface(gpa, pf.RGBA8U, .b8g8r8x8_unorm, .{ .width = 2, .height = 2 }, &bgrx, .{ .pitch = 12 });
    defer image.deinit();
    try testing.expectEqualSlices(pf.RGBA8U, &.{ .{ .r = 30, .g = 20, .b = 10, .a = 255 }, .{ .r = 60, .g = 50, .b = 40, .a = 255 }, .{ .r = 3, .g = 2, .b = 1, .a = 255 }, .{ .r = 6, .g = 5, .b = 4, .a = 255 } }, image.data);

    // A red BC1 block, its row padded to 16 bytes
    const bc1 = [_]u8{ 0x00, 0xF8, 0x00, 0xF8, 0, 0, 0, 0 } ++ @as([8]u8, @splat(0xEE));
    const red = try decodeSurface(gpa, pf.RGBA16F, .bc1_rgba_unorm, .{ .width = 3, .height = 3 }, &bc1, .{ .pitch = 16 });
    defer red.deinit();
    for (red.data) |t| try testing.expectEqual(pf.RGBA16F{ .r = 1, .g = 0, .b = 0, .a = 1 }, t);

    const halves = [_]f16{ 0.5, -2 };
    const r16f = try decodeSurface(gpa, pf.RGBA16F, .r16_sfloat, .{ .width = 2, .height = 1 }, std.mem.sliceAsBytes(&halves), .{ .pitch = 4 });
    defer r16f.deinit();
    try testing.expectEqual(pf.RGBA16F{ .r = -2, .g = 0, .b = 0, .a = 1 }, r16f.data[1]);

    try testing.expectError(error.TruncatedData, decodeSurface(gpa, pf.RGBA8U, .r8g8b8a8_unorm, .{ .width = 2, .height = 3 }, &bgrx, .{ .pitch = 8 }));
    try testing.expectError(error.InvalidPitch, decodeSurface(gpa, pf.RGBA8U, .r8g8b8a8_unorm, .{ .width = 2, .height = 1 }, &bgrx, .{ .pitch = 7 }));
    try testing.expectError(error.UnsupportedFormat, decodeSurface(gpa, pf.RGBA8U, .d32_sfloat_s8_uint, .{ .width = 1, .height = 1 }, &bgrx, .{}));
}

test "every format decodes, and those that encode come back" {
    const zeros: [16 * 16]u8 = @splat(0);
    for (std.enums.values(Format)) |f| {
        const image = decodeSurface(testing.allocator, pf.RGBA32F, f, .{ .width = 4, .height = 4 }, &zeros, .{}) catch |err| {
            try testing.expectEqual(error.UnsupportedFormat, err);
            try testing.expect(f.info().numeric == .uint or f.info().numeric == .sint or f.info().layout == .blocks);
            continue;
        };
        defer image.deinit();
        const bytes = encodeSurface(testing.allocator, f, pf.RGBA32F, image, .{ .quality = .fast }) catch |err| {
            try testing.expectEqual(error.UnsupportedFormat, err);
            try testing.expect(std.mem.startsWith(u8, @tagName(f), "astc"));
            continue;
        };
        defer testing.allocator.free(bytes);
        try testing.expectEqual(f.imageSize(image.dimensions), bytes.len);
    }

    // A gradient through BC7 and back, and through 5:6:5
    const gradient = try RawImageData(pf.RGBA8U).init(testing.allocator, .{ .width = 8, .height = 8 });
    defer gradient.deinit();
    for (gradient.data, 0..) |*t, i| t.* = .{ .r = @intCast(i * 4), .g = 128, .b = @intCast(255 - i * 4) };
    inline for (.{ Format.bc7_srgb, Format.r5g6b5_unorm }) |f| {
        const bytes = try encodeSurface(testing.allocator, f, pf.RGBA8U, gradient, .{ .opaque_ = true });
        defer testing.allocator.free(bytes);
        const back = try decodeSurface(testing.allocator, pf.RGBA8U, f, gradient.dimensions, bytes, .{});
        defer back.deinit();
        for (gradient.data, back.data) |want, got| try testing.expect(@abs(@as(i16, want.r) - got.r) <= 8);
    }
}

test "surfaces decode and encode into buffers of your own" {
    const texzel = @import("texzel.zig");
    const gpa = testing.allocator;
    const data = try @import("testing.zig").readResource("ziggy.rgba");
    defer gpa.free(data);
    const dims: Dimensions = .{ .width = 512, .height = 512 };
    const image = try texzel.rawImageFromBuffer(gpa, pf.RGBA8U, dims, data);
    defer image.deinit();

    // The same bytes as the allocating encode
    const want = try encodeSurface(gpa, .bc1_rgba_unorm, pf.RGBA8U, image, .{});
    defer gpa.free(want);
    var bc1: [512 * 512 / 2]u8 = undefined;
    try encodeSurfaceInto(.bc1_rgba_unorm, pf.RGBA8U, dims, image.data, &bc1, .{});
    try testing.expectEqualSlices(u8, want, &bc1);
    try testing.expectError(error.DestinationTooSmall, encodeSurfaceInto(.bc1_rgba_unorm, pf.RGBA8U, dims, image.data, bc1[1..], .{}));

    // Pitched block rows decode in place, the same as packed ones
    const back = try decodeSurface(gpa, pf.RGBA8U, .bc1_rgba_unorm, dims, &bc1, .{});
    defer back.deinit();
    const row = 128 * 8;
    const pitched = try gpa.alloc(u8, 128 * (row + 24));
    defer gpa.free(pitched);
    for (0..128) |r| @memcpy(pitched[r * (row + 24) ..][0..row], bc1[r * row ..][0..row]);
    const pixels = try gpa.alloc(pf.RGBA8U, dims.size());
    defer gpa.free(pixels);
    try decodeSurfaceInto(pf.RGBA8U, .bc1_rgba_unorm, dims, pitched, pixels, .{ .pitch = row + 24 });
    try testing.expectEqualSlices(pf.RGBA8U, back.data, pixels);
    try testing.expectError(error.DestinationTooSmall, decodeSurfaceInto(pf.RGBA8U, .bc1_rgba_unorm, dims, &bc1, pixels[1..], .{}));
}

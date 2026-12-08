//! KTX2 files in any format with a `VkFormat`. Reads zstd and zlib, writes plain or zlib, no Basis.

const std = @import("std");
const container = @import("../container.zig");
const Error = container.Error;
const flate = std.compress.flate;
const zstd = std.compress.zstd;

const Codecs = @import("../codecs.zig").Codecs;
const fmt = @import("../core/format.zig");
const Format = fmt.Format;
const tex = @import("../core/texture.zig");
const Shape = tex.Shape;
const Texture = tex.Texture;
const max_levels = tex.max_levels;

/// What every KTX2 file starts with: «KTX 20», then line ending checks.
pub const identifier = [12]u8{ 0xAB, 'K', 'T', 'X', ' ', '2', '0', 0xBB, '\r', '\n', 0x1A, '\n' };
/// The identifier, header and index, before the level index.
const header_size = 80;

const Supercompression = enum(u32) {
    none = 0,
    basis_lz = 1,
    zstd = 2,
    zlib = 3,
    _,
};

/// The texture, level major, pointing into `bytes` unless supercompressed. Call `deinit` on it.
pub fn parse(allocator: std.mem.Allocator, bytes: []const u8, options: container.ReadOptions) Error!Texture {
    if (bytes.len < header_size or !std.mem.eql(u8, bytes[0..12], &identifier)) return error.InvalidImage;
    const format = Format.fromVulkan(int(u32, bytes, 12)) orelse return error.UnsupportedFormat;
    const width = int(u32, bytes, 20);
    const height = int(u32, bytes, 24);
    const depth = int(u32, bytes, 28);
    const layers = int(u32, bytes, 32);
    const faces = int(u32, bytes, 36);
    const levels = int(u32, bytes, 40);
    const scheme: Supercompression = @fromBackingInt(int(u32, bytes, 44));
    const dfd_at = int(u32, bytes, 48);
    const dfd_len = int(u32, bytes, 52);

    switch (scheme) {
        .none, .zstd, .zlib => {},
        .basis_lz => return error.UnsupportedFormat,
        _ => return error.InvalidImage,
    }
    if (faces != 1 and faces != 6) return error.InvalidImage;
    if (height == 0 and depth != 0) return error.InvalidImage;
    var s: Shape = .{
        .format = format,
        .width = width,
        .height = @max(height, 1),
        .depth = @max(depth, 1),
        // 0 asks for mips to be made at load, but only the top's stored
        .levels = @max(levels, 1),
        .layers = @max(layers, 1),
        .dimension = if (height == 0) .texture1d else if (depth != 0) .texture3d else .texture2d,
        .cube = faces == 6,
    };
    try container.checkShape(s, options);
    // The flags byte of the descriptor's model word
    if (dfd_len >= 16 and dfd_at <= bytes.len and bytes.len - dfd_at >= 16 and bytes[dfd_at + 15] & 1 != 0) s.alpha = .premultiplied;

    if ((bytes.len - header_size) / 24 < s.levels) return error.InvalidImage;
    var stored: [max_levels][]const u8 = undefined;
    var offsets: [max_levels]usize = undefined;
    for (0..s.levels) |level| {
        const entry = header_size + level * 24;
        const offset = int(u64, bytes, entry);
        const len = int(u64, bytes, entry + 8);
        if (offset > bytes.len or len > bytes.len - offset) return error.InvalidImage;
        stored[level] = bytes[@intCast(offset)..][0..@intCast(len)];
        offsets[level] = @intCast(offset);
        const size = s.levelSize(@intCast(level));
        if ((if (scheme == .none) len else int(u64, bytes, entry + 16)) != size) return error.InvalidImage;
    }
    if (scheme == .none) return Texture.levelsAt(s, bytes, offsets[0..s.levels]) catch error.InvalidImage;

    var texture = Texture.alloc(allocator, s, .level_major) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidImage,
    };
    errdefer texture.deinit();
    for (0..s.levels) |level| try decompress(allocator, scheme, stored[level], @constCast(texture.levelData(@intCast(level)) catch unreachable));
    return texture;
}

fn int(comptime T: type, bytes: []const u8, at: usize) T {
    return std.mem.readInt(T, bytes[at..][0..@sizeOf(T)], .little);
}

/// Exactly `out.len` bytes from `data`.
fn decompress(allocator: std.mem.Allocator, scheme: Supercompression, data: []const u8, out: []u8) Error!void {
    var in: std.Io.Reader = .fixed(data);
    if (scheme == .zlib) {
        const window = try allocator.alloc(u8, flate.max_window_len);
        defer allocator.free(window);
        var decompressor: flate.Decompress = .init(&in, .zlib, window);
        decompressor.reader.readSliceAll(out) catch return error.InvalidImage;
        return;
    }
    // A frame's window is at most its size, and the level's
    const window_len: u32 = @intCast(@max(zstd.default_window_len, @min(out.len, 1 << 30)));
    const buffer = try allocator.alloc(u8, window_len + zstd.block_size_max);
    defer allocator.free(buffer);
    var decompressor: zstd.Decompress = .init(&in, buffer, .{ .window_len = window_len });
    decompressor.reader.readSliceAll(out) catch return error.InvalidImage;
}

pub const WriteOptions = struct {
    /// zlib on each level. zstd isn't offered, as Zig has no zstd compressor.
    supercompression: enum { none, zlib } = .none,
};

pub const WriteError = Error || std.Io.Writer.Error;

/// Writes `texture` as a KTX2 file, in either order.
pub fn write(allocator: std.mem.Allocator, writer: *std.Io.Writer, texture: Texture, options: WriteOptions) WriteError!void {
    const s = texture.shape;
    const vulkan = s.format.toVulkan() orelse return error.UnsupportedFormat;
    if (!describable(s.format)) return error.UnsupportedFormat;

    var zipped: [max_levels][]u8 = @splat(&.{});
    defer for (zipped[0..s.levels]) |z| allocator.free(z);
    var stored_len: [max_levels]usize = undefined;
    for (0..s.levels) |l| stored_len[l] = s.levelSize(@intCast(l));
    if (options.supercompression == .zlib) {
        const window = try allocator.alloc(u8, flate.max_window_len);
        defer allocator.free(window);
        const compressor = try allocator.create(flate.Compress);
        defer allocator.destroy(compressor);
        for (zipped[0..s.levels], stored_len[0..s.levels], 0..) |*z, *len, l| {
            var out: std.Io.Writer.Allocating = try .initCapacity(allocator, len.* / 2 + 64);
            defer out.deinit();
            compressor.* = try .init(&out.writer, window, .zlib, .default);
            try writeLevel(&compressor.writer, texture, @intCast(l));
            try compressor.finish();
            z.* = try out.toOwnedSlice();
            len.* = z.len;
        }
    }

    // The descriptor and the writer's name follow the level index, then levels smallest first
    const dfd_at = header_size + 24 * s.levels;
    const dfd_len = dfdSize(s.format);
    const kvd_at = dfd_at + dfd_len;
    const kvd_len = std.mem.alignForward(u32, 4 + writer_key.len, 4);
    const block_bytes = s.format.block().bytes;
    // lcm(block size, 4) apart unless supercompressed
    const alignment: usize = if (options.supercompression == .none) block_bytes * 4 / std.math.gcd(block_bytes, 4) else 1;
    var offsets: [max_levels]usize = undefined;
    var end: usize = kvd_at + kvd_len;
    var level = s.levels;
    while (level > 0) {
        level -= 1;
        end = std.mem.alignForwardAnyAlign(usize, end, alignment);
        offsets[level] = end;
        end += stored_len[level];
    }

    try writer.writeAll(&identifier);
    const header = [_]u32{
        vulkan,
        typeSize(s.format),
        s.width,
        if (s.dimension == .texture1d) 0 else s.height,
        if (s.dimension == .texture3d) s.depth else 0,
        if (s.layers > 1) s.layers else 0,
        if (s.cube) 6 else 1,
        s.levels,
        if (options.supercompression == .zlib) @backingInt(Supercompression.zlib) else 0,
        dfd_at,
        dfd_len,
        kvd_at,
        kvd_len,
    };
    for (header) |v| try writer.writeInt(u32, v, .little);
    // No supercompression global data
    try writer.writeInt(u64, 0, .little);
    try writer.writeInt(u64, 0, .little);
    for (0..s.levels) |l| {
        try writer.writeInt(u64, offsets[l], .little);
        try writer.writeInt(u64, stored_len[l], .little);
        try writer.writeInt(u64, s.levelSize(@intCast(l)), .little);
    }
    try writeDfd(writer, s.format, s.alpha == .premultiplied);
    try writer.writeInt(u32, writer_key.len, .little);
    try writer.writeAll(writer_key);
    try writer.splatByteAll(0, kvd_len - 4 - writer_key.len);

    var written: usize = kvd_at + kvd_len;
    level = s.levels;
    while (level > 0) {
        level -= 1;
        try writer.splatByteAll(0, offsets[level] - written);
        if (options.supercompression == .zlib) try writer.writeAll(zipped[level]) else try writeLevel(writer, texture, level);
        written = offsets[level] + stored_len[level];
    }
}

/// Every item at `level`, item after item.
fn writeLevel(writer: *std.Io.Writer, texture: Texture, level: u32) std.Io.Writer.Error!void {
    for (0..texture.shape.items()) |item| try writer.writeAll(texture.surface(item, level) catch unreachable);
}

const writer_key = "KTXwriter\x00texzel\x00";

/// Whether a data format descriptor can say what `format` is: not integers, depth or video.
fn describable(format: Format) bool {
    const i = format.info();
    if (i.numeric == .uint or i.numeric == .sint) return false;
    return switch (i.layout) {
        .unpacked => |u| std.mem.findScalar(u8, u.channels, 'x') == null,
        .packed_, .shared_exponent => true,
        .blocks => i.codec != null,
    };
}

/// The header's typeSize: bytes per channel, per packed texel, or 1 for blocks.
fn typeSize(format: Format) u32 {
    return switch (format.info().layout) {
        .unpacked => |u| u.bytes,
        .packed_, .shared_exponent => format.block().bytes,
        .blocks => 1,
    };
}

/// Block compression schemes, as dfdutils describes them.
const Scheme = enum {
    bc1_rgb,
    bc1_rgba,
    bc2,
    bc3,
    bc4,
    bc5,
    bc6h,
    bc7,
    etc2_rgb,
    etc2_rgba1,
    etc2_rgba,
    eac_r11,
    eac_rg11,
    astc,

    fn of(format: Format) Scheme {
        return switch (format.codec().?) {
            .bc1 => if (format == .bc1_rgb_unorm or format == .bc1_rgb_srgb) .bc1_rgb else .bc1_rgba,
            .bc2 => .bc2,
            .bc3 => .bc3,
            .bc4, .bc4_snorm => .bc4,
            .bc5, .bc5_snorm => .bc5,
            .bc6 => .bc6h,
            .bc7 => .bc7,
            .etc1, .etc2_rgb => .etc2_rgb,
            .etc2_rgba1 => .etc2_rgba1,
            .etc2_rgba => .etc2_rgba,
            .eac_r11, .eac_r11_snorm => .eac_r11,
            .eac_rg11, .eac_rg11_snorm => .eac_rg11,
            else => .astc,
        };
    }

    fn model(self: Scheme) u8 {
        return switch (self) {
            .bc1_rgb, .bc1_rgba => 128,
            .bc2 => 129,
            .bc3 => 130,
            .bc4 => 131,
            .bc5 => 132,
            .bc6h => 133,
            .bc7 => 134,
            .etc2_rgb, .etc2_rgba1, .etc2_rgba, .eac_r11, .eac_rg11 => 161,
            .astc => 162,
        };
    }

    /// Each sample's channel, bit offset and length.
    fn samples(self: Scheme) []const [3]u8 {
        return switch (self) {
            .bc1_rgb, .bc4 => &.{.{ 0, 0, 64 }},
            .bc1_rgba => &.{.{ 1, 0, 64 }},
            .bc2, .bc3 => &.{ .{ 15, 0, 64 }, .{ 0, 64, 64 } },
            .bc5, .eac_rg11 => &.{ .{ 0, 0, 64 }, .{ 1, 64, 64 } },
            .bc6h, .bc7, .astc => &.{.{ 0, 0, 128 }},
            .etc2_rgb => &.{.{ 2, 0, 64 }},
            .etc2_rgba1 => &.{ .{ 2, 0, 64 }, .{ 15, 0, 64 } },
            .etc2_rgba => &.{ .{ 15, 0, 64 }, .{ 2, 64, 64 } },
            .eac_r11 => &.{.{ 0, 0, 64 }},
        };
    }
};

fn sampleCount(format: Format) u32 {
    return switch (format.info().layout) {
        .unpacked => |u| @intCast(u.channels.len),
        .packed_ => |p| @intCast(p.bits.len),
        .shared_exponent => 6,
        .blocks => @intCast(Scheme.of(format).samples().len),
    };
}

/// The descriptor's size, with its leading total.
fn dfdSize(format: Format) u32 {
    return 4 + 24 + 16 * sampleCount(format);
}

/// The data format descriptor for `format`: one basic block, as dfdutils' createDFD* make them.
fn writeDfd(w: *std.Io.Writer, format: Format, premultiplied: bool) std.Io.Writer.Error!void {
    const i = format.info();
    const n = sampleCount(format);
    const b = format.block();
    try w.writeInt(u32, dfdSize(format), .little);
    // Khronos, basic format, then version 2 and the block's size
    try w.writeInt(u32, 0, .little);
    try w.writeInt(u32, 2 | ((24 + 16 * n) << 16), .little);
    const model: u32 = if (i.layout == .blocks) Scheme.of(format).model() else 1;
    const transfer: u32 = if (i.numeric == .srgb) 2 else 1;
    // BT.709 primaries
    try w.writeInt(u32, model | (1 << 8) | (transfer << 16) | (@as(u32, @intFromBool(premultiplied)) << 24), .little);
    try w.writeInt(u32, @as(u32, b.width - 1) | (@as(u32, b.height - 1) << 8), .little);
    try w.writeInt(u32, b.bytes, .little);
    try w.writeInt(u32, 0, .little);

    switch (i.layout) {
        .unpacked => |u| for (u.channels, 0..) |channel, c| {
            const bits = 8 * @as(u32, u.bytes);
            try sample(w, flagged(channelId(channel), i.numeric), bits, @intCast(bits * c), limits(bits, i.numeric));
        },
        .packed_ => |p| {
            var offset: u32 = 0;
            for (p.bits, p.channels) |bits, channel| {
                try sample(w, flagged(channelId(channel), i.numeric), bits, offset, limits(bits, i.numeric));
                offset += bits;
            }
        },
        .shared_exponent => for (0..3) |c| {
            // Each mantissa, then the exponent it shares
            try sample(w, @intCast(c), 9, @intCast(9 * c), .{ 0, 8448 });
            try sample(w, @as(u32, @intCast(c)) | exponent, 5, 27, .{ 15, 31 });
        },
        .blocks => for (Scheme.of(format).samples()) |s| {
            const range: [2]u32 = switch (i.numeric) {
                .snorm => .{ 0x80000000, 0x7FFFFFFF },
                .sfloat => .{ @bitCast(@as(f32, -1)), @bitCast(@as(f32, 1)) },
                .ufloat => .{ 0, @bitCast(@as(f32, 1)) },
                else => .{ 0, 0xFFFFFFFF },
            };
            try sample(w, flagged(s[0], i.numeric), s[2], s[1], range);
        },
    }
}

const linear: u32 = 0x10;
const exponent: u32 = 0x20;
const signed: u32 = 0x40;
const float: u32 = 0x80;

/// The descriptor's channel numbers: red, green and blue are 0 to 2, alpha 15.
fn channelId(channel: u8) u8 {
    return switch (channel) {
        'r' => 0,
        'g' => 1,
        'b' => 2,
        else => 15,
    };
}

/// A channel with its qualifiers.
fn flagged(channel: u8, numeric: fmt.Numeric) u32 {
    return @as(u32, channel) | switch (numeric) {
        .snorm => signed,
        .sfloat => float | signed,
        .ufloat => float,
        // sRGB alpha stays linear
        .srgb => if (channel == 15) linear else 0,
        else => 0,
    };
}

/// A channel's lowest and highest values, for uncompressed formats.
fn limits(bits: u32, numeric: fmt.Numeric) [2]u32 {
    return switch (numeric) {
        .snorm => blk: {
            const upper = (@as(u32, 1) << @intCast(bits - 1)) - 1;
            break :blk .{ ~upper +% 1, upper };
        },
        .sfloat => .{ @bitCast(@as(f32, -1)), @bitCast(@as(f32, 1)) },
        .ufloat => .{ 0, @bitCast(@as(f32, 1)) },
        else => .{ 0, if (bits >= 32) 0xFFFFFFFF else (@as(u32, 1) << @intCast(bits)) - 1 },
    };
}

fn sample(w: *std.Io.Writer, channel: u32, bits: u32, offset: u32, range: [2]u32) std.Io.Writer.Error!void {
    try w.writeInt(u32, offset | ((bits - 1) << 16) | (channel << 24), .little);
    // Sample position
    try w.writeInt(u32, 0, .little);
    try w.writeInt(u32, range[0], .little);
    try w.writeInt(u32, range[1], .little);
}

const testing = std.testing;

/// Writes `s` with each byte of its data set to its index, and parses it back.
fn roundTrip(s: Shape, options: WriteOptions, file: *std.Io.Writer.Allocating) !Texture {
    const data = try testing.allocator.alloc(u8, s.dataSize());
    defer testing.allocator.free(data);
    for (data, 0..) |*b, n| b.* = @truncate(n * 7);
    try write(testing.allocator, &file.writer, try Texture.view(s, .level_major, data), options);
    var t = try parse(testing.allocator, file.written(), .{});
    errdefer t.deinit();
    var at: usize = 0;
    for (0..s.levels) |l| {
        const level = try t.levelData(@intCast(l));
        try testing.expectEqualSlices(u8, data[at..][0..level.len], level);
        at += level.len;
    }
    try testing.expectEqual(data.len, at);
    try testing.expectEqualDeep(s, t.shape);
    return t;
}

test "mips are stored smallest first, each aligned, and found again" {
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    // 3 byte texels, so levels sit 12 bytes apart
    const s: Shape = .{ .format = .r8g8b8_unorm, .width = 5, .height = 3, .levels = 3 };
    var t = try roundTrip(s, .{}, &file);
    defer t.deinit();
    const bytes = file.written();
    var previous: u64 = std.math.maxInt(u64);
    for (0..3) |level| {
        const offset = int(u64, bytes, header_size + level * 24);
        try testing.expectEqual(0, offset % 12);
        try testing.expect(offset < previous);
        previous = offset;
    }
    // typeSize is a channel's bytes
    try testing.expectEqual(1, int(u32, bytes, 16));
}

test "cubes, arrays, volumes and 1D lay out their parts" {
    {
        var file: std.Io.Writer.Allocating = .init(testing.allocator);
        defer file.deinit();
        const s: Shape = .{ .format = .bc7_srgb, .width = 8, .height = 8, .levels = 2, .layers = 2, .cube = true, .alpha = .premultiplied };
        var t = try roundTrip(s, .{}, &file);
        defer t.deinit();
        // 12 faces of 4 blocks, then of 1
        try testing.expectEqual(12 * 64, (try t.levelData(0)).len);
        try testing.expectEqual(12 * 16, (try t.levelData(1)).len);
        try testing.expectEqual(16, (try t.surface(11, 1)).len);
        try testing.expectEqual((try t.levelData(1))[11 * 16 ..].ptr, (try t.surface(11, 1)).ptr);
        try testing.expectError(error.OutOfRange, t.surface(12, 0));
    }
    {
        var file: std.Io.Writer.Allocating = .init(testing.allocator);
        defer file.deinit();
        const s: Shape = .{ .format = .r16g16b16a16_sfloat, .width = 4, .height = 2, .depth = 4, .levels = 3, .dimension = .texture3d };
        var t = try roundTrip(s, .{}, &file);
        defer t.deinit();
        try testing.expectEqual(4 * 2 * 4 * 8, (try t.levelData(0)).len);
        try testing.expectEqual(2 * 1 * 2 * 8, (try t.levelData(1)).len);
    }
    {
        var file: std.Io.Writer.Allocating = .init(testing.allocator);
        defer file.deinit();
        const s: Shape = .{ .format = .r8_unorm, .width = 16, .levels = 5, .dimension = .texture1d };
        var t = try roundTrip(s, .{}, &file);
        defer t.deinit();
        // Height 0 marks 1D
        try testing.expectEqual(0, int(u32, file.written(), 24));
    }
}

test "item major textures are written level by level" {
    const s: Shape = .{ .format = .r8_unorm, .width = 2, .height = 1, .levels = 2, .layers = 2 };
    // Both levels of layer 0, then of layer 1
    const by_item = [_]u8{ 0, 1, 2, 10, 11, 12 };
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    try write(testing.allocator, &file.writer, try Texture.view(s, .item_major, &by_item), .{});
    var t = try parse(testing.allocator, file.written(), .{});
    defer t.deinit();
    try testing.expectEqualSlices(u8, &.{ 0, 1, 10, 11 }, try t.levelData(0));
    try testing.expectEqualSlices(u8, &.{ 2, 12 }, try t.levelData(1));
}

test "zlib levels read back" {
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    const s: Shape = .{ .format = .astc_6x6_srgb, .width = 40, .height = 30, .levels = 6 };
    var t = try roundTrip(s, .{ .supercompression = .zlib }, &file);
    defer t.deinit();
    try testing.expect(t.allocator != null);
    try testing.expectEqual(3, int(u32, file.written(), 44));
}

test "zstd levels read back" {
    // A 16 by 16 RGBA8 level as `roundTrip` fills it, compressed by python-zstandard
    const frame = try @import("../testing.zig").readResource("files/level_16x16_rgba8.zst");
    defer testing.allocator.free(frame);
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    var plain = try roundTrip(.{ .format = .r8g8b8a8_unorm, .width = 16, .height = 16 }, .{}, &file);
    defer plain.deinit();
    // Swap the one level for the frame
    const offset: usize = @intCast(int(u64, file.written(), header_size));
    const bytes = try std.mem.concat(testing.allocator, u8, &.{ file.written()[0..offset], frame });
    defer testing.allocator.free(bytes);
    std.mem.writeInt(u32, bytes[44..48], 2, .little);
    std.mem.writeInt(u64, bytes[header_size + 8 ..][0..8], frame.len, .little);
    var t = try parse(testing.allocator, bytes, .{});
    defer t.deinit();
    try testing.expectEqualSlices(u8, try plain.levelData(0), try t.levelData(0));
}

test "descriptors match dfdutils" {
    const cases = [_]struct { Format, []const u32 }{
        .{ .r8g8b8a8_srgb, &.{ 92, 0, 2 | (88 << 16), 1 | (1 << 8) | (2 << 16), 0, 4, 0, 0x00070000, 0, 0, 255, 0x01070008, 0, 0, 255, 0x02070010, 0, 0, 255, 0x1F070018, 0, 0, 255 } },
        .{ .b8g8r8_unorm, &.{ 76, 0, 2 | (72 << 16), 1 | (1 << 8) | (1 << 16), 0, 3, 0, 0x02070000, 0, 0, 255, 0x01070008, 0, 0, 255, 0x00070010, 0, 0, 255 } },
        .{ .r16g16_sfloat, &.{ 60, 0, 2 | (56 << 16), 1 | (1 << 8) | (1 << 16), 0, 4, 0, 0xC00F0000, 0, 0xBF800000, 0x3F800000, 0xC10F0010, 0, 0xBF800000, 0x3F800000 } },
        .{ .r8_snorm, &.{ 44, 0, 2 | (40 << 16), 1 | (1 << 8) | (1 << 16), 0, 1, 0, 0x40070000, 0, 0xFFFFFF81, 127 } },
        .{ .r5g6b5_unorm, &.{ 76, 0, 2 | (72 << 16), 1 | (1 << 8) | (1 << 16), 0, 2, 0, 0x02040000, 0, 0, 31, 0x01050005, 0, 0, 63, 0x0004000B, 0, 0, 31 } },
        .{ .e5b9g9r9_ufloat, &.{ 124, 0, 2 | (120 << 16), 1 | (1 << 8) | (1 << 16), 0, 4, 0, 0x00080000, 0, 0, 8448, 0x2004001B, 0, 15, 31, 0x01080009, 0, 0, 8448, 0x2104001B, 0, 15, 31, 0x02080012, 0, 0, 8448, 0x2204001B, 0, 15, 31 } },
        .{ .bc3_srgb, &.{ 60, 0, 2 | (56 << 16), 130 | (1 << 8) | (2 << 16), 0x0303, 16, 0, 0x1F3F0000, 0, 0, 0xFFFFFFFF, 0x003F0040, 0, 0, 0xFFFFFFFF } },
        .{ .eac_r11_snorm, &.{ 44, 0, 2 | (40 << 16), 161 | (1 << 8) | (1 << 16), 0x0303, 8, 0, 0x403F0000, 0, 0x80000000, 0x7FFFFFFF } },
        .{ .astc_10x6_sfloat, &.{ 44, 0, 2 | (40 << 16), 162 | (1 << 8) | (1 << 16), 0x0509, 16, 0, 0xC07F0000, 0, 0xBF800000, 0x3F800000 } },
    };
    for (cases) |case| {
        var out: std.Io.Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        try writeDfd(&out.writer, case[0], false);
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(case[1]), out.written());
    }
}

test "files that aren't whole, aren't KTX2 or hold Basis are refused" {
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    var t = try roundTrip(.{ .format = .bc1_rgb_unorm, .width = 8, .height = 8, .levels = 2 }, .{}, &file);
    t.deinit();
    const bytes = file.written();
    // The data's last, so any cut short of it is noticed
    for (0..bytes.len) |len| {
        if (parse(testing.allocator, bytes[0..len], .{})) |cut| {
            var c = cut;
            c.deinit();
            return error.TestUnexpectedResult;
        } else |_| {}
    }
    const wrong = try testing.allocator.dupe(u8, bytes);
    defer testing.allocator.free(wrong);
    wrong[1] = 'X';
    try testing.expectError(error.InvalidImage, parse(testing.allocator, wrong, .{}));
    wrong[1] = 'K';
    std.mem.writeInt(u32, wrong[44..48], 1, .little);
    try testing.expectError(error.UnsupportedFormat, parse(testing.allocator, wrong, .{}));
    std.mem.writeInt(u32, wrong[44..48], 0, .little);
    std.mem.writeInt(u32, wrong[12..16], 0, .little);
    try testing.expectError(error.UnsupportedFormat, parse(testing.allocator, wrong, .{}));
}

test "formats a descriptor can't say aren't written" {
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    const data: [4]u8 = @splat(0);
    inline for (.{ Format.r32_uint, Format.d32_sfloat, Format.b8g8r8x8_unorm }) |f| {
        try testing.expectError(error.UnsupportedFormat, write(testing.allocator, &file.writer, try Texture.view(.{ .format = f, .width = 1 }, .level_major, &data), .{}));
    }
}

//! TGA: true color, gray and color mapped, raw or RLE, from any corner. Writes 24 bit, or 32 with alpha.

const std = @import("std");

const RawImageData = @import("../core/raw_image_data.zig").RawImageData;
const RGBA8U = @import("../pixel_formats.zig").RGBA8U;

pub const Error = error{
    OutOfMemory,
    /// Not a TGA file, or one that's cut short or doesn't add up
    InvalidImage,
    /// Wider or taller than `ReadOptions.max_side`
    TooBig,
};

pub const ReadOptions = struct {
    /// Bigger files are refused before decoding, so a bad one can't ask for gigabytes
    max_side: u32 = 16384,
};

pub const WriteOptions = struct {
    /// Run length encoded, smaller for flat images and never much bigger
    rle: bool = true,
};

const Kind = enum { color_mapped, true_color, gray };

const Header = struct {
    id_len: u8,
    has_map: bool,
    kind: Kind,
    rle: bool,
    map_first: u16,
    map_len: u16,
    map_bits: u8,
    width: u16,
    height: u16,
    bits: u8,
    descriptor: u8,

    /// `null` unless it's a header that makes sense, as TGA has no magic to check.
    fn parse(bytes: []const u8) ?Header {
        if (bytes.len < 18) return null;
        const image_type = bytes[2];
        const header: Header = .{
            .id_len = bytes[0],
            .has_map = bytes[1] == 1,
            .kind = switch (image_type & 7) {
                1 => .color_mapped,
                2 => .true_color,
                3 => .gray,
                else => return null,
            },
            .rle = image_type & 8 != 0,
            .map_first = std.mem.readInt(u16, bytes[3..5], .little),
            .map_len = std.mem.readInt(u16, bytes[5..7], .little),
            .map_bits = bytes[7],
            .width = std.mem.readInt(u16, bytes[12..14], .little),
            .height = std.mem.readInt(u16, bytes[14..16], .little),
            .bits = bytes[16],
            .descriptor = bytes[17],
        };
        if (bytes[1] > 1 or image_type & ~@as(u8, 0b1011) != 0) return null;
        if (header.width == 0 or header.height == 0) return null;
        if (header.has_map and !trueColorBits(header.map_bits)) return null;
        const bits_ok = switch (header.kind) {
            .color_mapped => header.has_map and (header.bits == 8 or header.bits == 16),
            .true_color => trueColorBits(header.bits),
            .gray => header.bits == 8 or header.bits == 16,
        };
        return if (bits_ok) header else null;
    }

    fn trueColorBits(bits: u8) bool {
        return bits == 15 or bits == 16 or bits == 24 or bits == 32;
    }
};

/// Whether `bytes` start with a TGA header that makes sense.
pub fn looksLike(bytes: []const u8) bool {
    return Header.parse(bytes) != null;
}

/// A TGA file's image as RGBA. 15 and 16 bit ones are opaque, and 32 bit ones with alpha all 0 are too,
/// as most writers leave it unset. Call `deinit` on it.
pub fn decode(gpa: std.mem.Allocator, bytes: []const u8, options: ReadOptions) Error!*RawImageData(RGBA8U) {
    const header = Header.parse(bytes) orelse return error.InvalidImage;
    if (header.width > options.max_side or header.height > options.max_side) return error.TooBig;
    var at: usize = 18 + @as(usize, header.id_len);

    const map_entry = (@as(usize, header.map_bits) + 7) / 8;
    const map_bytes = if (header.has_map) map_entry * header.map_len else 0;
    if (bytes.len < at or bytes.len - at < map_bytes) return error.InvalidImage;
    const map = bytes[at..][0..map_bytes];
    at += map_bytes;

    const image = try RawImageData(RGBA8U).init(gpa, .{ .width = header.width, .height = header.height });
    errdefer image.deinit();
    const size = (@as(usize, header.bits) + 7) / 8;
    const total = image.data.len;
    // Bit 4 is right to left, bit 5 top down
    const right_to_left = header.descriptor & 0x10 != 0;
    const top_down = header.descriptor & 0x20 != 0;

    var n: usize = 0;
    var any_alpha = false;
    while (n < total) {
        var count: usize = 1;
        var repeat = false;
        if (header.rle) {
            if (at >= bytes.len) return error.InvalidImage;
            count = @min((bytes[at] & 0x7f) + 1, total - n);
            repeat = bytes[at] & 0x80 != 0;
            at += 1;
        }
        const need = if (repeat) size else size * count;
        if (bytes.len - at < need) return error.InvalidImage;
        for (0..count) |i| {
            const raw = bytes[at + (if (repeat) 0 else i * size) ..][0..size];
            const p = texel(header, map, raw);
            any_alpha = any_alpha or p.a != 0;
            const fx = (n + i) % header.width;
            const fy = (n + i) / header.width;
            const x = if (right_to_left) header.width - 1 - fx else fx;
            const y = if (top_down) fy else header.height - 1 - fy;
            image.data[y * header.width + x] = p;
        }
        at += need;
        n += count;
    }
    if (!any_alpha) for (image.data) |*p| {
        p.a = 255;
    };
    return image;
}

fn texel(header: Header, map: []const u8, raw: []const u8) RGBA8U {
    return switch (header.kind) {
        .gray => .{ .r = raw[0], .g = raw[0], .b = raw[0], .a = if (header.bits == 16) raw[1] else 255 },
        .true_color => color(raw, header.bits),
        .color_mapped => {
            const index: usize = if (header.bits == 16) std.mem.readInt(u16, raw[0..2], .little) else raw[0];
            const entry = (@as(usize, header.map_bits) + 7) / 8;
            if (index < header.map_first or index - header.map_first >= map.len / entry) return .{};
            return color(map[(index - header.map_first) * entry ..][0..entry], header.map_bits);
        },
    };
}

/// A BGR(A) color of 15 to 32 bits.
fn color(raw: []const u8, bits: u8) RGBA8U {
    return switch (bits) {
        15, 16 => {
            const v = std.mem.readInt(u16, raw[0..2], .little);
            return .{ .r = widen5(v >> 10), .g = widen5(v >> 5), .b = widen5(v) };
        },
        24 => .{ .r = raw[2], .g = raw[1], .b = raw[0] },
        else => .{ .r = raw[2], .g = raw[1], .b = raw[0], .a = raw[3] },
    };
}

fn widen5(v: u16) u8 {
    const five: u8 = @intCast(v & 31);
    return (five << 3) | (five >> 2);
}

/// A TGA file of `image`, top row first: 24 bit if it's opaque, else 32 bit. The caller owns it.
pub fn encode(gpa: std.mem.Allocator, image: *const RawImageData(RGBA8U), options: WriteOptions) Error![]u8 {
    const width = image.dimensions.width;
    const height = image.dimensions.height;
    if (width == 0 or height == 0 or width > std.math.maxInt(u16) or height > std.math.maxInt(u16)) return error.InvalidImage;
    var alpha = false;
    for (image.data) |p| alpha = alpha or p.a != 255;
    const size: usize = if (alpha) 4 else 3;

    var out: std.Io.Writer.Allocating = try .initCapacity(gpa, 18 + image.data.len * size + 26);
    defer out.deinit();
    write(&out.writer, image, alpha, options) catch return error.OutOfMemory;
    return out.toOwnedSlice() catch error.OutOfMemory;
}

fn write(w: *std.Io.Writer, image: *const RawImageData(RGBA8U), alpha: bool, options: WriteOptions) std.Io.Writer.Error!void {
    const width = image.dimensions.width;
    try w.writeAll(&.{ 0, 0, if (options.rle) 10 else 2 });
    // No color map, and an origin of 0, 0
    try w.splatByteAll(0, 9);
    try w.writeInt(u16, @intCast(width), .little);
    try w.writeInt(u16, @intCast(image.dimensions.height), .little);
    // Top down, with the count of alpha bits
    try w.writeAll(&.{ if (alpha) 32 else 24, if (alpha) 0x28 else 0x20 });

    for (0..image.dimensions.height) |y| {
        const row = image.data[y * width ..][0..width];
        if (!options.rle) {
            for (row) |p| try pixel(w, p, alpha);
            continue;
        }
        // Packets stay within a row, as TGA 2.0 asks
        var i: usize = 0;
        while (i < row.len) {
            const run = runAt(row, i);
            if (run >= 2) {
                try w.writeByte(0x80 | @as(u8, @intCast(run - 1)));
                try pixel(w, row[i], alpha);
                i += run;
                continue;
            }
            var end = i + 1;
            while (end < row.len and end - i < 128 and runAt(row, end) < 2) end += 1;
            try w.writeByte(@intCast(end - i - 1));
            for (row[i..end]) |p| try pixel(w, p, alpha);
            i = end;
        }
    }
    // The TGA 2.0 footer, with no extension or developer areas
    try w.splatByteAll(0, 8);
    try w.writeAll("TRUEVISION-XFILE.\x00");
}

fn pixel(w: *std.Io.Writer, p: RGBA8U, alpha: bool) std.Io.Writer.Error!void {
    if (alpha) try w.writeAll(&.{ p.b, p.g, p.r, p.a }) else try w.writeAll(&.{ p.b, p.g, p.r });
}

fn runAt(row: []const RGBA8U, i: usize) usize {
    var end = i + 1;
    while (end < row.len and end - i < 128 and std.meta.eql(row[end], row[i])) end += 1;
    return end - i;
}

const testing = std.testing;

test "every kind reads back" {
    var pixels: [131 * 3]RGBA8U = undefined;
    // Runs longer than a packet, runs of 2, and bits with none
    for (&pixels, 0..) |*p, i| {
        const v: u8 = if (i < 200) 9 else if (i % 4 < 2) 50 else @intCast(i % 256);
        p.* = .{ .r = v, .g = v +% 1, .b = v +% 2 };
    }
    for ([_]bool{ false, true }) |alpha| for ([_]bool{ false, true }) |rle| {
        if (alpha) pixels[5].a = 0;
        const image = try RawImageData(RGBA8U).initFromBuffer(testing.allocator, .{ .width = 131, .height = 3 }, std.mem.sliceAsBytes(&pixels));
        defer image.deinit();
        const file = try encode(testing.allocator, image, .{ .rle = rle });
        defer testing.allocator.free(file);
        try testing.expect(looksLike(file));
        if (rle) try testing.expect(file.len < 18 + pixels.len * 3);
        const back = try decode(testing.allocator, file, .{});
        defer back.deinit();
        try testing.expectEqualSlices(RGBA8U, &pixels, back.data);
    };
}

test "bottom up, right to left, gray, 16 bit and color mapped" {
    // 2 by 2 gray and alpha from the bottom right corner
    const gray = [_]u8{ 0, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 2, 0, 16, 0x18 } ++ [_]u8{ 1, 10, 2, 20, 3, 30, 4, 40 };
    const a = try decode(testing.allocator, &gray, .{});
    defer a.deinit();
    try testing.expectEqualSlices(u8, &.{ 4, 4, 4, 40, 3, 3, 3, 30, 2, 2, 2, 20, 1, 1, 1, 10 }, a.asBuffer());

    // 1 by 2, 16 bit 5:5:5, top down: red, then green with its top bit set
    const sixteen = [_]u8{ 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 2, 0, 16, 0x20 } ++ [_]u8{ 0x00, 0x7c, 0xe0, 0x83 };
    const b = try decode(testing.allocator, &sixteen, .{});
    defer b.deinit();
    try testing.expectEqualSlices(RGBA8U, &.{ .{ .r = 255 }, .{ .g = 255 } }, b.data);

    // A 24 bit map starting at 5 and an RLE run of its second entry, with an image ID to skip
    const mapped = [_]u8{ 2, 1, 9, 5, 0, 2, 0, 24, 0, 0, 0, 0, 3, 0, 1, 0, 8, 0x20 } ++ [_]u8{ 'h', 'i' } ++ [_]u8{ 1, 2, 3, 4, 5, 6 } ++ [_]u8{ 0x82, 6 };
    const c = try decode(testing.allocator, &mapped, .{});
    defer c.deinit();
    try testing.expectEqualSlices(RGBA8U, &@as([3]RGBA8U, @splat(.{ .r = 6, .g = 5, .b = 4 })), c.data);
}

test "bad files are refused" {
    var pixels = [_]RGBA8U{ .{ .r = 1, .a = 2 }, .{ .r = 1, .a = 2 }, .{ .g = 3, .a = 4 } };
    const image = try RawImageData(RGBA8U).initFromBuffer(testing.allocator, .{ .width = 3, .height = 1 }, std.mem.sliceAsBytes(&pixels));
    defer image.deinit();
    const file = try encode(testing.allocator, image, .{});
    defer testing.allocator.free(file);
    // The footer's not needed
    for (0..file.len - 26) |len| try testing.expectError(error.InvalidImage, decode(testing.allocator, file[0..len], .{}));
    try testing.expectError(error.TooBig, decode(testing.allocator, file, .{ .max_side = 2 }));
    try testing.expect(!looksLike("not an image at all"));
    try testing.expect(!looksLike("\xff\xd8\xff\xe0 JPEG and then some"));
}

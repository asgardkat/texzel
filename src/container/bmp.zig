//! BMP: 1, 4 and 8 bit palettes, RLE4 and RLE8, 16, 24 and 32 bit with or without bitfield masks.
//! Writes 24 bit, or 32 with alpha.

const std = @import("std");

const RawImageData = @import("../core/raw_image_data.zig").RawImageData;
const RGBA8U = @import("../pixel_formats.zig").RGBA8U;

pub const Error = error{
    OutOfMemory,
    /// Not a BMP file, or one that's cut short or doesn't add up
    InvalidImage,
    /// Wider or taller than `ReadOptions.max_side`
    TooBig,
    /// JPEG or PNG inside, or an OS/2 header
    UnsupportedFormat,
};

pub const ReadOptions = struct {
    /// Bigger files are refused before decoding, so a bad one can't ask for gigabytes
    max_side: u32 = 16384,
};

pub fn looksLike(bytes: []const u8) bool {
    return std.mem.startsWith(u8, bytes, "BM");
}

const Compression = enum(u32) {
    rgb = 0,
    rle8 = 1,
    rle4 = 2,
    bitfields = 3,
    alpha_bitfields = 6,
    _,
};

/// One channel's mask, read out as 8 bits.
const Mask = struct {
    mask: u32,
    shift: u5,
    bits: u6,

    fn of(mask: u32) Mask {
        if (mask == 0) return .{ .mask = 0, .shift = 0, .bits = 0 };
        return .{ .mask = mask, .shift = @intCast(@ctz(mask)), .bits = @intCast(@popCount(mask)) };
    }

    fn get(self: Mask, v: u32, empty: u8) u8 {
        if (self.bits == 0) return empty;
        const x = (v & self.mask) >> self.shift;
        if (self.bits >= 8) return @intCast(x >> @intCast(self.bits - 8));
        const max = (@as(u32, 1) << @intCast(self.bits)) - 1;
        return @intCast((x * 255 + max / 2) / max);
    }
};

/// A BMP file's image as RGBA. A 32 bit one whose alpha is all 0 is taken as opaque, as most writers
/// leave it unset. Call `deinit` on it.
pub fn decode(gpa: std.mem.Allocator, bytes: []const u8, options: ReadOptions) Error!*RawImageData(RGBA8U) {
    if (!looksLike(bytes) or bytes.len < 14 + 12) return error.InvalidImage;
    const pixels_at = std.mem.readInt(u32, bytes[10..14], .little);
    const info_size = std.mem.readInt(u32, bytes[14..18], .little);
    if (info_size < 12 or info_size > bytes.len - 14) return error.InvalidImage;
    const info = bytes[14..][0..info_size];

    var width: i64 = undefined;
    var height: i64 = undefined;
    var bpp: u16 = undefined;
    var compression: Compression = .rgb;
    var colors: u32 = 0;
    var masks: [4]u32 = @splat(0);
    var entry_size: usize = 4;
    var after_info: usize = 14 + info_size;
    if (info_size == 12) {
        width = std.mem.readInt(u16, info[4..6], .little);
        height = std.mem.readInt(u16, info[6..8], .little);
        bpp = std.mem.readInt(u16, info[10..12], .little);
        entry_size = 3;
    } else if (info_size == 40 or info_size >= 52) {
        width = std.mem.readInt(i32, info[4..8], .little);
        height = std.mem.readInt(i32, info[8..12], .little);
        bpp = std.mem.readInt(u16, info[14..16], .little);
        compression = @fromBackingInt(std.mem.readInt(u32, info[16..20], .little));
        colors = std.mem.readInt(u32, info[32..36], .little);
        // Masks are in the larger headers, or after the 40 byte one
        if (info_size >= 52) {
            const count: usize = if (info_size >= 56) 4 else 3;
            for (masks[0..count], 0..) |*m, i| m.* = std.mem.readInt(u32, info[40 + i * 4 ..][0..4], .little);
        } else if (compression == .bitfields or compression == .alpha_bitfields) {
            const count: usize = if (compression == .alpha_bitfields) 4 else 3;
            if (bytes.len - after_info < count * 4) return error.InvalidImage;
            for (masks[0..count], 0..) |*m, i| m.* = std.mem.readInt(u32, bytes[after_info + i * 4 ..][0..4], .little);
            after_info += count * 4;
        }
    } else return error.UnsupportedFormat;

    // Negative heights are stored top row first
    const top_down = height < 0;
    if (width <= 0 or height == 0) return error.InvalidImage;
    const w: u32 = std.math.cast(u32, width) orelse return error.TooBig;
    const h: u32 = std.math.cast(u32, @abs(height)) orelse return error.TooBig;
    if (w > options.max_side or h > options.max_side) return error.TooBig;

    switch (compression) {
        .rgb => switch (bpp) {
            1, 4, 8, 24 => {},
            16 => masks = .{ 0x7c00, 0x03e0, 0x001f, 0 },
            32 => masks = .{ 0xff0000, 0xff00, 0xff, 0xff000000 },
            else => return error.InvalidImage,
        },
        .rle8 => if (bpp != 8) return error.InvalidImage,
        .rle4 => if (bpp != 4) return error.InvalidImage,
        .bitfields, .alpha_bitfields => if (bpp != 16 and bpp != 32) return error.InvalidImage,
        _ => return error.UnsupportedFormat,
    }

    var palette: [256]RGBA8U = @splat(.{});
    if (bpp <= 8) {
        const most = @as(u32, 1) << @intCast(bpp);
        const count = if (colors == 0 or colors > most) most else colors;
        if ((bytes.len - after_info) / entry_size < count) return error.InvalidImage;
        for (palette[0..count], 0..) |*p, i| {
            const e = bytes[after_info + i * entry_size ..];
            p.* = .{ .r = e[2], .g = e[1], .b = e[0] };
        }
    }

    const image = try RawImageData(RGBA8U).init(gpa, .{ .width = w, .height = h });
    errdefer image.deinit();
    if (pixels_at > bytes.len) return error.InvalidImage;
    const pixels = bytes[pixels_at..];

    if (compression == .rle8 or compression == .rle4) {
        // Pixels RLE skips over are left as palette entry 0
        const indices = try gpa.alloc(u8, @as(usize, w) * h);
        defer gpa.free(indices);
        @memset(indices, 0);
        try unrle(pixels, compression == .rle4, indices, w, h);
        for (0..h) |file_row| {
            const out = rowOf(image, file_row, top_down);
            for (out, indices[file_row * w ..][0..w]) |*o, i| o.* = palette[i];
        }
        return image;
    }

    const stride = (@as(usize, w) * bpp + 31) / 32 * 4;
    if (pixels.len / stride < h) return error.InvalidImage;
    const channel_masks = [4]Mask{ .of(masks[0]), .of(masks[1]), .of(masks[2]), .of(masks[3]) };
    var any_alpha = false;
    for (0..h) |file_row| {
        const row = pixels[file_row * stride ..][0..stride];
        const out = rowOf(image, file_row, top_down);
        for (out, 0..) |*o, x| o.* = switch (bpp) {
            1, 4, 8 => palette[(row[x * bpp / 8] >> @intCast(8 - bpp - (x * bpp) % 8)) & ((@as(u16, 1) << @intCast(bpp)) - 1)],
            24 => .{ .r = row[x * 3 + 2], .g = row[x * 3 + 1], .b = row[x * 3] },
            else => blk: {
                const v: u32 = if (bpp == 16) std.mem.readInt(u16, row[x * 2 ..][0..2], .little) else std.mem.readInt(u32, row[x * 4 ..][0..4], .little);
                const p: RGBA8U = .{
                    .r = channel_masks[0].get(v, 0),
                    .g = channel_masks[1].get(v, 0),
                    .b = channel_masks[2].get(v, 0),
                    .a = channel_masks[3].get(v, 255),
                };
                any_alpha = any_alpha or p.a != 0;
                break :blk p;
            },
        };
    }
    if (channel_masks[3].bits > 0 and !any_alpha) for (image.data) |*p| {
        p.a = 255;
    };
    return image;
}

/// The image row a file row lands on; files are bottom up unless the height's negative.
fn rowOf(image: *RawImageData(RGBA8U), file_row: usize, top_down: bool) []RGBA8U {
    const h = image.dimensions.height;
    const w = image.dimensions.width;
    const y = if (top_down) file_row else h - 1 - file_row;
    return image.data[y * w ..][0..w];
}

/// RLE8 and RLE4: count then index (two alternating for RLE4), or 0 then an escape.
fn unrle(data: []const u8, four: bool, indices: []u8, width: usize, height: usize) Error!void {
    var x: usize = 0;
    var y: usize = 0;
    var i: usize = 0;
    while (i + 1 < data.len) {
        const count = data[i];
        const value = data[i + 1];
        i += 2;
        if (count > 0) {
            for (0..count) |n| {
                put(indices, width, height, x + n, y, if (!four) value else if (n % 2 == 0) value >> 4 else value & 15);
            }
            x += count;
            continue;
        }
        switch (value) {
            // End of line, end of image, and a jump
            0 => {
                x = 0;
                y += 1;
            },
            1 => return,
            2 => {
                if (data.len - i < 2) return error.InvalidImage;
                x += data[i];
                y += data[i + 1];
                i += 2;
            },
            // That many indices as they are, padded to 2 bytes
            else => {
                const len: usize = if (four) (value + 1) / 2 else value;
                if (data.len - i < len) return error.InvalidImage;
                for (0..value) |n| {
                    const v = if (!four) data[i + n] else if (n % 2 == 0) data[i + n / 2] >> 4 else data[i + n / 2] & 15;
                    put(indices, width, height, x + n, y, v);
                }
                x += value;
                i += len + len % 2;
            },
        }
    }
}

fn put(indices: []u8, width: usize, height: usize, x: usize, y: usize, v: u8) void {
    if (x < width and y < height) indices[y * width + x] = v;
}

/// A BMP file of `image`: 24 bit if it's opaque, else 32 bit with an alpha mask. The caller owns it.
pub fn encode(gpa: std.mem.Allocator, image: *const RawImageData(RGBA8U)) Error![]u8 {
    const width = image.dimensions.width;
    const height = image.dimensions.height;
    if (width == 0 or height == 0 or width > std.math.maxInt(i32) or height > std.math.maxInt(i32)) return error.InvalidImage;
    var alpha = false;
    for (image.data) |p| alpha = alpha or p.a != 255;

    const bpp: u16 = if (alpha) 32 else 24;
    // V4 for the alpha mask, else the plain one everything reads
    const info_size: u32 = if (alpha) 108 else 40;
    const stride = (@as(usize, width) * bpp + 31) / 32 * 4;
    const pixel_bytes = std.math.mul(usize, stride, height) catch return error.InvalidImage;
    const pixels_at = 14 + info_size;
    const file_size = std.math.cast(u32, pixel_bytes + pixels_at) orelse return error.InvalidImage;

    const out = try gpa.alloc(u8, file_size);
    errdefer gpa.free(out);
    @memset(out, 0);
    var w: std.Io.Writer = .fixed(out);
    write(&w, alpha, bpp, info_size, pixels_at, file_size, pixel_bytes, width, height) catch unreachable;

    for (0..height) |file_row| {
        const pixels = image.data[(height - 1 - file_row) * @as(usize, width) ..][0..width];
        const row = out[pixels_at + file_row * stride ..];
        for (pixels, 0..) |p, x| {
            if (alpha) row[x * 4 ..][0..4].* = .{ p.b, p.g, p.r, p.a } else row[x * 3 ..][0..3].* = .{ p.b, p.g, p.r };
        }
    }
    return out;
}

fn write(w: *std.Io.Writer, alpha: bool, bpp: u16, info_size: u32, pixels_at: u32, file_size: u32, pixel_bytes: usize, width: u32, height: u32) !void {
    try w.writeAll("BM");
    try w.writeInt(u32, file_size, .little);
    try w.writeInt(u32, 0, .little);
    try w.writeInt(u32, pixels_at, .little);

    try w.writeInt(u32, info_size, .little);
    try w.writeInt(i32, @intCast(width), .little);
    try w.writeInt(i32, @intCast(height), .little);
    try w.writeInt(u16, 1, .little);
    try w.writeInt(u16, bpp, .little);
    try w.writeInt(u32, if (alpha) @backingInt(Compression.bitfields) else 0, .little);
    try w.writeInt(u32, @intCast(pixel_bytes), .little);
    // 72 DPI, in pixels a metre
    try w.writeInt(u32, 2835, .little);
    try w.writeInt(u32, 2835, .little);
    try w.writeInt(u32, 0, .little);
    try w.writeInt(u32, 0, .little);
    if (alpha) {
        for ([_]u32{ 0xff0000, 0xff00, 0xff, 0xff000000 }) |m| try w.writeInt(u32, m, .little);
        // sRGB, which leaves the endpoints and gammas after it unused
        try w.writeAll("BGRs");
    }
}

const testing = std.testing;

test "both kinds read back" {
    var pixels: [5 * 3]RGBA8U = undefined;
    for (&pixels, 0..) |*p, i| p.* = .{ .r = @intCast(i * 17), .g = @intCast(255 - i * 3), .b = @intCast(i), .a = 255 };
    for ([_]bool{ false, true }) |alpha| {
        if (alpha) pixels[4].a = 7;
        const image = try RawImageData(RGBA8U).initFromBuffer(testing.allocator, .{ .width = 5, .height = 3 }, std.mem.sliceAsBytes(&pixels));
        defer image.deinit();
        const file = try encode(testing.allocator, image);
        defer testing.allocator.free(file);
        try testing.expectEqual(@as(u16, if (alpha) 32 else 24), std.mem.readInt(u16, file[28..30], .little));
        const back = try decode(testing.allocator, file, .{});
        defer back.deinit();
        try testing.expectEqualSlices(RGBA8U, &pixels, back.data);
    }
}

/// A 40 byte header BMP around `rest`, which is the palette or masks then the pixels.
fn testFile(width: i32, height: i32, bpp: u16, compression: Compression, colors: u32, rest: []const u8) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    errdefer out.deinit();
    const w = &out.writer;
    try w.writeAll("BM");
    try w.writeInt(u32, @intCast(54 + rest.len), .little);
    try w.writeInt(u32, 0, .little);
    const palette_bytes: u32 = if (bpp <= 8) 4 * (if (colors == 0) @as(u32, 1) << @intCast(bpp) else colors) else if (compression == .bitfields) 12 else 0;
    try w.writeInt(u32, 54 + palette_bytes, .little);
    try w.writeInt(u32, 40, .little);
    try w.writeInt(i32, width, .little);
    try w.writeInt(i32, height, .little);
    try w.writeInt(u16, 1, .little);
    try w.writeInt(u16, bpp, .little);
    try w.writeInt(u32, @backingInt(compression), .little);
    try w.splatByteAll(0, 12);
    try w.writeInt(u32, colors, .little);
    try w.writeInt(u32, 0, .little);
    try w.writeAll(rest);
    return out.toOwnedSlice();
}

test "palettes, top down rows and 16 bit masks" {
    // 1 bit, 3 by 2, bottom row first: the top row's 1 0 1, the bottom's 0 1 1
    const one = try testFile(3, 2, 1, .rgb, 2, &(.{ 10, 20, 30, 0, 40, 50, 60, 0 } ++ .{ 0b0110_0000, 0, 0, 0, 0b1010_0000, 0, 0, 0 }));
    defer testing.allocator.free(one);
    const a = try decode(testing.allocator, one, .{});
    defer a.deinit();
    const c0: RGBA8U = .{ .r = 30, .g = 20, .b = 10 };
    const c1: RGBA8U = .{ .r = 60, .g = 50, .b = 40 };
    try testing.expectEqualSlices(RGBA8U, &.{ c1, c0, c1, c0, c1, c1 }, a.data);

    // 4 bit top down, 3 by 1
    const four = try testFile(3, -1, 4, .rgb, 3, &(.{ 0, 0, 0, 0, 1, 2, 3, 0, 4, 5, 6, 0 } ++ .{ 0x21, 0x00, 0, 0 }));
    defer testing.allocator.free(four);
    const b = try decode(testing.allocator, four, .{});
    defer b.deinit();
    try testing.expectEqualSlices(RGBA8U, &.{ .{ .r = 6, .g = 5, .b = 4 }, .{ .r = 3, .g = 2, .b = 1 }, .{} }, b.data);

    // 16 bit 5:6:5 through masks, white then pure green
    const masks = std.mem.toBytes([3]u32{ 0xf800, 0x07e0, 0x001f });
    const sixteen = try testFile(2, 1, 16, .bitfields, 0, &(masks ++ .{ 0xff, 0xff, 0xe0, 0x07 }));
    defer testing.allocator.free(sixteen);
    const c = try decode(testing.allocator, sixteen, .{});
    defer c.deinit();
    try testing.expectEqualSlices(RGBA8U, &.{ .{ .r = 255, .g = 255, .b = 255 }, .{ .g = 255 } }, c.data);
}

test "32 bit with alpha all 0 is opaque" {
    const file = try testFile(2, 1, 32, .rgb, 0, &.{ 1, 2, 3, 0, 4, 5, 6, 0 });
    defer testing.allocator.free(file);
    const image = try decode(testing.allocator, file, .{});
    defer image.deinit();
    try testing.expectEqualSlices(RGBA8U, &.{ .{ .r = 3, .g = 2, .b = 1 }, .{ .r = 6, .g = 5, .b = 4 } }, image.data);
}

test "RLE8 and RLE4" {
    const palette = [_]u8{ 0, 0, 0, 0, 0, 0, 10, 0, 0, 0, 20, 0, 0, 0, 30, 0 };
    // 4 by 2: bottom row a run of 3 index 1 then end of line; top row 3 as they are (padded) then end
    const rle8 = try testFile(4, 2, 8, .rle8, 4, &(palette ++ .{ 3, 1, 0, 0, 0, 3, 2, 3, 0, 0, 0, 1 }));
    defer testing.allocator.free(rle8);
    const a = try decode(testing.allocator, rle8, .{});
    defer a.deinit();
    const c: [4]RGBA8U = .{ .{}, .{ .r = 10 }, .{ .r = 20 }, .{ .r = 30 } };
    try testing.expectEqualSlices(RGBA8U, &.{ c[2], c[3], c[0], c[0], c[1], c[1], c[1], c[0] }, a.data);

    // RLE4: bottom row 4 alternating 1 and 2, end of line, a jump right 1, then 3 as they are
    const rle4 = try testFile(4, 2, 4, .rle4, 4, &(palette ++ .{ 4, 0x12, 0, 0, 0, 2, 1, 0, 0, 3, 0x32, 0x10, 0, 1 }));
    defer testing.allocator.free(rle4);
    const b = try decode(testing.allocator, rle4, .{});
    defer b.deinit();
    try testing.expectEqualSlices(RGBA8U, &.{ c[0], c[3], c[2], c[1], c[1], c[2], c[1], c[2] }, b.data);
}

test "bad files are refused" {
    var pixels = [_]RGBA8U{.{ .r = 1, .a = 2 }};
    const image = try RawImageData(RGBA8U).initFromBuffer(testing.allocator, .{ .width = 1, .height = 1 }, std.mem.sliceAsBytes(&pixels));
    defer image.deinit();
    const file = try encode(testing.allocator, image);
    defer testing.allocator.free(file);
    for (0..file.len) |len| try testing.expectError(error.InvalidImage, decode(testing.allocator, file[0..len], .{}));
    try testing.expectError(error.TooBig, decode(testing.allocator, file, .{ .max_side = 0 }));
    const jpeg = try testFile(1, 1, 24, @fromBackingInt(4), 0, &.{ 0, 0, 0, 0 });
    defer testing.allocator.free(jpeg);
    try testing.expectError(error.UnsupportedFormat, decode(testing.allocator, jpeg, .{}));
}

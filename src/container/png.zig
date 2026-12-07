//! PNG: every color type and bit depth, interlaced or not, with tRNS. Writes 8 bit gray, RGB or RGBA,
//! whichever holds the image. Ancillary chunks like gamma or text are skipped.

const std = @import("std");
const flate = std.compress.flate;

const RawImageData = @import("../core/raw_image_data.zig").RawImageData;
const conversion = @import("../core/conversion.zig");
const pixel_formats = @import("../pixel_formats.zig");
const RGBA8U = pixel_formats.RGBA8U;
const RGBA16U = pixel_formats.RGBA16U;

pub const Error = error{
    OutOfMemory,
    /// Not a PNG file, or one that's cut short or doesn't add up
    InvalidImage,
    /// Wider or taller than `ReadOptions.max_side`
    TooBig,
    /// A critical chunk this doesn't know
    UnsupportedFormat,
};

/// What every PNG file starts with.
pub const magic = [8]u8{ 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n' };

pub const ReadOptions = struct {
    /// Bigger files are refused before decoding, so a bad one can't ask for gigabytes
    max_side: u32 = 16384,
};

const ColorType = enum(u8) {
    gray = 0,
    rgb = 2,
    palette = 3,
    gray_alpha = 4,
    rgba = 6,
    _,

    fn channels(self: ColorType) u8 {
        return switch (self) {
            .gray, .palette => 1,
            .gray_alpha => 2,
            .rgb => 3,
            else => 4,
        };
    }
};

const Header = struct {
    width: u32,
    height: u32,
    depth: u8,
    color: ColorType,
    interlaced: bool,

    fn parse(data: []const u8) Error!Header {
        if (data.len != 13) return error.InvalidImage;
        const header: Header = .{
            .width = std.mem.readInt(u32, data[0..4], .big),
            .height = std.mem.readInt(u32, data[4..8], .big),
            .depth = data[8],
            .color = @fromBackingInt(data[9]),
            .interlaced = data[12] == 1,
        };
        if (header.width == 0 or header.height == 0) return error.InvalidImage;
        // Compression and filter methods are always 0
        if (data[10] != 0 or data[11] != 0 or data[12] > 1) return error.InvalidImage;
        const depths: []const u8 = switch (header.color) {
            .gray => &.{ 1, 2, 4, 8, 16 },
            .palette => &.{ 1, 2, 4, 8 },
            .rgb, .gray_alpha, .rgba => &.{ 8, 16 },
            _ => return error.InvalidImage,
        };
        if (std.mem.findScalar(u8, depths, header.depth) == null) return error.InvalidImage;
        return header;
    }

    fn bitsPerPixel(self: Header) usize {
        return @as(usize, self.depth) * self.color.channels();
    }

    fn rowBytes(self: Header, width: usize) usize {
        return (width * self.bitsPerPixel() + 7) / 8;
    }

    /// How far back filters look: a whole pixel, or a byte when pixels are smaller.
    fn filterStride(self: Header) usize {
        return @max(1, self.bitsPerPixel() / 8);
    }
};

/// Adam7's seven passes, as the first pixel and the step between them; plain images are one pass.
const Pass = struct {
    x: u8,
    y: u8,
    dx: u8,
    dy: u8,

    const all = [1]Pass{.{ .x = 0, .y = 0, .dx = 1, .dy = 1 }};
    const adam7 = [7]Pass{
        .{ .x = 0, .y = 0, .dx = 8, .dy = 8 }, .{ .x = 4, .y = 0, .dx = 8, .dy = 8 },
        .{ .x = 0, .y = 4, .dx = 4, .dy = 8 }, .{ .x = 2, .y = 0, .dx = 4, .dy = 4 },
        .{ .x = 0, .y = 2, .dx = 2, .dy = 4 }, .{ .x = 1, .y = 0, .dx = 2, .dy = 2 },
        .{ .x = 0, .y = 1, .dx = 1, .dy = 2 },
    };

    fn of(interlaced: bool) []const Pass {
        return if (interlaced) &adam7 else &all;
    }

    fn width(self: Pass, image_width: u32) usize {
        return if (image_width > self.x) (image_width - self.x + self.dx - 1) / self.dx else 0;
    }

    fn height(self: Pass, image_height: u32) usize {
        return if (image_height > self.y) (image_height - self.y + self.dy - 1) / self.dy else 0;
    }
};

/// A PNG file's image as `PixelFormat`. Call `deinit` on it.
pub fn decode(gpa: std.mem.Allocator, comptime PixelFormat: type, bytes: []const u8, options: ReadOptions) Error!*RawImageData(PixelFormat) {
    if (!std.mem.startsWith(u8, bytes, &magic)) return error.InvalidImage;
    var maybe_header: ?Header = null;
    var palette: [256]RGBA8U = @splat(.{});
    var has_palette = false;
    // tRNS for gray and RGB: the one color that's clear
    var key: ?[3]u16 = null;
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(gpa);

    var at: usize = magic.len;
    while (true) {
        if (bytes.len - at < 12) return error.InvalidImage;
        const len = std.mem.readInt(u32, bytes[at..][0..4], .big);
        if (len > bytes.len - at - 12) return error.InvalidImage;
        const kind = bytes[at + 4 ..][0..4];
        const data = bytes[at + 8 ..][0..len];
        at += 12 + len;

        if (std.mem.eql(u8, kind, "IHDR")) {
            if (maybe_header != null) return error.InvalidImage;
            const header = try Header.parse(data);
            if (header.width > options.max_side or header.height > options.max_side) return error.TooBig;
            maybe_header = header;
            continue;
        }
        const header = maybe_header orelse return error.InvalidImage;
        if (std.mem.eql(u8, kind, "IEND")) break;
        if (std.mem.eql(u8, kind, "IDAT")) {
            try idat.appendSlice(gpa, data);
        } else if (std.mem.eql(u8, kind, "PLTE")) {
            if (len == 0 or len % 3 != 0 or len / 3 > 256) return error.InvalidImage;
            for (palette[0 .. len / 3], 0..) |*p, i| p.* = .{ .r = data[i * 3], .g = data[i * 3 + 1], .b = data[i * 3 + 2], .a = p.a };
            has_palette = true;
        } else if (std.mem.eql(u8, kind, "tRNS")) {
            switch (header.color) {
                .palette => {
                    if (len > 256) return error.InvalidImage;
                    for (palette[0..len], data) |*p, a| p.a = a;
                },
                .gray => {
                    if (len != 2) return error.InvalidImage;
                    key = @splat(std.mem.readInt(u16, data[0..2], .big));
                },
                .rgb => {
                    if (len != 6) return error.InvalidImage;
                    key = .{ std.mem.readInt(u16, data[0..2], .big), std.mem.readInt(u16, data[2..4], .big), std.mem.readInt(u16, data[4..6], .big) };
                },
                else => {},
            }
        } else if (kind[0] & 0x20 == 0) {
            // Upper case first letters are chunks a reader has to understand
            return error.UnsupportedFormat;
        }
    }
    const header = maybe_header orelse return error.InvalidImage;
    if (header.color == .palette and !has_palette) return error.InvalidImage;

    // Each row is its filter byte then its pixels, pass after pass
    var raw_len: usize = 0;
    for (Pass.of(header.interlaced)) |pass| {
        const w = pass.width(header.width);
        if (w > 0) raw_len += (1 + header.rowBytes(w)) * pass.height(header.height);
    }
    const raw = try gpa.alloc(u8, raw_len);
    defer gpa.free(raw);
    {
        const window = try gpa.alloc(u8, flate.max_window_len);
        defer gpa.free(window);
        var in: std.Io.Reader = .fixed(idat.items);
        var decompressor: flate.Decompress = .init(&in, .zlib, window);
        decompressor.reader.readSliceAll(raw) catch return error.InvalidImage;
    }

    const image = try RawImageData(PixelFormat).init(gpa, .{ .width = header.width, .height = header.height });
    errdefer image.deinit();
    const zeros = try gpa.alloc(u8, header.rowBytes(header.width));
    defer gpa.free(zeros);
    @memset(zeros, 0);

    const stride = header.filterStride();
    var row_at: usize = 0;
    for (Pass.of(header.interlaced)) |pass| {
        const w = pass.width(header.width);
        if (w == 0) continue;
        const row_bytes = header.rowBytes(w);
        var prior: []const u8 = zeros[0..row_bytes];
        for (0..pass.height(header.height)) |py| {
            const row = raw[row_at + 1 ..][0..row_bytes];
            try unfilter(raw[row_at], row, prior, stride);
            row_at += 1 + row_bytes;
            prior = row;

            const y = pass.y + py * pass.dy;
            const out = image.data[y * header.width ..][0..header.width];
            for (0..w) |px| {
                const texel = texelAt(header, row, px, &palette, key);
                out[pass.x + px * pass.dx] = if (header.depth == 16)
                    conversion.convertTexel(RGBA16U{ .r = texel[0], .g = texel[1], .b = texel[2], .a = texel[3] }, PixelFormat)
                else
                    conversion.convertTexel(RGBA8U{ .r = @intCast(texel[0]), .g = @intCast(texel[1]), .b = @intCast(texel[2]), .a = @intCast(texel[3]) }, PixelFormat);
            }
        }
    }
    return image;
}

/// Pixel `x` of an unfiltered row as RGBA, 16 bit for 16 bit images and 8 bit for the rest.
fn texelAt(header: Header, row: []const u8, x: usize, palette: *const [256]RGBA8U, key: ?[3]u16) [4]u16 {
    const n = header.color.channels();
    var s: [4]u16 = undefined;
    for (s[0..n], 0..) |*v, c| v.* = sampleAt(row, x * n + c, header.depth);
    const max: u16 = if (header.depth == 16) 65535 else 255;
    return switch (header.color) {
        .palette => {
            const p = palette[s[0]];
            return .{ p.r, p.g, p.b, p.a };
        },
        .gray => {
            const a: u16 = if (key != null and key.?[0] == s[0]) 0 else max;
            // 1, 2 and 4 bit grays stretched to 8
            const v = if (header.depth < 8) s[0] * (255 / ((@as(u16, 1) << @intCast(header.depth)) - 1)) else s[0];
            return .{ v, v, v, a };
        },
        .rgb => {
            const a: u16 = if (key != null and std.mem.eql(u16, &key.?, s[0..3])) 0 else max;
            return .{ s[0], s[1], s[2], a };
        },
        .gray_alpha => .{ s[0], s[0], s[0], s[1] },
        else => s,
    };
}

/// Sample `i` of a row of `depth` bit samples, packed high bits first.
fn sampleAt(row: []const u8, i: usize, depth: u8) u16 {
    return switch (depth) {
        8 => row[i],
        16 => std.mem.readInt(u16, row[i * 2 ..][0..2], .big),
        else => {
            const bit = i * depth;
            const shift: u3 = @intCast(8 - depth - bit % 8);
            return (row[bit / 8] >> shift) & ((@as(u8, 1) << @intCast(depth)) - 1);
        },
    };
}

fn unfilter(filter: u8, row: []u8, prior: []const u8, stride: usize) Error!void {
    switch (filter) {
        0 => {},
        1 => for (stride..row.len) |i| {
            row[i] +%= row[i - stride];
        },
        2 => for (row, prior) |*b, up| {
            b.* +%= up;
        },
        3 => for (row, prior, 0..) |*b, up, i| {
            const left: u16 = if (i >= stride) row[i - stride] else 0;
            b.* +%= @intCast((left + up) / 2);
        },
        4 => for (row, prior, 0..) |*b, up, i| {
            const left = if (i >= stride) row[i - stride] else 0;
            const up_left = if (i >= stride) prior[i - stride] else 0;
            b.* +%= paeth(left, up, up_left);
        },
        else => return error.InvalidImage,
    }
}

/// Whichever of left, up and up-left is nearest left + up - up-left.
fn paeth(a: u8, b: u8, c: u8) u8 {
    const p = @as(i16, a) + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    if (pa <= pb and pa <= pc) return a;
    return if (pb <= pc) b else c;
}

/// `row` filtered with `filter` into `out`.
fn filterRow(filter: u8, row: []const u8, prior: []const u8, stride: usize, out: []u8) void {
    for (out, row, prior, 0..) |*o, b, up, i| {
        const left = if (i >= stride) row[i - stride] else 0;
        const up_left = if (i >= stride) prior[i - stride] else 0;
        o.* = b -% switch (filter) {
            0 => 0,
            1 => left,
            2 => up,
            3 => @as(u8, @intCast((@as(u16, left) + up) / 2)),
            else => paeth(left, up, up_left),
        };
    }
}

/// A PNG file of `image`, as gray, gray and alpha, RGB or RGBA, whichever's smallest without losing anything.
/// The caller owns it.
pub fn encode(gpa: std.mem.Allocator, image: *const RawImageData(RGBA8U)) Error![]u8 {
    const width = image.dimensions.width;
    const height = image.dimensions.height;
    if (width == 0 or height == 0 or width > std.math.maxInt(i32) or height > std.math.maxInt(i32)) return error.InvalidImage;
    var gray = true;
    var opaque_ = true;
    for (image.data) |p| {
        gray = gray and p.r == p.g and p.g == p.b;
        opaque_ = opaque_ and p.a == 255;
    }
    const color: ColorType = if (gray) (if (opaque_) .gray else .gray_alpha) else if (opaque_) .rgb else .rgba;
    const header: Header = .{ .width = width, .height = height, .depth = 8, .color = color, .interlaced = false };

    const row_bytes = header.rowBytes(width);
    const rows = try gpa.alloc(u8, row_bytes * height);
    defer gpa.free(rows);
    var at: usize = 0;
    for (image.data) |p| {
        const channels = [4]u8{ p.r, p.g, p.b, p.a };
        const picked: []const u8 = switch (color) {
            .gray => channels[0..1],
            .gray_alpha => &.{ p.r, p.a },
            .rgb => channels[0..3],
            else => &channels,
        };
        @memcpy(rows[at..][0..picked.len], picked);
        at += picked.len;
    }

    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    writeFile(gpa, &out.writer, header, rows, null) catch return error.OutOfMemory;
    return out.toOwnedSlice() catch error.OutOfMemory;
}

/// A whole file of unfiltered `rows`, laid out pass after pass if interlaced. Each row gets the filter
/// that leaves the smallest bytes, or with `cycle` (for tests) each filter in turn from that one.
fn writeFile(gpa: std.mem.Allocator, w: *std.Io.Writer, header: Header, rows: []const u8, cycle: ?u8) !void {
    try w.writeAll(&magic);
    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], header.width, .big);
    std.mem.writeInt(u32, ihdr[4..8], header.height, .big);
    ihdr[8..].* = .{ header.depth, @backingInt(header.color), 0, 0, @intFromBool(header.interlaced) };
    try writeChunk(w, "IHDR", &ihdr);

    var zlib: std.Io.Writer.Allocating = try .initCapacity(gpa, rows.len / 2 + 64);
    defer zlib.deinit();
    const window = try gpa.alloc(u8, flate.max_window_len);
    defer gpa.free(window);
    const compressor = try gpa.create(flate.Compress);
    defer gpa.destroy(compressor);
    compressor.* = try .init(&zlib.writer, window, .zlib, .default);

    const widest = header.rowBytes(header.width);
    const filtered = try gpa.alloc(u8, widest * 5);
    defer gpa.free(filtered);
    const zeros = try gpa.alloc(u8, widest);
    defer gpa.free(zeros);
    @memset(zeros, 0);

    const stride = header.filterStride();
    var at: usize = 0;
    for (Pass.of(header.interlaced)) |pass| {
        const pw = pass.width(header.width);
        if (pw == 0) continue;
        const row_bytes = header.rowBytes(pw);
        var prior: []const u8 = zeros[0..row_bytes];
        for (0..pass.height(header.height)) |py| {
            const row = rows[at..][0..row_bytes];
            at += row_bytes;
            var best: u8 = 0;
            if (cycle) |first| {
                best = @intCast((first + py) % 5);
                filterRow(best, row, prior, stride, filtered[best * widest ..][0..row_bytes]);
            } else {
                var best_cost: usize = std.math.maxInt(usize);
                for (0..5) |f| {
                    const candidate = filtered[f * widest ..][0..row_bytes];
                    filterRow(@intCast(f), row, prior, stride, candidate);
                    // Small signed bytes compress best
                    var cost: usize = 0;
                    for (candidate) |b| cost += @abs(@as(i8, @bitCast(b)));
                    if (cost < best_cost) {
                        best = @intCast(f);
                        best_cost = cost;
                    }
                }
            }
            try compressor.writer.writeByte(best);
            try compressor.writer.writeAll(filtered[best * widest ..][0..row_bytes]);
            prior = row;
        }
    }
    try compressor.finish();

    // Readers take any split; a megabyte apiece keeps lengths well clear of the 2^31 limit
    var rest = zlib.written();
    while (rest.len > 0) {
        const n = @min(rest.len, 1 << 20);
        try writeChunk(w, "IDAT", rest[0..n]);
        rest = rest[n..];
    }
    try writeChunk(w, "IEND", "");
}

fn writeChunk(w: *std.Io.Writer, kind: *const [4]u8, data: []const u8) std.Io.Writer.Error!void {
    try w.writeInt(u32, @intCast(data.len), .big);
    try w.writeAll(kind);
    try w.writeAll(data);
    var crc: std.hash.Crc32 = .init();
    crc.update(kind);
    crc.update(data);
    try w.writeInt(u32, crc.final(), .big);
}

const testing = std.testing;

test "every kind of image reads back as it was written" {
    var pixels: [7 * 5]RGBA8U = undefined;
    for (&pixels, 0..) |*p, i| {
        const v: u8 = @intCast(i * 7);
        p.* = .{ .r = v, .g = v +% 40, .b = 255 - v, .a = if (i % 3 == 0) 128 else 255 };
    }
    const kinds = [_]struct { ColorType, *const fn (RGBA8U) RGBA8U }{
        .{ .rgba, struct {
            fn f(p: RGBA8U) RGBA8U {
                return p;
            }
        }.f },
        .{ .rgb, struct {
            fn f(p: RGBA8U) RGBA8U {
                return .{ .r = p.r, .g = p.g, .b = p.b };
            }
        }.f },
        .{ .gray_alpha, struct {
            fn f(p: RGBA8U) RGBA8U {
                return .{ .r = p.r, .g = p.r, .b = p.r, .a = p.a };
            }
        }.f },
        .{ .gray, struct {
            fn f(p: RGBA8U) RGBA8U {
                return .{ .r = p.r, .g = p.r, .b = p.r };
            }
        }.f },
    };
    for (kinds) |kind| {
        var these: [pixels.len]RGBA8U = undefined;
        for (&these, pixels) |*t, p| t.* = kind[1](p);
        const image = try RawImageData(RGBA8U).initFromBuffer(testing.allocator, .{ .width = 7, .height = 5 }, std.mem.sliceAsBytes(&these));
        defer image.deinit();
        const file = try encode(testing.allocator, image);
        defer testing.allocator.free(file);
        try testing.expectEqual(@backingInt(kind[0]), file[25]);
        const back = try decode(testing.allocator, RGBA8U, file, .{});
        defer back.deinit();
        try testing.expectEqualSlices(RGBA8U, &these, back.data);
    }
}

/// A test file of `header`'s kind, with samples from `sample`, every filter used and maybe a palette and tRNS.
fn testFile(header: Header, sample: *const fn (x: usize, y: usize, c: usize) u16, extra: []const [2][]const u8) ![]u8 {
    const gpa = testing.allocator;
    var rows: std.ArrayList(u8) = .empty;
    defer rows.deinit(gpa);
    const n = header.color.channels();
    for (Pass.of(header.interlaced)) |pass| {
        const pw = pass.width(header.width);
        if (pw == 0) continue;
        for (0..pass.height(header.height)) |py| {
            const row = try rows.addManyAsSlice(gpa, header.rowBytes(pw));
            @memset(row, 0);
            for (0..pw * n) |i| {
                const v = sample(pass.x + i / n * pass.dx, pass.y + py * pass.dy, i % n);
                switch (header.depth) {
                    8 => row[i] = @intCast(v),
                    16 => std.mem.writeInt(u16, row[i * 2 ..][0..2], v, .big),
                    else => row[i * header.depth / 8] |= @intCast(v << @intCast(8 - header.depth - (i * header.depth) % 8)),
                }
            }
        }
    }
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try writeFile(gpa, &out.writer, header, rows.items, 0);
    // Slot the extra chunks in after IHDR
    var file: std.Io.Writer.Allocating = .init(gpa);
    errdefer file.deinit();
    try file.writer.writeAll(out.written()[0..33]);
    for (extra) |chunk| try writeChunk(&file.writer, chunk[0][0..4], chunk[1]);
    try file.writer.writeAll(out.written()[33..]);
    return file.toOwnedSlice();
}

test "every color type and depth, interlaced or not" {
    const Sample = struct {
        fn f(x: usize, y: usize, c: usize) u16 {
            return @truncate(x * 7919 + y * 104729 + c * 31337);
        }
    };
    const palette: [3 * 256]u8 = blk: {
        var p: [3 * 256]u8 = undefined;
        for (&p, 0..) |*v, i| v.* = @truncate(i * 3);
        break :blk p;
    };
    const alphas: [16]u8 = .{ 0, 17, 34, 51, 68, 85, 102, 119, 136, 153, 170, 187, 204, 221, 238, 255 };
    const kinds = [_]struct { ColorType, []const u8 }{
        .{ .gray, &.{ 1, 2, 4, 8, 16 } }, .{ .palette, &.{ 1, 2, 4, 8 } }, .{ .rgb, &.{ 8, 16 } },
        .{ .gray_alpha, &.{ 8, 16 } },    .{ .rgba, &.{ 8, 16 } },
    };
    for (kinds) |kind| for (kind[1]) |depth| {
        const mask = (@as(u32, 1) << @intCast(depth)) - 1;
        const Masked = struct {
            var m: u32 = 0;
            fn f(x: usize, y: usize, c: usize) u16 {
                return @intCast(Sample.f(x, y, c) & m);
            }
        };
        Masked.m = mask;
        const extra: []const [2][]const u8 = if (kind[0] == .palette) &.{ .{ "PLTE", palette[0 .. 3 * (mask + 1)] }, .{ "tRNS", &alphas } } else &.{};
        var images: [2]*RawImageData(RGBA16U) = undefined;
        for (&images, [_]bool{ false, true }) |*image, interlaced| {
            const file = try testFile(.{ .width = 13, .height = 9, .depth = depth, .color = kind[0], .interlaced = interlaced }, Masked.f, extra);
            defer testing.allocator.free(file);
            image.* = try decode(testing.allocator, RGBA16U, file, .{});
        }
        defer for (images) |image| image.deinit();
        try testing.expectEqualSlices(RGBA16U, images[0].data, images[1].data);

        // Pixel (5, 3), each sample widened to 16 bits
        const s = [4]u32{ Masked.f(5, 3, 0), Masked.f(5, 3, 1), Masked.f(5, 3, 2), Masked.f(5, 3, 3) };
        const wide: u32 = 65535 / mask;
        const want: [4]u32 = switch (kind[0]) {
            .gray => .{ s[0] * wide, s[0] * wide, s[0] * wide, 65535 },
            .palette => .{ @as(u32, palette[s[0] * 3]) * 257, @as(u32, palette[s[0] * 3 + 1]) * 257, @as(u32, palette[s[0] * 3 + 2]) * 257, if (s[0] < 16) @as(u32, alphas[s[0]]) * 257 else 65535 },
            .rgb => .{ s[0] * wide, s[1] * wide, s[2] * wide, 65535 },
            .gray_alpha => .{ s[0] * wide, s[0] * wide, s[0] * wide, s[1] * wide },
            else => .{ s[0] * wide, s[1] * wide, s[2] * wide, s[3] * wide },
        };
        const got = images[0].data[3 * 13 + 5];
        try testing.expectEqual(want, [4]u32{ got.r, got.g, got.b, got.a });
    };
}

test "tRNS clears its one gray or RGB color" {
    const Sample = struct {
        fn f(x: usize, _: usize, c: usize) u16 {
            return @intCast(x * 1000 + c);
        }
    };
    const gray = try testFile(.{ .width = 3, .height = 1, .depth = 16, .color = .gray, .interlaced = false }, Sample.f, &.{.{ "tRNS", &.{ 0x03, 0xe8 } }});
    defer testing.allocator.free(gray);
    const a = try decode(testing.allocator, RGBA16U, gray, .{});
    defer a.deinit();
    try testing.expectEqualSlices(u16, &.{ 65535, 0, 65535 }, &.{ a.data[0].a, a.data[1].a, a.data[2].a });

    const rgb = try testFile(.{ .width = 3, .height = 1, .depth = 16, .color = .rgb, .interlaced = false }, Sample.f, &.{.{ "tRNS", &.{ 0x07, 0xd0, 0x07, 0xd1, 0x07, 0xd2 } }});
    defer testing.allocator.free(rgb);
    const b = try decode(testing.allocator, RGBA16U, rgb, .{});
    defer b.deinit();
    try testing.expectEqualSlices(u16, &.{ 65535, 65535, 0 }, &.{ b.data[0].a, b.data[1].a, b.data[2].a });
}

test "bad files are refused" {
    var pixels: [2 * 2]RGBA8U = .{ .{ .r = 1 }, .{ .g = 2 }, .{ .b = 3 }, .{ .a = 4 } };
    const image = try RawImageData(RGBA8U).initFromBuffer(testing.allocator, .{ .width = 2, .height = 2 }, std.mem.sliceAsBytes(&pixels));
    defer image.deinit();
    const file = try encode(testing.allocator, image);
    defer testing.allocator.free(file);

    for (0..file.len) |len| try testing.expectError(error.InvalidImage, decode(testing.allocator, RGBA8U, file[0..len], .{}));
    try testing.expectError(error.TooBig, decode(testing.allocator, RGBA8U, file, .{ .max_side = 1 }));

    // A filter type past Paeth
    const Sample = struct {
        fn f(_: usize, _: usize, _: usize) u16 {
            return 0;
        }
    };
    const plain = try testFile(.{ .width = 1, .height = 1, .depth = 8, .color = .gray, .interlaced = false }, Sample.f, &.{});
    defer testing.allocator.free(plain);
    // Swap the IDAT for one whose only row says filter 5
    const idat_at = std.mem.find(u8, plain, "IDAT").? - 4;
    var swapped: std.Io.Writer.Allocating = .init(testing.allocator);
    defer swapped.deinit();
    try swapped.writer.writeAll(plain[0..idat_at]);
    {
        var z: std.Io.Writer.Allocating = try .initCapacity(testing.allocator, 64);
        defer z.deinit();
        const window = try testing.allocator.alloc(u8, flate.max_window_len);
        defer testing.allocator.free(window);
        const c = try testing.allocator.create(flate.Compress);
        defer testing.allocator.destroy(c);
        c.* = try .init(&z.writer, window, .zlib, .default);
        try c.writer.writeAll(&.{ 5, 0 });
        try c.finish();
        try writeChunk(&swapped.writer, "IDAT", z.written());
    }
    try writeChunk(&swapped.writer, "IEND", "");
    try testing.expectError(error.InvalidImage, decode(testing.allocator, RGBA8U, swapped.written(), .{}));

    // An unknown critical chunk, and an unknown ancillary one that's skipped
    const critical = try testFile(.{ .width = 1, .height = 1, .depth = 8, .color = .gray, .interlaced = false }, Sample.f, &.{.{ "ABCD", "x" }});
    defer testing.allocator.free(critical);
    try testing.expectError(error.UnsupportedFormat, decode(testing.allocator, RGBA8U, critical, .{}));
    const ancillary = try testFile(.{ .width = 1, .height = 1, .depth = 8, .color = .gray, .interlaced = false }, Sample.f, &.{.{ "abCD", "x" }});
    defer testing.allocator.free(ancillary);
    const fine = try decode(testing.allocator, RGBA8U, ancillary, .{});
    fine.deinit();
}

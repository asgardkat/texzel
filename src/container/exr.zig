//! OpenEXR scanline files, uncompressed, RLE, ZIPS or ZIP. Writes RGB(A) halves or floats; reads those,
//! uint, and Y as gray. Anything else is `error.UnsupportedFormat`.

const std = @import("std");
const flate = std.compress.flate;

const RawImageData = @import("../core/raw_image_data.zig").RawImageData;
const conversion = @import("../core/conversion.zig");

pub const Error = error{
    OutOfMemory,
    /// Not an EXR file, or one that's cut short or doesn't add up
    InvalidImage,
    /// Wider or taller than `ReadOptions.max_side`
    TooBig,
    /// An EXR file using something not read here
    UnsupportedFormat,
};

/// What every EXR file starts with.
pub const magic = [4]u8{ 0x76, 0x2f, 0x31, 0x01 };

pub const Compression = enum(u8) {
    none = 0,
    /// Run lengths, quick but only good for flat images
    rle = 1,
    /// zlib a line at a time
    zips = 2,
    /// zlib 16 lines at a time, usually the smallest
    zip = 3,

    fn lines(self: Compression) u32 {
        return if (self == .zip) 16 else 1;
    }
};

pub const WriteOptions = struct {
    /// Adds an A channel
    alpha: bool = false,
    /// Full 32 bit floats instead of halves, which clamp to ±65504
    float: bool = false,
    compression: Compression = .zip,
};

pub const ReadOptions = struct {
    /// Bigger files are refused before decoding, so a bad one can't ask for gigabytes
    max_side: u32 = 16384,
};

/// Pixels on their way in and out.
const Pixel = struct { r: f32 = 0, g: f32 = 0, b: f32 = 0, a: f32 = 1 };

const PixelType = enum(i32) {
    uint = 0,
    half = 1,
    float = 2,
    _,

    fn size(self: PixelType) usize {
        return if (self == .half) 2 else 4;
    }
};

/// An EXR file of `image`. The caller owns it.
pub fn encode(gpa: std.mem.Allocator, comptime PixelFormat: type, image: *const RawImageData(PixelFormat), options: WriteOptions) Error![]u8 {
    const width = image.dimensions.width;
    const height = image.dimensions.height;
    if (width == 0 or height == 0 or width > std.math.maxInt(i32) or height > std.math.maxInt(i32)) return error.InvalidImage;
    // Single letter names, sorted as EXR wants
    const names: []const u8 = if (options.alpha) "ABGR" else "BGR";
    const kind: PixelType = if (options.float) .float else .half;
    const block_lines = options.compression.lines();

    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    writeHeader(&out.writer, width, height, names, kind, options.compression) catch return error.OutOfMemory;

    const blocks = (height + block_lines - 1) / block_lines;
    // The offset table's filled in once the blocks are written
    const table_at = out.written().len;
    out.writer.splatByteAll(0, blocks * 8) catch return error.OutOfMemory;

    const line_bytes = std.math.mul(usize, @as(usize, width) * names.len, kind.size()) catch return error.InvalidImage;
    const block_bytes = std.math.mul(usize, line_bytes, block_lines) catch return error.InvalidImage;
    const raw = try gpa.alloc(u8, block_bytes);
    defer gpa.free(raw);
    const shuffled = try gpa.alloc(u8, block_bytes);
    defer gpa.free(shuffled);
    const row = try gpa.alloc(Pixel, width);
    defer gpa.free(row);
    var packed_out: std.Io.Writer.Allocating = try .initCapacity(gpa, block_bytes + 64);
    defer packed_out.deinit();
    var zip: ?Zip = if (options.compression == .zip or options.compression == .zips) try .init(gpa) else null;
    defer if (zip) |*z| z.deinit(gpa);

    for (0..blocks) |b| {
        const first: u32 = @intCast(b * block_lines);
        const lines = @min(block_lines, height - first);
        const size = line_bytes * lines;
        var at: usize = 0;
        for (0..lines) |l| {
            const pixels = image.data[(first + l) * @as(usize, width) ..][0..width];
            for (row, pixels) |*p, pixel| p.* = conversion.convertTexel(pixel, Pixel);
            for (names) |name| for (row) |p| {
                const v = switch (name) {
                    'A' => p.a,
                    'B' => p.b,
                    'G' => p.g,
                    else => p.r,
                };
                if (kind == .float) {
                    std.mem.writeInt(u32, raw[at..][0..4], @bitCast(v), .little);
                } else {
                    const h: f16 = @floatCast(if (v > 65504) 65504 else if (v < -65504) -65504 else v);
                    std.mem.writeInt(u16, raw[at..][0..2], @bitCast(h), .little);
                }
                at += kind.size();
            };
        }

        packed_out.clearRetainingCapacity();
        if (options.compression != .none) {
            predict(raw[0..size], shuffled[0..size]);
            const w = &packed_out.writer;
            (if (zip) |*z| z.compress(w, shuffled[0..size]) else rle(w, shuffled[0..size])) catch return error.OutOfMemory;
        }
        // Readers take a block no smaller than it'd be raw as raw
        const data = if (options.compression != .none and packed_out.written().len < size) packed_out.written() else raw[0..size];

        const offset: u64 = out.written().len;
        std.mem.writeInt(u64, out.written()[table_at + b * 8 ..][0..8], offset, .little);
        const w = &out.writer;
        w.writeInt(i32, @intCast(first), .little) catch return error.OutOfMemory;
        w.writeInt(i32, @intCast(data.len), .little) catch return error.OutOfMemory;
        w.writeAll(data) catch return error.OutOfMemory;
    }
    return out.toOwnedSlice() catch error.OutOfMemory;
}

/// An EXR file's image as `PixelFormat`, missing channels 0 (alpha 1). Call `deinit` on it.
pub fn decode(gpa: std.mem.Allocator, comptime PixelFormat: type, bytes: []const u8, options: ReadOptions) Error!*RawImageData(PixelFormat) {
    const header = try Header.parse(bytes);
    if (header.width > options.max_side or header.height > options.max_side) return error.TooBig;
    const width = header.width;
    const height = header.height;

    const image = try RawImageData(PixelFormat).init(gpa, .{ .width = width, .height = height });
    errdefer image.deinit();
    @memset(image.data, conversion.convertTexel(Pixel{}, PixelFormat));

    var line_bytes: usize = 0;
    for (header.channels[0..header.count]) |c| line_bytes += c.kind.size();
    line_bytes *= width;
    const block_lines = header.compression.lines();
    const block_bytes = line_bytes * block_lines;
    const raw = try gpa.alloc(u8, block_bytes);
    defer gpa.free(raw);
    const shuffled = try gpa.alloc(u8, block_bytes);
    defer gpa.free(shuffled);
    const row = try gpa.alloc(Pixel, width);
    defer gpa.free(row);
    var zip: ?Zip = if (header.compression == .zip or header.compression == .zips) try .init(gpa) else null;
    defer if (zip) |*z| z.deinit(gpa);

    const blocks = (height + block_lines - 1) / block_lines;
    if (header.table + blocks * 8 > bytes.len) return error.InvalidImage;
    for (0..blocks) |b| {
        const offset = std.mem.readInt(u64, bytes[header.table + b * 8 ..][0..8], .little);
        if (bytes.len < 8 or offset > bytes.len - 8) return error.InvalidImage;
        const at: usize = @intCast(offset);
        const y = std.mem.readInt(i32, bytes[at..][0..4], .little);
        const size = std.mem.readInt(i32, bytes[at + 4 ..][0..4], .little);
        if (size < 0 or size > bytes.len - at - 8) return error.InvalidImage;
        const data = bytes[at + 8 ..][0..@intCast(size)];
        const first = @as(i64, y) - header.y;
        if (first < 0 or first >= height) return error.InvalidImage;
        const first_line: u32 = @intCast(first);
        const lines = @min(block_lines, height - first_line);
        const want = line_bytes * lines;

        const pixels: []const u8 = if (data.len == want) data else blk: {
            if (zip) |*z| {
                z.decompress(data, shuffled[0..want]) catch return error.InvalidImage;
            } else if (header.compression == .rle) {
                try unrle(data, shuffled[0..want]);
            } else return error.InvalidImage;
            unpredict(shuffled[0..want], raw[0..want]);
            break :blk raw[0..want];
        };

        var read: usize = 0;
        for (0..lines) |l| {
            @memset(row, .{});
            for (header.channels[0..header.count]) |c| for (row) |*p| {
                const v: f32 = switch (c.kind) {
                    .half => @floatCast(@as(f16, @bitCast(std.mem.readInt(u16, pixels[read..][0..2], .little)))),
                    .float => @bitCast(std.mem.readInt(u32, pixels[read..][0..4], .little)),
                    else => @floatFromInt(std.mem.readInt(u32, pixels[read..][0..4], .little)),
                };
                read += c.kind.size();
                switch (c.slot) {
                    .r => p.r = v,
                    .g => p.g = v,
                    .b => p.b = v,
                    .a => p.a = v,
                    .y => p.* = .{ .r = v, .g = v, .b = v, .a = p.a },
                    .skip => {},
                }
            };
            const out = image.data[(first_line + l) * @as(usize, width) ..][0..width];
            for (out, row) |*o, p| o.* = conversion.convertTexel(p, PixelFormat);
        }
    }
    return image;
}

const Header = struct {
    const max_channels = 64;

    channels: [max_channels]Channel = undefined,
    count: usize = 0,
    compression: Compression = .none,
    /// The data window's top
    y: i32 = 0,
    width: u32 = 0,
    height: u32 = 0,
    /// Where the chunk offsets start
    table: usize = 0,

    const Slot = enum { r, g, b, a, y, skip };

    const Channel = struct {
        kind: PixelType,
        slot: Slot,
    };

    fn parse(bytes: []const u8) Error!Header {
        var r: std.Io.Reader = .fixed(bytes);
        return parseFrom(&r) catch |err| switch (err) {
            error.UnsupportedFormat => error.UnsupportedFormat,
            else => error.InvalidImage,
        };
    }

    fn parseFrom(r: *std.Io.Reader) !Header {
        if (!std.mem.eql(u8, &magic, try r.takeArray(4))) return error.InvalidImage;
        const version = try r.takeInt(u32, .little);
        if (version & 0xFF != 2) return error.UnsupportedFormat;
        // Tiled, deep or multipart. Long names (0x400) are fine.
        if (version & (0x200 | 0x800 | 0x1000) != 0) return error.UnsupportedFormat;

        var header: Header = .{};
        var found_channels = false;
        var found_window = false;
        while (true) {
            const name = try r.takeSentinel(0);
            if (name.len == 0) break;
            const kind = try r.takeSentinel(0);
            const size = try r.takeInt(u32, .little);
            const value = try r.take(size);
            if (std.mem.eql(u8, name, "channels") and std.mem.eql(u8, kind, "chlist")) {
                try header.parseChannels(value);
                found_channels = true;
            } else if (std.mem.eql(u8, name, "compression")) {
                if (value.len != 1) return error.InvalidImage;
                header.compression = std.enums.fromInt(Compression, value[0]) orelse return error.UnsupportedFormat;
            } else if (std.mem.eql(u8, name, "dataWindow")) {
                if (value.len != 16) return error.InvalidImage;
                const x0 = std.mem.readInt(i32, value[0..4], .little);
                const y0 = std.mem.readInt(i32, value[4..8], .little);
                const x1 = std.mem.readInt(i32, value[8..12], .little);
                const y1 = std.mem.readInt(i32, value[12..16], .little);
                if (x1 < x0 or y1 < y0) return error.InvalidImage;
                header.y = y0;
                header.width = std.math.cast(u32, @as(i64, x1) - x0 + 1) orelse return error.InvalidImage;
                header.height = std.math.cast(u32, @as(i64, y1) - y0 + 1) orelse return error.InvalidImage;
                found_window = true;
            } else if (std.mem.eql(u8, name, "tiles")) {
                return error.UnsupportedFormat;
            }
        }
        if (!found_channels or !found_window) return error.InvalidImage;
        header.table = r.seek;
        return header;
    }

    fn parseChannels(header: *Header, list: []const u8) !void {
        var r: std.Io.Reader = .fixed(list);
        while (true) {
            const name = try r.takeSentinel(0);
            if (name.len == 0) break;
            const kind: PixelType = @fromBackingInt(@intCast(try r.takeInt(i32, .little)));
            // pLinear and three reserved bytes, then the sampling
            _ = try r.take(4);
            const x_sampling = try r.takeInt(i32, .little);
            const y_sampling = try r.takeInt(i32, .little);
            if (kind != .uint and kind != .half and kind != .float) return error.UnsupportedFormat;
            if (x_sampling != 1 or y_sampling != 1) return error.UnsupportedFormat;
            if (header.count == max_channels) return error.UnsupportedFormat;
            header.channels[header.count] = .{ .kind = kind, .slot = slotOf(name) };
            header.count += 1;
        }
        // Y only counts as gray when there's no color
        var color = false;
        for (header.channels[0..header.count]) |c| color = color or c.slot == .r or c.slot == .g or c.slot == .b;
        if (color) for (header.channels[0..header.count]) |*c| {
            if (c.slot == .y) c.slot = .skip;
        };
    }

    fn slotOf(name: []const u8) Slot {
        if (name.len != 1) return .skip;
        return switch (name[0]) {
            'R' => .r,
            'G' => .g,
            'B' => .b,
            'A' => .a,
            'Y' => .y,
            else => .skip,
        };
    }
};

fn writeHeader(w: *std.Io.Writer, width: u32, height: u32, names: []const u8, kind: PixelType, compression: Compression) std.Io.Writer.Error!void {
    try w.writeAll(&magic);
    // Version 2, single part scanlines
    try w.writeInt(u32, 2, .little);

    try attribute(w, "channels", "chlist", @intCast(names.len * 18 + 1));
    for (names) |name| {
        try w.writeAll(&.{ name, 0 });
        try w.writeInt(i32, @backingInt(kind), .little);
        // pLinear and three reserved bytes
        try w.writeAll(&.{ 0, 0, 0, 0 });
        try w.writeInt(i32, 1, .little);
        try w.writeInt(i32, 1, .little);
    }
    try w.writeByte(0);

    // Rec.709 primaries and D65 white
    try attribute(w, "chromaticities", "chromaticities", 32);
    for ([_]f32{ 0.64, 0.33, 0.30, 0.60, 0.15, 0.06, 0.3127, 0.3290 }) |v| try float(w, v);

    try attribute(w, "compression", "compression", 1);
    try w.writeByte(@backingInt(compression));
    for ([_][]const u8{ "dataWindow", "displayWindow" }) |name| {
        try attribute(w, name, "box2i", 16);
        for ([_]i32{ 0, 0, @intCast(width - 1), @intCast(height - 1) }) |v| try w.writeInt(i32, v, .little);
    }
    // Top line first
    try attribute(w, "lineOrder", "lineOrder", 1);
    try w.writeByte(0);
    try attribute(w, "pixelAspectRatio", "float", 4);
    try float(w, 1);
    try attribute(w, "screenWindowCenter", "v2f", 8);
    try float(w, 0);
    try float(w, 0);
    try attribute(w, "screenWindowWidth", "float", 4);
    try float(w, 1);
    try w.writeByte(0);
}

fn attribute(w: *std.Io.Writer, name: []const u8, kind: []const u8, size: u32) std.Io.Writer.Error!void {
    try w.writeAll(name);
    try w.writeByte(0);
    try w.writeAll(kind);
    try w.writeByte(0);
    try w.writeInt(u32, size, .little);
}

fn float(w: *std.Io.Writer, v: f32) std.Io.Writer.Error!void {
    try w.writeInt(u32, @bitCast(v), .little);
}

/// EXR's predictor for RLE and ZIP: even bytes then odd, each as the delta from the last plus 128.
fn predict(raw: []const u8, out: []u8) void {
    const half = (raw.len + 1) / 2;
    for (raw, 0..) |byte, i| out[if (i % 2 == 0) i / 2 else half + i / 2] = byte;
    var previous = out[0];
    for (out[1..]) |*t| {
        const now = t.*;
        t.* = now -% previous +% 128;
        previous = now;
    }
}

/// Undoes `predict`, in place on `shuffled` first.
fn unpredict(shuffled: []u8, raw: []u8) void {
    for (1..shuffled.len) |i| shuffled[i] = shuffled[i] +% shuffled[i - 1] -% 128;
    const half = (raw.len + 1) / 2;
    for (raw, 0..) |*byte, i| byte.* = shuffled[if (i % 2 == 0) i / 2 else half + i / 2];
}

/// Runs of 3 to 128 are length - 1 then the byte; other bytes, up to 127, are minus their count then them.
fn rle(w: *std.Io.Writer, data: []const u8) std.Io.Writer.Error!void {
    var i: usize = 0;
    while (i < data.len) {
        const run = runAt(data, i);
        if (run >= 3) {
            try w.writeAll(&.{ @intCast(run - 1), data[i] });
            i += run;
            continue;
        }
        var end = i + 1;
        while (end < data.len and end - i < 127 and runAt(data, end) < 3) end += 1;
        try w.writeByte(@bitCast(-@as(i8, @intCast(end - i))));
        try w.writeAll(data[i..end]);
        i = end;
    }
}

fn runAt(data: []const u8, i: usize) usize {
    var end = i + 1;
    while (end < data.len and end - i < 128 and data[end] == data[i]) end += 1;
    return end - i;
}

fn unrle(data: []const u8, out: []u8) Error!void {
    var i: usize = 0;
    var o: usize = 0;
    while (i < data.len) {
        const count: i8 = @bitCast(data[i]);
        i += 1;
        if (count < 0) {
            const n: usize = @intCast(-@as(i16, count));
            if (i + n > data.len or o + n > out.len) return error.InvalidImage;
            @memcpy(out[o..][0..n], data[i..][0..n]);
            i += n;
            o += n;
        } else {
            const n: usize = @as(usize, @intCast(count)) + 1;
            if (i >= data.len or o + n > out.len) return error.InvalidImage;
            @memset(out[o..][0..n], data[i]);
            i += 1;
            o += n;
        }
    }
    if (o != out.len) return error.InvalidImage;
}

/// zlib state, too big for the stack.
const Zip = struct {
    window: []u8,
    compressor: *flate.Compress,

    fn init(gpa: std.mem.Allocator) !Zip {
        const window = try gpa.alloc(u8, flate.max_window_len);
        errdefer gpa.free(window);
        return .{ .window = window, .compressor = try gpa.create(flate.Compress) };
    }

    fn deinit(self: *Zip, gpa: std.mem.Allocator) void {
        gpa.free(self.window);
        gpa.destroy(self.compressor);
    }

    /// A zlib stream of its own, as each block is.
    fn compress(self: *Zip, w: *std.Io.Writer, data: []const u8) std.Io.Writer.Error!void {
        self.compressor.* = try .init(w, self.window, .zlib, .level_4);
        try self.compressor.writer.writeAll(data);
        try self.compressor.finish();
    }

    /// Exactly `out.len` bytes.
    fn decompress(self: *Zip, data: []const u8, out: []u8) !void {
        var in: std.Io.Reader = .fixed(data);
        var decompressor: flate.Decompress = .init(&in, .zlib, self.window);
        try decompressor.reader.readSliceAll(out);
    }
};

const testing = std.testing;
const pixel_formats = @import("../pixel_formats.zig");
const RGBA32F = extern struct { r: f32 = 0, g: f32 = 0, b: f32 = 0, a: f32 = 1 };

test "every kind of file reads back" {
    // Over a ZIP block, so the last one's short, and odd sized
    const width = 5;
    const height = 21;
    var pixels: [width * height]RGBA32F = undefined;
    for (&pixels, 0..) |*p, i| {
        const f: f32 = @floatFromInt(i);
        p.* = .{ .r = f / 10, .g = -f / 100, .b = f * 3, .a = f / 105 };
    }
    pixels[7].r = 100000;
    const image = try RawImageData(RGBA32F).initFromBuffer(testing.allocator, .{ .width = width, .height = height }, std.mem.sliceAsBytes(&pixels));
    defer image.deinit();

    for ([_]bool{ false, true }) |alpha| for ([_]bool{ false, true }) |full| for (std.enums.values(Compression)) |compression| {
        const file = try encode(testing.allocator, RGBA32F, image, .{ .alpha = alpha, .float = full, .compression = compression });
        defer testing.allocator.free(file);
        const back = try decode(testing.allocator, RGBA32F, file, .{});
        defer back.deinit();
        try testing.expectEqual(image.dimensions, back.dimensions);
        for (pixels, back.data) |want, got| {
            inline for (.{ "r", "g", "b", "a" }) |c| {
                var v: f32 = @field(want, c);
                if (!full) v = @floatCast(@as(f16, @floatCast(std.math.clamp(v, -65504, 65504))));
                if (!alpha and c[0] == 'a') v = 1;
                try testing.expectEqual(v, @field(got, c));
            }
        }
    };
}

test "flat frames squeeze down, and ones that won't are kept raw" {
    var flat: [64 * 16]RGBA32F = @splat(.{ .r = 1, .g = 1, .b = 1 });
    const image = try RawImageData(RGBA32F).initFromBuffer(testing.allocator, .{ .width = 64, .height = 16 }, std.mem.sliceAsBytes(&flat));
    defer image.deinit();
    for ([_]Compression{ .rle, .zips, .zip }) |compression| {
        const small = try encode(testing.allocator, RGBA32F, image, .{ .compression = compression });
        defer testing.allocator.free(small);
        try testing.expect(small.len < 64 * 16 * 6 / 4);
    }

    // One pixel's too little for anything to win
    var one = [_]RGBA32F{.{ .r = 0.25, .g = 2, .b = 4 }};
    const tiny_image = try RawImageData(RGBA32F).initFromBuffer(testing.allocator, .{ .width = 1, .height = 1 }, std.mem.sliceAsBytes(&one));
    defer tiny_image.deinit();
    const tiny = try encode(testing.allocator, RGBA32F, tiny_image, .{});
    defer testing.allocator.free(tiny);
    // The chunk's size is the raw size, B, G and R as halves
    try testing.expectEqual(6, std.mem.readInt(i32, tiny[tiny.len - 10 ..][0..4], .little));
    const back = try decode(testing.allocator, pixel_formats.RGB16F, tiny, .{});
    defer back.deinit();
    try testing.expectEqual(pixel_formats.RGB16F{ .r = 0.25, .g = 2, .b = 4 }, back.data[0]);
}

test "a file from elsewhere: offset window, gray, extra channels" {
    // 2 by 1 at (10, 20), uncompressed, with a half A, a float Y and a uint Z that's skipped
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    const w = &file.writer;
    try w.writeAll(&magic);
    try w.writeInt(u32, 2, .little);
    try attribute(w, "channels", "chlist", 3 * 18 + 1);
    for ([_]struct { u8, PixelType }{ .{ 'A', .half }, .{ 'Y', .float }, .{ 'Z', .uint } }) |c| {
        try w.writeAll(&.{ c[0], 0 });
        try w.writeInt(i32, @backingInt(c[1]), .little);
        try w.writeAll(&.{ 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0 });
    }
    try w.writeByte(0);
    try attribute(w, "compression", "compression", 1);
    try w.writeByte(0);
    try attribute(w, "dataWindow", "box2i", 16);
    for ([_]i32{ 10, 20, 11, 20 }) |v| try w.writeInt(i32, v, .little);
    try w.writeByte(0);
    const chunk_at = file.written().len + 8;
    try w.writeInt(u64, chunk_at, .little);
    try w.writeInt(i32, 20, .little);
    try w.writeInt(i32, 2 * (2 + 4 + 4), .little);
    for ([_]f16{ 0.5, 1 }) |v| try w.writeInt(u16, @bitCast(v), .little);
    for ([_]f32{ 0.25, 3 }) |v| try w.writeInt(u32, @bitCast(v), .little);
    for ([_]u32{ 7, 8 }) |v| try w.writeInt(u32, v, .little);

    const image = try decode(testing.allocator, RGBA32F, file.written(), .{});
    defer image.deinit();
    try testing.expectEqual(2, image.dimensions.width);
    try testing.expectEqualSlices(RGBA32F, &.{ .{ .r = 0.25, .g = 0.25, .b = 0.25, .a = 0.5 }, .{ .r = 3, .g = 3, .b = 3, .a = 1 } }, image.data);
    try testing.expectError(error.TooBig, decode(testing.allocator, RGBA32F, file.written(), .{ .max_side = 1 }));

    // PIZ isn't read, and cutting the file short anywhere is caught
    const piz = try testing.allocator.dupe(u8, file.written());
    defer testing.allocator.free(piz);
    piz[std.mem.indexOf(u8, piz, "compression\x00compression").? + 28] = 4;
    try testing.expectError(error.UnsupportedFormat, decode(testing.allocator, RGBA32F, piz, .{}));
    for (0..file.written().len) |len| {
        try testing.expectError(error.InvalidImage, decode(testing.allocator, RGBA32F, file.written()[0..len], .{}));
    }
}

test "other formats convert on the way in and out" {
    var pixels = [_]pixel_formats.RGBA8U{.{ .r = 255, .g = 0, .b = 51, .a = 128 }};
    const image = try RawImageData(pixel_formats.RGBA8U).initFromBuffer(testing.allocator, .{ .width = 1, .height = 1 }, std.mem.sliceAsBytes(&pixels));
    defer image.deinit();
    const file = try encode(testing.allocator, pixel_formats.RGBA8U, image, .{ .alpha = true });
    defer testing.allocator.free(file);
    const back = try decode(testing.allocator, pixel_formats.RGBA8U, file, .{});
    defer back.deinit();
    try testing.expectEqualSlices(pixel_formats.RGBA8U, &pixels, back.data);
}

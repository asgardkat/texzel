//! JPEG, read only: baseline, extended and progressive, 8 bit, gray, YCbCr, RGB, CMYK or YCCK at any
//! subsampling. Not arithmetic coded, lossless or 12 bit. Decodes to the same pixels as libjpeg-turbo.

const std = @import("std");
const container = @import("../container.zig");
const Error = container.Error;
const ReadOptions = container.ReadOptions;

const RawImageData = @import("../core/raw_image_data.zig").RawImageData;
const RGBA8U = @import("../pixel_formats.zig").RGBA8U;

pub const magic = [_]u8{ 0xff, 0xd8, 0xff };

const marker = struct {
    const sof0 = 0xc0;
    const sof1 = 0xc1;
    const sof2 = 0xc2;
    const dht = 0xc4;
    const jpg = 0xc8;
    const sof15 = 0xcf;
    const dac = 0xcc;
    const rst0 = 0xd0;
    const rst7 = 0xd7;
    const soi = 0xd8;
    const eoi = 0xd9;
    const sos = 0xda;
    const dqt = 0xdb;
    const dri = 0xdd;
    const app0 = 0xe0;
    const app14 = 0xee;
    const tem = 0x01;
};

/// Where each coefficient goes in its block, in the order files have them.
const zigzag = [64]u8{
    0,  1,  8,  16, 9,  2,  3,  10, 17, 24, 32, 25, 18, 11, 4,  5,
    12, 19, 26, 33, 40, 48, 41, 34, 27, 20, 13, 6,  7,  14, 21, 28,
    35, 42, 49, 56, 57, 50, 43, 36, 29, 22, 15, 23, 30, 37, 44, 51,
    58, 59, 52, 45, 38, 31, 39, 46, 53, 60, 61, 54, 47, 55, 62, 63,
};

const Huffman = struct {
    const fast_bits = 9;

    /// Length << 8 | symbol for codes of up to `fast_bits`, or 0
    fast: [1 << fast_bits]u16 = @splat(0),
    /// One past the last code of each length, moved up to 16 bits
    ends: [17]u32 = @splat(0),
    /// What to add to a code of each length to get its symbol's index
    offsets: [17]i32 = @splat(0),
    symbols: [256]u8 = @splat(0),

    fn init(counts: *const [16]u8, symbols: []const u8) Error!Huffman {
        var h: Huffman = .{};
        @memcpy(h.symbols[0..symbols.len], symbols);
        var code: u32 = 0;
        var at: u32 = 0;
        for (counts, 1..) |n, len| {
            h.offsets[len] = @as(i32, @intCast(at)) - @as(i32, @intCast(code));
            if (code + n > @as(u32, 1) << @intCast(len)) return error.InvalidImage;
            if (len <= fast_bits) for (0..n) |i| {
                const shift: u5 = @intCast(fast_bits - len);
                const first = (code + i) << shift;
                @memset(h.fast[first..][0 .. @as(usize, 1) << shift], @intCast((len << 8) | symbols[at + i]));
            };
            code += n;
            at += n;
            h.ends[len] = code << @intCast(16 - len);
            code <<= 1;
        }
        return h;
    }
};

/// Bits of one scan, up to its next marker.
const Bits = struct {
    bytes: []const u8,
    at: usize,
    buffer: u64 = 0,
    count: u7 = 0,
    /// Zeros added once the data ran out
    padding: u32 = 0,

    fn fill(b: *Bits) void {
        while (b.count <= 56) {
            var byte: u8 = 0;
            if (b.at < b.bytes.len and (b.bytes[b.at] != 0xff or (b.at + 1 < b.bytes.len and b.bytes[b.at + 1] == 0))) {
                byte = b.bytes[b.at];
                b.at += if (byte == 0xff) 2 else 1;
            } else b.padding += 8;
            b.buffer |= @as(u64, byte) << @intCast(56 - b.count);
            b.count += 8;
        }
    }

    /// The next `n` bits, after a `fill`.
    fn take(b: *Bits, n: u5) u32 {
        if (n == 0) return 0;
        const v: u32 = @intCast(b.buffer >> @intCast(@as(u7, 64) - n));
        b.buffer <<= n;
        b.count -= n;
        return v;
    }

    fn bit(b: *Bits) bool {
        if (b.count == 0) b.fill();
        return b.take(1) != 0;
    }

    /// The next symbol, with 16 more bits ready after it.
    fn symbol(b: *Bits, h: *const Huffman) Error!u8 {
        if (b.count < 32) b.fill();
        const quick = h.fast[@intCast(b.buffer >> (64 - Huffman.fast_bits))];
        if (quick != 0) {
            _ = b.take(@intCast(quick >> 8));
            return @truncate(quick);
        }
        const ahead: u32 = @intCast(b.buffer >> 48);
        for (Huffman.fast_bits + 1..17) |len| if (ahead < h.ends[len]) {
            const code: i32 = @intCast(b.take(@intCast(len)));
            return h.symbols[@intCast(code + h.offsets[len])];
        };
        return error.InvalidImage;
    }

    /// A signed value of `n` bits, after a `symbol`.
    fn value(b: *Bits, n: u4) i32 {
        if (n == 0) return 0;
        const v: i32 = @intCast(b.take(n));
        return if (v < @as(i32, 1) << (n - 1)) v - (@as(i32, 1) << n) + 1 else v;
    }

    /// Whether more was read than the scan has.
    fn ranOut(b: *const Bits) bool {
        return b.count < b.padding;
    }

    /// Past the restart marker that's due.
    fn restart(b: *Bits) Error!void {
        const at = nextMarker(b.bytes, b.at) orelse return error.InvalidImage;
        if (b.bytes[at] < marker.rst0 or b.bytes[at] > marker.rst7) return error.InvalidImage;
        b.* = .{ .bytes = b.bytes, .at = at + 1 };
    }
};

/// Where the code of the next marker from `from` is.
fn nextMarker(bytes: []const u8, from: usize) ?usize {
    var at = from;
    while (at + 1 < bytes.len) : (at += 1) {
        if (bytes[at] == 0xff and bytes[at + 1] != 0 and bytes[at + 1] != 0xff) return at + 1;
    }
    return null;
}

const Component = struct {
    id: u8,
    /// Samples across and down in each MCU, in blocks
    h: u8,
    v: u8,
    quant_index: u8,
    /// Its table when its first scan began
    quant: ?[64]u16 = null,
    /// Size in samples, without what fills the last MCUs
    width: u32 = 0,
    height: u32 = 0,
    /// Blocks in a row, with what fills the last MCU
    stride: usize = 0,
    blocks: [][64]i16 = &.{},
    samples: []u8 = &.{},
    last_dc: i32 = 0,

    fn row(c: *const Component, y: u32) []const u8 {
        return c.samples[y * c.stride * 8 ..][0..c.width];
    }
};

const Scan = struct {
    /// First and last coefficient, in file order
    first: u8,
    last: u8,
    /// Whether it adds a bit to what earlier scans gave
    refine: bool,
    shift: u4,
};

const Decoder = struct {
    /// Everything but the image, freed in one go
    arena: std.mem.Allocator,
    bytes: []const u8,
    at: usize = 2,
    progressive: bool = false,
    width: u32 = 0,
    height: u32 = 0,
    most_h: u8 = 1,
    most_v: u8 = 1,
    components: []Component = &.{},
    quants: [4]?[64]u16 = @splat(null),
    dc: [4]?Huffman = @splat(null),
    ac: [4]?Huffman = @splat(null),
    /// MCUs between restart markers, or 0
    restart: u32 = 0,
    jfif: bool = false,
    /// What Adobe's marker says of the colour, if it's there
    adobe: ?u8 = null,

    fn run(d: *Decoder, options: ReadOptions) Error!void {
        while (nextMarker(d.bytes, d.at)) |at| {
            const code = d.bytes[at];
            d.at = at + 1;
            switch (code) {
                marker.eoi => break,
                marker.soi, marker.tem, marker.rst0...marker.rst7 => continue,
                else => {},
            }
            if (d.bytes.len - d.at < 2) return error.InvalidImage;
            const len = std.mem.readInt(u16, d.bytes[d.at..][0..2], .big);
            if (len < 2 or len > d.bytes.len - d.at) return error.InvalidImage;
            const body = d.bytes[d.at + 2 .. d.at + len];
            d.at += len;
            switch (code) {
                marker.sof0, marker.sof1, marker.sof2 => {
                    d.progressive = code == marker.sof2;
                    try d.frame(body, options);
                },
                marker.dht => try d.huffmans(body),
                marker.dqt => try d.quantizers(body),
                marker.dri => {
                    if (body.len < 2) return error.InvalidImage;
                    d.restart = std.mem.readInt(u16, body[0..2], .big);
                },
                marker.sos => try d.scan(body),
                marker.app0 => if (std.mem.startsWith(u8, body, "JFIF\x00")) {
                    d.jfif = true;
                },
                marker.app14 => if (std.mem.startsWith(u8, body, "Adobe") and body.len >= 12) {
                    d.adobe = body[11];
                },
                // Arithmetic, lossless and hierarchical ones
                marker.sof2 + 1, marker.dht + 1...marker.dac, marker.dac + 1...marker.sof15 => return error.UnsupportedFormat,
                else => {},
            }
        }
        // A missing end is fine, a missing component isn't
        if (d.components.len == 0) return error.InvalidImage;
        for (d.components) |c| if (c.quant == null) return error.InvalidImage;
    }

    fn quantizers(d: *Decoder, body: []const u8) Error!void {
        var rest = body;
        while (rest.len > 0) {
            const wide = rest[0] >> 4 != 0;
            const size: usize = if (wide) 128 else 64;
            const index = rest[0] & 15;
            if (index > 3 or rest.len - 1 < size) return error.InvalidImage;
            var table: [64]u16 = undefined;
            for (zigzag, 0..) |to, i| table[to] = if (wide) std.mem.readInt(u16, rest[1 + i * 2 ..][0..2], .big) else rest[1 + i];
            d.quants[index] = table;
            rest = rest[1 + size ..];
        }
    }

    fn huffmans(d: *Decoder, body: []const u8) Error!void {
        var rest = body;
        while (rest.len > 0) {
            if (rest.len < 17) return error.InvalidImage;
            const index = rest[0] & 15;
            const counts = rest[1..17];
            var total: usize = 0;
            for (counts) |n| total += n;
            if (index > 3 or rest[0] >> 4 > 1 or total > 256 or rest.len - 17 < total) return error.InvalidImage;
            (if (rest[0] >> 4 == 0) &d.dc else &d.ac)[index] = try .init(counts, rest[17..][0..total]);
            rest = rest[17 + total ..];
        }
    }

    fn frame(d: *Decoder, body: []const u8, options: ReadOptions) Error!void {
        if (d.components.len != 0 or body.len < 6) return error.InvalidImage;
        if (body[0] != 8) return error.UnsupportedFormat;
        d.height = std.mem.readInt(u16, body[1..3], .big);
        d.width = std.mem.readInt(u16, body[3..5], .big);
        const n = body[5];
        if (d.width == 0 or n == 0 or body.len < 6 + @as(usize, n) * 3) return error.InvalidImage;
        // A height of 0 comes after the first scan, which no one writes
        if (d.height == 0 or n == 2 or n > 4) return error.UnsupportedFormat;
        if (@max(d.width, d.height) > options.max_side) return error.TooBig;

        const components = try d.arena.alloc(Component, n);
        for (components, 0..) |*c, i| {
            const at = body[6 + i * 3 ..][0..3];
            c.* = .{ .id = at[0], .h = at[1] >> 4, .v = at[1] & 15, .quant_index = at[2] };
            if (c.h < 1 or c.h > 4 or c.v < 1 or c.v > 4 or c.quant_index > 3) return error.InvalidImage;
            d.most_h = @max(d.most_h, c.h);
            d.most_v = @max(d.most_v, c.v);
        }
        for (components) |*c| {
            c.width = std.math.divCeil(u32, d.width * c.h, d.most_h) catch unreachable;
            c.height = std.math.divCeil(u32, d.height * c.v, d.most_v) catch unreachable;
            c.stride = @as(usize, d.mcusAcross()) * c.h;
            c.blocks = try d.arena.alloc([64]i16, c.stride * d.mcusDown() * c.v);
            @memset(c.blocks, @splat(0));
        }
        d.components = components;
    }

    fn mcusAcross(d: *const Decoder) u32 {
        return std.math.divCeil(u32, d.width, @as(u32, d.most_h) * 8) catch unreachable;
    }

    fn mcusDown(d: *const Decoder) u32 {
        return std.math.divCeil(u32, d.height, @as(u32, d.most_v) * 8) catch unreachable;
    }

    const Part = struct { c: *Component, dc: ?*const Huffman, ac: ?*const Huffman };

    fn scan(d: *Decoder, body: []const u8) Error!void {
        if (body.len < 1) return error.InvalidImage;
        const n = body[0];
        if (n < 1 or n > d.components.len or body.len < 4 + @as(usize, n) * 2) return error.InvalidImage;

        const end = body[1 + @as(usize, n) * 2 ..];
        var s: Scan = .{ .first = 0, .last = 63, .refine = false, .shift = 0 };
        if (d.progressive) {
            s = .{ .first = end[0], .last = end[1], .refine = end[2] >> 4 != 0, .shift = @intCast(end[2] & 15) };
            if (s.last > 63 or s.first > s.last or s.shift > 13) return error.InvalidImage;
            // The first coefficient has scans of its own, and the others are one component at a time
            if (if (s.first == 0) s.last != 0 else n != 1) return error.InvalidImage;
        }

        var parts: [4]Part = undefined;
        for (parts[0..n], 0..) |*p, i| {
            const id = body[1 + i * 2];
            const tables = body[2 + i * 2];
            const c = for (d.components) |*c| {
                if (c.id == id) break c;
            } else return error.InvalidImage;
            for (parts[0..i]) |other| if (other.c == c) return error.InvalidImage;
            if (tables >> 4 > 3 or tables & 15 > 3) return error.InvalidImage;
            p.* = .{
                .c = c,
                .dc = if (d.dc[tables >> 4]) |*h| h else null,
                .ac = if (d.ac[tables & 15]) |*h| h else null,
            };
            if (s.first == 0 and !s.refine and p.dc == null) return error.InvalidImage;
            if (s.last > 0 and p.ac == null) return error.InvalidImage;
            c.quant = c.quant orelse d.quants[c.quant_index] orelse return error.InvalidImage;
            c.last_dc = 0;
        }

        // One component's scan has only the blocks it needs, several fill their MCUs
        const alone = n == 1;
        const only = parts[0].c;
        const across = if (alone) (only.width + 7) / 8 else d.mcusAcross();
        const down = if (alone) (only.height + 7) / 8 else d.mcusDown();

        var bits: Bits = .{ .bytes = d.bytes, .at = d.at };
        // Blocks left of a run with nothing more in them
        var empty: u32 = 0;
        var until_restart = d.restart;
        for (0..down) |y| for (0..across) |x| {
            if (d.restart != 0) {
                if (until_restart == 0) {
                    try bits.restart();
                    for (parts[0..n]) |p| p.c.last_dc = 0;
                    empty = 0;
                    until_restart = d.restart;
                }
                until_restart -= 1;
            }
            if (alone) {
                try d.block(&bits, s, parts[0], &only.blocks[y * only.stride + x], &empty);
            } else for (parts[0..n]) |p| for (0..p.c.v) |by| for (0..p.c.h) |bx| {
                try d.block(&bits, s, p, &p.c.blocks[(y * p.c.v + by) * p.c.stride + x * p.c.h + bx], &empty);
            };
            if (bits.ranOut()) return error.InvalidImage;
        };
        d.at = bits.at;
    }

    fn block(d: *const Decoder, bits: *Bits, s: Scan, p: Part, out: *[64]i16, empty: *u32) Error!void {
        if (s.refine) {
            if (s.first == 0) {
                if (bits.bit()) out[0] |= @as(i16, 1) << s.shift;
                return;
            }
            return refineRest(bits, s, p.ac.?, out, empty);
        }
        if (s.first == 0) {
            const n = try bits.symbol(p.dc.?);
            if (n > 15) return error.InvalidImage;
            p.c.last_dc +%= bits.value(@intCast(n));
            out[0] = @truncate(p.c.last_dc << s.shift);
        }
        if (s.last == 0) return;
        if (empty.* > 0) {
            empty.* -= 1;
            return;
        }
        var k: usize = @max(s.first, 1);
        while (k <= s.last) : (k += 1) {
            const symbol = try bits.symbol(p.ac.?);
            const zeros = symbol >> 4;
            const size: u4 = @intCast(symbol & 15);
            if (size == 0) {
                if (zeros == 15) {
                    k += 15;
                    continue;
                }
                if (zeros > 0 and !d.progressive) return error.InvalidImage;
                empty.* = (@as(u32, 1) << @intCast(zeros)) + bits.take(@intCast(zeros)) - 1;
                return;
            }
            k += zeros;
            if (k > s.last) return error.InvalidImage;
            out[zigzag[k]] = @truncate(bits.value(size) << s.shift);
        }
    }

    /// One more bit for coefficients that have some, and those whose first bit this is.
    fn refineRest(bits: *Bits, s: Scan, ac: *const Huffman, out: *[64]i16, empty: *u32) Error!void {
        const one = @as(i16, 1) << s.shift;
        var k: usize = s.first;
        if (empty.* == 0) while (k <= s.last) : (k += 1) {
            const symbol = try bits.symbol(ac);
            var zeros = symbol >> 4;
            var new: i16 = 0;
            switch (symbol & 15) {
                0 => if (zeros < 15) {
                    empty.* = (@as(u32, 1) << @intCast(zeros)) + bits.take(@intCast(zeros));
                    break;
                },
                1 => new = if (bits.bit()) one else -one,
                else => return error.InvalidImage,
            }
            // Past `zeros` empty ones, refining the rest on the way
            while (k <= s.last) : (k += 1) {
                const c = &out[zigzag[k]];
                if (c.* != 0) {
                    refine(bits, c, one);
                } else if (zeros == 0) {
                    c.* = new;
                    break;
                } else zeros -= 1;
            }
        };
        if (empty.* > 0) {
            while (k <= s.last) : (k += 1) {
                const c = &out[zigzag[k]];
                if (c.* != 0) refine(bits, c, one);
            }
            empty.* -= 1;
        }
    }

    fn refine(bits: *Bits, c: *i16, one: i16) void {
        if (bits.bit() and c.* & one == 0) c.* +%= if (c.* > 0) one else -one;
    }

    /// Every component's blocks as samples.
    fn transform(d: *Decoder) Error!void {
        for (d.components) |*c| {
            c.samples = try d.arena.alloc(u8, c.blocks.len * 64);
            for (c.blocks, 0..) |*b, i| {
                const at = i / c.stride * c.stride * 64 + (i % c.stride) * 8;
                inverse(b, &c.quant.?, c.samples[at..], c.stride * 8);
            }
        }
    }

    const Colour = enum { gray, ycc, rgb, cmyk, ycck };

    fn colour(d: *const Decoder) Colour {
        const c = d.components;
        if (c.len == 1) return .gray;
        if (c.len == 4) return if (d.adobe == 2) .ycck else .cmyk;
        if (d.jfif) return .ycc;
        if (d.adobe) |a| return if (a == 0) .rgb else .ycc;
        return if (c[0].id == 'R' and c[1].id == 'G' and c[2].id == 'B') .rgb else .ycc;
    }

    fn write(d: *const Decoder, image: *RawImageData(RGBA8U)) Error!void {
        const kind = d.colour();
        var lines: [4][]u8 = undefined;
        // Doubling writes whole pairs
        for (lines[0..d.components.len]) |*l| l.* = try d.arena.alloc(u8, d.width + 1);
        for (0..d.height) |y| {
            for (d.components, 0..) |*c, i| d.line(c, @intCast(y), lines[i]);
            const out = image.data[y * d.width ..][0..d.width];
            switch (kind) {
                .gray => for (out, lines[0][0..d.width]) |*o, v| {
                    o.* = .{ .r = v, .g = v, .b = v };
                },
                .rgb => for (out, 0..) |*o, x| {
                    o.* = .{ .r = lines[0][x], .g = lines[1][x], .b = lines[2][x] };
                },
                .ycc => for (out, 0..) |*o, x| {
                    o.* = fromYcc(lines[0][x], lines[1][x], lines[2][x]);
                },
                .cmyk, .ycck => for (out, 0..) |*o, x| {
                    var p: RGBA8U = if (kind == .ycck) fromYcc(lines[0][x], lines[1][x], lines[2][x]) else .{ .r = lines[0][x], .g = lines[1][x], .b = lines[2][x] };
                    // YCCK's colour is cyan, magenta and yellow's opposite
                    if (kind == .ycck) p = .{ .r = 255 - p.r, .g = 255 - p.g, .b = 255 - p.b };
                    // Adobe stores how much light is left, others how much ink
                    const flip: u8 = if (d.adobe != null) 0 else 255;
                    const light = lines[3][x] ^ flip;
                    o.* = .{ .r = times(p.r ^ flip, light), .g = times(p.g ^ flip, light), .b = times(p.b ^ flip, light) };
                },
            }
        }
    }

    /// Row `y` of the image from `c`, smoothed the way libjpeg does where it has half the samples.
    fn line(d: *const Decoder, c: *const Component, y: u32, out: []u8) void {
        const half_x = c.h * 2 == d.most_h;
        const half_y = c.v * 2 == d.most_v;
        const full_x = c.h == d.most_h;
        const full_y = c.v == d.most_v;
        if (full_x and full_y) return @memcpy(out[0..d.width], c.row(y));
        if (half_x and full_y and c.width > 2) {
            const in = c.row(y);
            for (in, 0..) |v, x| {
                const mid = @as(u32, v) * 3;
                out[x * 2] = if (x == 0) v else @intCast((mid + in[x - 1] + 1) / 4);
                if (x * 2 + 1 < out.len) out[x * 2 + 1] = if (x + 1 == in.len) v else @intCast((mid + in[x + 1] + 2) / 4);
            }
            return;
        }
        if (half_y and (full_x or (half_x and c.width > 2))) {
            const near = c.row(y / 2);
            const far = c.row(if (y % 2 == 0) (y / 2) -| 1 else @min(y / 2 + 1, c.height - 1));
            if (full_x) {
                for (out[0..d.width], near, far) |*o, n, f| o.* = @intCast((@as(u32, n) * 3 + f + 1 + y % 2) / 4);
                return;
            }
            var before: u32 = 0;
            var here = @as(u32, near[0]) * 3 + far[0];
            for (0..near.len) |x| {
                const after = if (x + 1 < near.len) @as(u32, near[x + 1]) * 3 + far[x + 1] else here;
                out[x * 2] = @intCast(if (x == 0) (here * 4 + 8) / 16 else (here * 3 + before + 8) / 16);
                if (x * 2 + 1 < out.len) out[x * 2 + 1] = @intCast((here * 3 + after + 7) / 16);
                before = here;
                here = after;
            }
            return;
        }
        const in = c.row(y * c.v / d.most_v);
        for (out[0..d.width], 0..) |*o, x| o.* = in[x * c.h / d.most_h];
    }
};

fn times(a: u8, b: u8) u8 {
    return @intCast((@as(u32, a) * b + 127) / 255);
}

fn clamp(v: i32) u8 {
    return @intCast(std.math.clamp(v, 0, 255));
}

fn fromYcc(luma: u8, blue: u8, red: u8) RGBA8U {
    const y: i32 = luma;
    const cb = @as(i32, blue) - 128;
    const cr = @as(i32, red) - 128;
    const half = 1 << 15;
    return .{
        .r = clamp(y + ((91881 * cr + half) >> 16)),
        .g = clamp(y + ((-22554 * cb - 46802 * cr + half) >> 16)),
        .b = clamp(y + ((116130 * cb + half) >> 16)),
    };
}

const Eight = @Vector(8, i32);

/// A block's samples, by libjpeg's accurate integer transform.
fn inverse(block: *const [64]i16, quant: *const [64]u16, out: []u8, stride: usize) void {
    var rows: [8]Eight = undefined;
    for (&rows, 0..) |*r, i| {
        const c: @Vector(8, i16) = block[i * 8 ..][0..8].*;
        const q: @Vector(8, u16) = quant[i * 8 ..][0..8].*;
        r.* = @as(Eight, c) *% @as(Eight, q);
    }
    pass(&rows, 11);
    rows = transposed(rows);
    pass(&rows, 18);
    rows = transposed(rows);
    for (rows, 0..) |r, i| {
        const samples = std.math.clamp(r +% @as(Eight, @splat(128)), @as(Eight, @splat(0)), @as(Eight, @splat(255)));
        out[i * stride ..][0..8].* = @as(@Vector(8, u8), @intCast(samples));
    }
}

fn transposed(rows: [8]Eight) [8]Eight {
    const in: [8][8]i32 = @bitCast(rows);
    var out: [8][8]i32 = undefined;
    for (in, 0..) |r, y| for (r, 0..) |v, x| {
        out[x][y] = v;
    };
    return @bitCast(out);
}

fn pass(v: *[8]Eight, comptime shift: u5) void {
    const k = struct {
        fn by(a: Eight, comptime n: i32) Eight {
            return a *% @as(Eight, @splat(n));
        }
        fn up(a: Eight) Eight {
            return a << @splat(13);
        }
        fn down(a: Eight) Eight {
            return (a +% @as(Eight, @splat(1 << (shift - 1)))) >> @splat(shift);
        }
    };
    const even = k.by(v[2] +% v[6], 4433);
    const e2 = even +% k.by(v[6], -15137);
    const e3 = even +% k.by(v[2], 6270);
    const e0 = k.up(v[0] +% v[4]);
    const e1 = k.up(v[0] -% v[4]);
    const a = [4]Eight{ e0 +% e3, e1 +% e2, e1 -% e2, e0 -% e3 };

    const z1 = k.by(v[7] +% v[1], -7373);
    const z2 = k.by(v[5] +% v[3], -20995);
    const z5 = k.by(v[7] +% v[3] +% v[5] +% v[1], 9633);
    const z3 = k.by(v[7] +% v[3], -16069) +% z5;
    const z4 = k.by(v[5] +% v[1], -3196) +% z5;
    const b = [4]Eight{
        k.by(v[1], 12299) +% z1 +% z4,
        k.by(v[3], 25172) +% z2 +% z3,
        k.by(v[5], 16819) +% z2 +% z4,
        k.by(v[7], 2446) +% z1 +% z3,
    };
    inline for (0..4) |i| {
        v[i] = k.down(a[i] +% b[i]);
        v[7 - i] = k.down(a[i] -% b[i]);
    }
}

/// A JPEG file's image as RGBA, as it's stored: turning it the way its EXIF says is up to you. Call
/// `deinit` on it.
pub fn decode(gpa: std.mem.Allocator, bytes: []const u8, options: ReadOptions) Error!*RawImageData(RGBA8U) {
    if (!std.mem.startsWith(u8, bytes, &magic)) return error.InvalidImage;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var d: Decoder = .{ .arena = arena.allocator(), .bytes = bytes };
    try d.run(options);
    try d.transform();
    const image = try RawImageData(RGBA8U).init(gpa, .{ .width = d.width, .height = d.height });
    errdefer image.deinit();
    try d.write(image);
    return image;
}

test "damaged files are refused, or read as something" {
    const gpa = std.testing.allocator;
    const resources = @import("../testing.zig");
    for ([_][]const u8{ "files/ziggy_420.jpg", "files/ziggy_progressive.jpg", "files/ziggy_restart.jpg" }) |name| {
        const bytes = try resources.readResource(name);
        defer gpa.free(bytes);
        try std.testing.expectError(error.TooBig, decode(gpa, bytes, .{ .max_side = 36 }));
        for (0..bytes.len) |n| if (decode(gpa, bytes[0..n], .{})) |image| image.deinit() else |err| try std.testing.expect(err == error.InvalidImage);
        // Cut inside its first scan
        try std.testing.expectError(error.InvalidImage, decode(gpa, bytes[0 .. bytes.len / 2], .{}));

        var random: std.Random.DefaultPrng = .init(1);
        const r = random.random();
        const broken = try gpa.alloc(u8, bytes.len);
        defer gpa.free(broken);
        for (0..2000) |_| {
            @memcpy(broken, bytes);
            for (0..r.intRangeAtMost(usize, 1, 4)) |_| broken[r.uintLessThan(usize, broken.len)] = r.int(u8);
            // Small sides, or a damaged size costs a lot of time
            if (decode(gpa, broken, .{ .max_side = 512 })) |image| image.deinit() else |err| try std.testing.expect(err != error.OutOfMemory);
        }
    }
}

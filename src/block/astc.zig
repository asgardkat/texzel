//! ASTC decoding, 2D blocks in the LDR profile.
//!
//! Every block is 128 bits, stored little endian, whatever its footprint. Color endpoints are packed
//! from the bottom of the block and the weights from the top down, both with integer sequence
//! encoding. Follows the Khronos Data Format Specification's ASTC chapter.
//!
//! Decodes to 8 bits per channel the way the spec's decode_unorm8 mode does. HDR blocks give the error
//! color, as the LDR profile requires.

const std = @import("std");

const RGBA8U = @import("../pixel_formats.zig").RGBA8U;
const testing = @import("../testing.zig");

/// An ASTC block covering `width` x `height` texels.
pub fn ASTCBlock(comptime width: u8, comptime height: u8) type {
    return extern struct {
        const Self = @This();

        pub const TexelFormat = RGBA8U;

        pub const texel_width = width;
        pub const texel_height = height;
        pub const texel_count = @as(usize, width) * height;

        pub const EncodeOptions = struct {};
        pub const DecodeOptions = struct {
            /// sRGB textures blend their endpoints a little differently, which can change the lowest bit.
            /// The output is still sRGB encoded, this doesn't convert it to linear.
            srgb: bool = false,
        };

        bytes: [16]u8,

        pub fn decodeBlock(self: *const Self, options: DecodeOptions) [texel_count]TexelFormat {
            return decode(width, height, std.mem.readInt(u128, &self.bytes, .little), options.srgb);
        }

        pub fn encodeBlock(_: [texel_count]TexelFormat, _: EncodeOptions) Self {
            @compileError("texzel can't encode ASTC yet");
        }
    };
}

/// What the spec says to output for blocks that can't be decoded.
const error_color: RGBA8U = .{ .r = 255, .g = 0, .b = 255, .a = 255 };

fn decode(comptime width: u8, comptime height: u8, block: u128, srgb: bool) [@as(usize, width) * height]RGBA8U {
    const texel_count = @as(usize, width) * height;
    const error_block: [texel_count]RGBA8U = @splat(error_color);

    const block_mode: u11 = @intCast(bits(block, 0, 11));
    if (block_mode & 0x1FF == 0x1FC) return decodeVoidExtent(texel_count, block);

    const mode = BlockMode.decode(block_mode) orelse return error_block;
    if (mode.grid_width > width or mode.grid_height > height) return error_block;

    const planes: usize = if (mode.dual_plane) 2 else 1;
    const weight_count = @as(usize, mode.grid_width) * mode.grid_height * planes;
    if (weight_count > 64) return error_block;
    const weight_bits = mode.weight_range.bitCount(weight_count);
    if (weight_bits < 24 or weight_bits > 96) return error_block;

    const partition_count: usize = @intCast(bits(block, 11, 2) + 1);
    if (partition_count == 4 and mode.dual_plane) return error_block;

    // Color endpoint modes, and where the color data sits
    var endpoint_modes: [4]u4 = undefined;
    var partition_seed: u32 = 0;
    var color_start: usize = 17;
    var below_weights: usize = 128 - weight_bits;
    if (partition_count == 1) {
        endpoint_modes[0] = @intCast(bits(block, 13, 4));
    } else {
        partition_seed = @intCast(bits(block, 13, 10));
        color_start = 29;
        const low: u32 = @intCast(bits(block, 23, 6));
        const selector = low & 3;
        if (selector == 0) {
            // Every partition shares one mode
            for (endpoint_modes[0..partition_count]) |*m| m.* = @intCast(low >> 2);
        } else {
            // A class per partition, one above or equal to `selector - 1`, then 2 bits each. The bits
            // past the first 6 sit just under the weights.
            const extra = 3 * partition_count - 4;
            below_weights -= extra;
            const encoded = low | (@as(u32, @intCast(bits(block, below_weights, extra))) << 6);
            for (endpoint_modes[0..partition_count], 0..) |*m, i| {
                const class = selector - 1 + ((encoded >> @intCast(2 + i)) & 1);
                const low_bits = (encoded >> @intCast(2 + partition_count + 2 * i)) & 3;
                m.* = @intCast((class << 2) | low_bits);
            }
        }
    }

    // The channel that uses the second plane of weights
    var plane2_channel: usize = 4;
    if (mode.dual_plane) {
        below_weights -= 2;
        plane2_channel = @intCast(bits(block, below_weights, 2));
    }

    if (below_weights < color_start) return error_block;

    var value_count: usize = 0;
    for (endpoint_modes[0..partition_count]) |m| {
        // These are the HDR modes
        switch (m) {
            2, 3, 7, 11, 14, 15 => return error_block,
            else => {},
        }
        value_count += 2 * (@as(usize, m >> 2) + 1);
    }
    if (value_count > 18) return error_block;

    // Colors use the finest range their bits allow
    const color_range = colorRange(value_count, below_weights - color_start) orelse return error_block;
    var color_values: [18]u8 = undefined;
    decodeIse(block, color_start, below_weights, color_range, color_values[0..value_count]);
    for (color_values[0..value_count]) |*v| v.* = color_unquantize[@backingInt(color_range)][v.*];

    var endpoints: [4][2][4]i32 = undefined;
    var next: usize = 0;
    for (endpoint_modes[0..partition_count], 0..) |m, p| {
        const count = 2 * (@as(usize, m >> 2) + 1);
        endpoints[p] = decodeEndpoints(m, color_values[next..][0..count]);
        next += count;
    }

    // Weights are packed from bit 127 down, which is reading the reversed block from the bottom
    var packed_weights: [64]u8 = undefined;
    decodeIse(@bitReverse(block), 0, weight_bits, mode.weight_range, packed_weights[0..weight_count]);

    // Split the planes apart, padded so the infill can read one past the grid's edge
    var grid: [2][64 + 16]u8 = @splat(@splat(0));
    for (0..weight_count / planes) |i| {
        for (0..planes) |plane| {
            grid[plane][i] = weight_unquantize[@backingInt(mode.weight_range)][packed_weights[i * planes + plane]];
        }
    }

    const partitions: PartitionSelector = .init(partition_seed, partition_count, texel_count < 31);

    // Where each column and row samples the weight grid, the infill splits into the two axes
    const columns = axisSamples(width, mode.grid_width);
    const rows = axisSamples(height, mode.grid_height);

    // Widen every endpoint to 16 bits up front so each texel blends its 4 channels at once.
    // Alpha stays linear in sRGB textures.
    var widened: [4][2]Channels = undefined;
    for (endpoints[0..partition_count], widened[0..partition_count]) |e, *w| {
        for (e, w) |endpoint, *channels| {
            var lanes: [4]u32 = undefined;
            for (&lanes, endpoint, 0..) |*lane, value, ch| lane.* = widen(value, srgb and ch < 3);
            channels.* = lanes;
        }
    }
    const plane2_lanes = std.simd.iota(u32, 4) == @as(Channels, @splat(@intCast(plane2_channel)));

    var texels: [texel_count]RGBA8U = undefined;
    for (0..height) |y| {
        for (0..width) |x| {
            const weight = infill(&grid[0], mode.grid_width, columns[x], rows[y]);
            const weight2 = if (mode.dual_plane) infill(&grid[1], mode.grid_width, columns[x], rows[y]) else weight;
            const weights = @select(u32, plane2_lanes, @as(Channels, @splat(weight2)), @as(Channels, @splat(weight)));

            const partition = if (partition_count > 1) partitions.select(x, y) else 0;
            const e = widened[partition];

            // The blend at 16 bits, keeping the top 8
            const blended = ((e[0] * (@as(Channels, @splat(64)) - weights) + e[1] * weights + @as(Channels, @splat(32))) >> @splat(6)) >> @splat(8);
            const out: [4]u32 = blended;
            texels[y * width + x] = .{ .r = @intCast(out[0]), .g = @intCast(out[1]), .b = @intCast(out[2]), .a = @intCast(out[3]) };
        }
    }
    return texels;
}

/// The four channels of a texel, one per lane.
const Channels = @Vector(4, u32);

/// Endpoints are blended at 16 bits. Linear ones widen by repeating their byte, sRGB ones by adding a half.
fn widen(e: i32, srgb: bool) u32 {
    const v: u32 = @intCast(e);
    return (v << 8) | (if (srgb) 0x80 else v);
}

fn decodeVoidExtent(comptime texel_count: usize, block: u128) [texel_count]RGBA8U {
    const error_block: [texel_count]RGBA8U = @splat(error_color);

    // HDR constant colors aren't allowed in the LDR profile, and bits 10 and 11 are reserved as ones
    if (bits(block, 9, 1) == 1 or bits(block, 10, 2) != 3) return error_block;

    // The extent is a hint for samplers. All ones means there isn't one, otherwise it must not be empty.
    const s_min = bits(block, 12, 13);
    const s_max = bits(block, 25, 13);
    const t_min = bits(block, 38, 13);
    const t_max = bits(block, 51, 13);
    const no_extent = s_min == 0x1FFF and s_max == 0x1FFF and t_min == 0x1FFF and t_max == 0x1FFF;
    if (!no_extent and (s_min >= s_max or t_min >= t_max)) return error_block;

    // 16 bit UNORM channels, of which 8 bit decoding keeps the top byte
    const color: RGBA8U = .{
        .r = @intCast(bits(block, 64 + 8, 8)),
        .g = @intCast(bits(block, 80 + 8, 8)),
        .b = @intCast(bits(block, 96 + 8, 8)),
        .a = @intCast(bits(block, 112 + 8, 8)),
    };
    return @splat(color);
}

/// `count` bits of `value` starting at bit `start`.
fn bits(value: u128, start: usize, count: usize) u128 {
    if (count == 0) return 0;
    const shifted = value >> @intCast(start);
    if (count >= 128) return shifted;
    return shifted & ((@as(u128, 1) << @intCast(count)) - 1);
}

// Block mode

const BlockMode = struct {
    grid_width: u8,
    grid_height: u8,
    weight_range: Range,
    dual_plane: bool,

    /// `null` for reserved modes.
    fn decode(mode: u11) ?BlockMode {
        const m: u32 = mode;
        const high_precision = (m >> 9) & 1;
        var dual = (m >> 10) & 1 == 1;
        var precision = high_precision;
        var width: u32 = undefined;
        var height: u32 = undefined;
        var r: u32 = undefined;

        const a = (m >> 5) & 3;
        if (m & 3 != 0) {
            r = ((m >> 4) & 1) | ((m & 3) << 1);
            const b = (m >> 7) & 3;
            switch ((m >> 2) & 3) {
                0 => {
                    width = b + 4;
                    height = a + 2;
                },
                1 => {
                    width = b + 8;
                    height = a + 2;
                },
                2 => {
                    width = a + 2;
                    height = b + 8;
                },
                3 => if ((m >> 8) & 1 == 1) {
                    width = (b & 1) + 2;
                    height = a + 2;
                } else {
                    width = a + 2;
                    height = (b & 1) + 6;
                },
                else => unreachable,
            }
        } else {
            if (m & 15 == 0) return null;
            r = ((m >> 4) & 1) | (((m >> 2) & 3) << 1);
            switch ((m >> 7) & 3) {
                0 => {
                    width = 12;
                    height = a + 2;
                },
                1 => {
                    width = a + 2;
                    height = 12;
                },
                2 => {
                    // Bits 9 and 10 are the second dimension here, not precision and dual plane
                    width = a + 6;
                    height = ((m >> 9) & 3) + 6;
                    dual = false;
                    precision = 0;
                },
                3 => switch (a) {
                    0 => {
                        width = 6;
                        height = 10;
                    },
                    1 => {
                        width = 10;
                        height = 6;
                    },
                    else => return null,
                },
                else => unreachable,
            }
        }

        if (r < 2) return null;
        return .{
            .grid_width = @intCast(width),
            .grid_height = @intCast(height),
            .weight_range = @fromBackingInt(@intCast((r - 2) + 6 * precision)),
            .dual_plane = dual,
        };
    }
};

// Integer sequence encoding

/// The value ranges of integer sequence encoding, each a number of bits plus maybe a trit or a quint.
const Range = enum(u5) {
    levels_2,
    levels_3,
    levels_4,
    levels_5,
    levels_6,
    levels_8,
    levels_10,
    levels_12,
    levels_16,
    levels_20,
    levels_24,
    levels_32,
    levels_40,
    levels_48,
    levels_64,
    levels_80,
    levels_96,
    levels_128,
    levels_160,
    levels_192,
    levels_256,

    const Encoding = struct { bits: u4, trit: bool = false, quint: bool = false };

    const encodings = [_]Encoding{
        .{ .bits = 1 },                .{ .bits = 0, .trit = true }, .{ .bits = 2 },
        .{ .bits = 0, .quint = true }, .{ .bits = 1, .trit = true }, .{ .bits = 3 },
        .{ .bits = 1, .quint = true }, .{ .bits = 2, .trit = true }, .{ .bits = 4 },
        .{ .bits = 2, .quint = true }, .{ .bits = 3, .trit = true }, .{ .bits = 5 },
        .{ .bits = 3, .quint = true }, .{ .bits = 4, .trit = true }, .{ .bits = 6 },
        .{ .bits = 4, .quint = true }, .{ .bits = 5, .trit = true }, .{ .bits = 7 },
        .{ .bits = 5, .quint = true }, .{ .bits = 6, .trit = true }, .{ .bits = 8 },
    };

    fn encoding(r: Range) Encoding {
        return encodings[@backingInt(r)];
    }

    /// Bits needed to store `count` values.
    fn bitCount(r: Range, count: usize) usize {
        const e = r.encoding();
        var total = count * e.bits;
        if (e.trit) total += (8 * count + 4) / 5;
        if (e.quint) total += (7 * count + 2) / 3;
        return total;
    }
};

/// The finest range that fits `count` color values in `available` bits. Below 6 levels isn't allowed.
fn colorRange(count: usize, available: usize) ?Range {
    var r: usize = @backingInt(Range.levels_256);
    while (r >= @backingInt(Range.levels_6)) : (r -= 1) {
        const range: Range = @fromBackingInt(@intCast(r));
        if (range.bitCount(count) <= available) return range;
    }
    return null;
}

/// Reads `out.len` values packed from bit `start` of `stream`. Bits at or past `end` read as zero,
/// which is how the spec fills out a final partial group of trits or quints.
fn decodeIse(stream: u128, start: usize, end: usize, range: Range, out: []u8) void {
    const e = range.encoding();
    const reader: BitReader = .{ .stream = stream, .pos = start, .end = end };
    var r = reader;

    if (e.trit) {
        var i: usize = 0;
        while (i < out.len) : (i += 5) {
            // Five values with the 8 bits that pack their trits woven in between
            var m: [5]u32 = undefined;
            var t: u32 = 0;
            m[0] = r.read(e.bits);
            t |= r.read(2);
            m[1] = r.read(e.bits);
            t |= r.read(2) << 2;
            m[2] = r.read(e.bits);
            t |= r.read(1) << 4;
            m[3] = r.read(e.bits);
            t |= r.read(2) << 5;
            m[4] = r.read(e.bits);
            t |= r.read(1) << 7;

            const trits = trit_table[t];
            for (0..5) |j| {
                if (i + j < out.len) out[i + j] = @intCast((@as(u32, trits[j]) << e.bits) | m[j]);
            }
        }
    } else if (e.quint) {
        var i: usize = 0;
        while (i < out.len) : (i += 3) {
            var m: [3]u32 = undefined;
            var q: u32 = 0;
            m[0] = r.read(e.bits);
            q |= r.read(3);
            m[1] = r.read(e.bits);
            q |= r.read(2) << 3;
            m[2] = r.read(e.bits);
            q |= r.read(2) << 5;

            const quints = quint_table[q];
            for (0..3) |j| {
                if (i + j < out.len) out[i + j] = @intCast((@as(u32, quints[j]) << e.bits) | m[j]);
            }
        }
    } else {
        for (out) |*v| v.* = @intCast(r.read(e.bits));
    }
}

const BitReader = struct {
    stream: u128,
    pos: usize,
    end: usize,

    fn read(r: *BitReader, count: u4) u32 {
        if (count == 0) return 0;
        const start = r.pos;
        r.pos += count;
        if (start >= r.end) return 0;
        const available = @min(count, r.end - start);
        return @intCast(bits(r.stream, start, available));
    }
};

/// The 5 trits each 8 bit packing stands for, worked out once from the spec's decoding steps.
const trit_table: [256][5]u8 = blk: {
    @setEvalBranchQuota(100_000);
    var table: [256][5]u8 = undefined;
    for (&table, 0..) |*entry, t| {
        const bit = struct {
            fn get(v: u32, i: u5) u32 {
                return (v >> i) & 1;
            }
        }.get;
        var c: u32 = undefined;
        var t4: u32 = undefined;
        var t3: u32 = undefined;
        if ((t >> 2) & 7 == 7) {
            c = (((t >> 5) & 7) << 2) | (t & 3);
            t4 = 2;
            t3 = 2;
        } else {
            c = t & 31;
            if ((t >> 5) & 3 == 3) {
                t4 = 2;
                t3 = bit(t, 7);
            } else {
                t4 = bit(t, 7);
                t3 = (t >> 5) & 3;
            }
        }
        var t2: u32 = undefined;
        var t1: u32 = undefined;
        var t0: u32 = undefined;
        if (c & 3 == 3) {
            t2 = 2;
            t1 = bit(c, 4);
            t0 = (bit(c, 3) << 1) | (bit(c, 2) & ~bit(c, 3) & 1);
        } else if ((c >> 2) & 3 == 3) {
            t2 = 2;
            t1 = 2;
            t0 = c & 3;
        } else {
            t2 = bit(c, 4);
            t1 = (c >> 2) & 3;
            t0 = (bit(c, 1) << 1) | (bit(c, 0) & ~bit(c, 1) & 1);
        }
        entry.* = .{ @intCast(t0), @intCast(t1), @intCast(t2), @intCast(t3), @intCast(t4) };
    }
    break :blk table;
};

/// The 3 quints each 7 bit packing stands for.
const quint_table: [128][3]u8 = blk: {
    @setEvalBranchQuota(100_000);
    var table: [128][3]u8 = undefined;
    for (&table, 0..) |*entry, q| {
        const bit = struct {
            fn get(v: u32, i: u5) u32 {
                return (v >> i) & 1;
            }
        }.get;
        var q0: u32 = undefined;
        var q1: u32 = undefined;
        var q2: u32 = undefined;
        if ((q >> 1) & 3 == 3 and (q >> 5) & 3 == 0) {
            const not_q0 = ~bit(q, 0) & 1;
            q2 = (bit(q, 0) << 2) | ((bit(q, 4) & not_q0) << 1) | (bit(q, 3) & not_q0);
            q1 = 4;
            q0 = 4;
        } else {
            var c: u32 = undefined;
            if ((q >> 1) & 3 == 3) {
                q2 = 4;
                c = (((q >> 3) & 3) << 3) | ((~(q >> 5) & 3) << 1) | bit(q, 0);
            } else {
                q2 = (q >> 5) & 3;
                c = q & 31;
            }
            if (c & 7 == 5) {
                q1 = 4;
                q0 = (c >> 3) & 3;
            } else {
                q1 = (c >> 3) & 3;
                q0 = c & 7;
            }
        }
        entry.* = .{ @intCast(q0), @intCast(q1), @intCast(q2) };
    }
    break :blk table;
};

// Unquantization

/// Spreads an `from` bit value over `to` bits by repeating it.
fn replicate(value: u32, from: u5, to: u5) u32 {
    var result: u32 = 0;
    var filled: u5 = 0;
    while (filled < to) {
        const take = @min(from, to - filled);
        result = (result << take) | (value >> (from - take));
        filled += take;
    }
    return result;
}

/// The spec's unquantization bit patterns, read high bit first. '0' is a zero and a letter is that bit
/// of the value's low bits, 'a' being bit 0.
fn pattern(comptime p: []const u8, m: u32) u32 {
    var result: u32 = 0;
    for (p) |ch| {
        result <<= 1;
        if (ch != '0') result |= (m >> @intCast(ch - 'a')) & 1;
    }
    return result;
}

/// Color values from each range mapped to 0..255.
const color_unquantize: [21][256]u8 = blk: {
    @setEvalBranchQuota(100_000);
    var tables: [21][256]u8 = @splat(@splat(0));
    for (0..21) |ri| {
        const e = Range.encodings[ri];
        const levels: u32 = (@as(u32, 1) << e.bits) * (if (e.trit) 3 else if (e.quint) 5 else 1);
        if (levels < 6) continue;
        for (0..levels) |v| {
            const m = v & ((@as(u32, 1) << e.bits) - 1);
            const d = v >> e.bits;
            tables[ri][v] = if (!e.trit and !e.quint)
                @intCast(replicate(@intCast(v), e.bits, 8))
            else blk2: {
                const a: u32 = if (m & 1 == 1) 0x1FF else 0;
                const b: u32, const c: u32 = if (e.trit) switch (e.bits) {
                    1 => .{ 0, 204 },
                    2 => .{ pattern("b000b0bb0", m), 93 },
                    3 => .{ pattern("cb000cbcb", m), 44 },
                    4 => .{ pattern("dcb000dcb", m), 22 },
                    5 => .{ pattern("edcb000ed", m), 11 },
                    6 => .{ pattern("fedcb000f", m), 5 },
                    else => unreachable,
                } else switch (e.bits) {
                    1 => .{ 0, 113 },
                    2 => .{ pattern("b0000bb00", m), 54 },
                    3 => .{ pattern("cb0000cbc", m), 26 },
                    4 => .{ pattern("dcb0000dc", m), 13 },
                    5 => .{ pattern("edcb0000e", m), 6 },
                    else => unreachable,
                };
                const t = (d * c + b) ^ a;
                break :blk2 @intCast((a & 0x80) | ((t >> 2) & 0x7F));
            };
        }
    }
    break :blk tables;
};

/// Weight values from the 12 weight ranges mapped to 0..64.
const weight_unquantize: [12][32]u8 = blk: {
    var tables: [12][32]u8 = @splat(@splat(0));
    for (0..12) |ri| {
        const e = Range.encodings[ri];
        const levels: u32 = (@as(u32, 1) << e.bits) * (if (e.trit) 3 else if (e.quint) 5 else 1);
        for (0..levels) |v| {
            const m = v & ((@as(u32, 1) << e.bits) - 1);
            const d = v >> e.bits;
            var result: u32 = undefined;
            if (!e.trit and !e.quint) {
                result = replicate(@intCast(v), e.bits, 6);
            } else if (e.bits == 0) {
                // Bare trits and quints spread evenly
                result = if (e.trit) d * 32 else d * 16;
            } else {
                const a: u32 = if (m & 1 == 1) 0x7F else 0;
                const b: u32, const c: u32 = if (e.trit) switch (e.bits) {
                    1 => .{ 0, 50 },
                    2 => .{ pattern("b000b0b", m), 23 },
                    3 => .{ pattern("cb000cb", m), 11 },
                    else => unreachable,
                } else switch (e.bits) {
                    1 => .{ 0, 28 },
                    2 => .{ pattern("b0000b0", m), 13 },
                    else => unreachable,
                };
                const t = (d * c + b) ^ a;
                result = (a & 0x20) | ((t >> 2) & 0x3F);
            }
            // Stretch 0..63 to 0..64, the bare trits and quints already land there
            if (!(e.bits == 0 and (e.trit or e.quint)) and result > 32) result += 1;
            tables[ri][v] = @intCast(result);
        }
    }
    break :blk tables;
};

// Color endpoints

/// Turns a mode's unquantized values into two RGBA endpoints. Only takes LDR modes.
fn decodeEndpoints(mode: u4, v: []const u8) [2][4]i32 {
    var x: [8]i32 = undefined;
    for (v, 0..) |value, i| x[i] = value;

    return switch (mode) {
        // Luminance
        0 => .{ .{ x[0], x[0], x[0], 255 }, .{ x[1], x[1], x[1], 255 } },
        1 => blk: {
            const l0 = (x[0] >> 2) | (x[1] & 0xC0);
            const l1 = @min(255, l0 + (x[1] & 0x3F));
            break :blk .{ .{ l0, l0, l0, 255 }, .{ l1, l1, l1, 255 } };
        },
        // Luminance and alpha
        4 => .{ .{ x[0], x[0], x[0], x[2] }, .{ x[1], x[1], x[1], x[3] } },
        5 => blk: {
            bitTransferSigned(&x[1], &x[0]);
            bitTransferSigned(&x[3], &x[2]);
            const l1 = clamp(x[0] + x[1]);
            break :blk .{ .{ x[0], x[0], x[0], x[2] }, .{ l1, l1, l1, clamp(x[2] + x[3]) } };
        },
        // RGB scaled by a shared factor
        6 => .{ .{ (x[0] * x[3]) >> 8, (x[1] * x[3]) >> 8, (x[2] * x[3]) >> 8, 255 }, .{ x[0], x[1], x[2], 255 } },
        10 => .{ .{ (x[0] * x[3]) >> 8, (x[1] * x[3]) >> 8, (x[2] * x[3]) >> 8, x[4] }, .{ x[0], x[1], x[2], x[5] } },
        // RGB(A) direct
        8, 12 => blk: {
            const a0: i32, const a1: i32 = if (mode == 12) .{ x[6], x[7] } else .{ 255, 255 };
            // Swapping the endpoints signals blue contraction
            if (x[1] + x[3] + x[5] >= x[0] + x[2] + x[4]) {
                break :blk .{ .{ x[0], x[2], x[4], a0 }, .{ x[1], x[3], x[5], a1 } };
            }
            break :blk .{ blueContract(x[1], x[3], x[5], a1), blueContract(x[0], x[2], x[4], a0) };
        },
        // RGB(A) base plus offset
        9, 13 => blk: {
            bitTransferSigned(&x[1], &x[0]);
            bitTransferSigned(&x[3], &x[2]);
            bitTransferSigned(&x[5], &x[4]);
            var a0: i32 = 255;
            var a1: i32 = 255;
            if (mode == 13) {
                bitTransferSigned(&x[7], &x[6]);
                a0 = x[6];
                a1 = x[6] + x[7];
            }
            if (x[1] + x[3] + x[5] >= 0) {
                break :blk .{
                    .{ x[0], x[2], x[4], a0 },
                    .{ clamp(x[0] + x[1]), clamp(x[2] + x[3]), clamp(x[4] + x[5]), clamp(a1) },
                };
            }
            const e0 = blueContract(x[0] + x[1], x[2] + x[3], x[4] + x[5], a1);
            const e1 = blueContract(x[0], x[2], x[4], a0);
            break :blk .{ clampColor(e0), clampColor(e1) };
        },
        else => unreachable,
    };
}

/// Moves the top bit of `a` into `b` and leaves `a` as a signed 6 bit offset.
fn bitTransferSigned(a: *i32, b: *i32) void {
    b.* = (b.* >> 1) | (a.* & 0x80);
    a.* = (a.* >> 1) & 0x3F;
    if (a.* & 0x20 != 0) a.* -= 0x40;
}

fn blueContract(r: i32, g: i32, b: i32, a: i32) [4]i32 {
    return .{ (r + b) >> 1, (g + b) >> 1, b, a };
}

fn clamp(v: i32) i32 {
    return std.math.clamp(v, 0, 255);
}

fn clampColor(c: [4]i32) [4]i32 {
    return .{ clamp(c[0]), clamp(c[1]), clamp(c[2]), clamp(c[3]) };
}

// Weights and partitions

/// Where a texel samples the weight grid along one axis: the grid cell, and how far into it in 16ths.
const Sample = struct {
    cell: u32,
    fraction: u32,
};

fn axisSamples(comptime size: u8, grid_size: u32) [size]Sample {
    const step = (1024 + @as(u32, size) / 2) / (@as(u32, size) - 1);
    var samples: [size]Sample = undefined;
    for (&samples, 0..) |*sample, i| {
        const g = (step * @as(u32, @intCast(i)) * (grid_size - 1) + 32) >> 6;
        sample.* = .{ .cell = g >> 4, .fraction = g & 15 };
    }
    return samples;
}

/// A weight bilinearly sampled from the grid.
fn infill(grid: *const [80]u8, grid_width: u32, column: Sample, row: Sample) u32 {
    const fs = column.fraction;
    const ft = row.fraction;
    const w11 = (fs * ft + 8) >> 4;
    const w10 = ft - w11;
    const w01 = fs - w11;
    // Adding w11 first keeps the unsigned sum from dipping below zero part way
    const w00 = 16 + w11 - fs - ft;

    const v0 = column.cell + row.cell * grid_width;
    const p00: u32 = grid[v0];
    const p01: u32 = grid[v0 + 1];
    const p10: u32 = grid[v0 + grid_width];
    const p11: u32 = grid[v0 + grid_width + 1];
    return (p00 * w00 + p01 * w01 + p10 * w10 + p11 * w11 + 8) >> 4;
}

/// The spec's partition hash, set up once per block so each texel is a few multiplies.
const PartitionSelector = struct {
    count: usize,
    small_block: bool,
    /// Per candidate partition, how much x and y move its score, and where it starts.
    x_scale: [4]u32,
    y_scale: [4]u32,
    offset: [4]u32,

    fn init(seed_index: u32, count: usize, small_block: bool) PartitionSelector {
        var selector: PartitionSelector = .{ .count = count, .small_block = small_block, .x_scale = @splat(0), .y_scale = @splat(0), .offset = @splat(0) };
        if (count < 2) return selector;

        const seed = seed_index + @as(u32, @intCast(count - 1)) * 1024;
        const rnum = hash52(seed);

        var s: [8]u32 = undefined;
        for (&s, 0..) |*v, i| {
            const nibble = (rnum >> @intCast(4 * i)) & 0xF;
            v.* = nibble * nibble;
        }

        const sh1: u5, const sh2: u5 = if (seed & 1 == 1)
            .{ if (seed & 2 != 0) 4 else 5, if (count == 3) 6 else 5 }
        else
            .{ if (count == 3) 6 else 5, if (seed & 2 != 0) 4 else 5 };

        // The z terms drop out for 2D blocks
        const offsets = [4]u5{ 14, 10, 6, 2 };
        for (0..4) |p| {
            selector.x_scale[p] = s[2 * p] >> sh1;
            selector.y_scale[p] = s[2 * p + 1] >> sh2;
            selector.offset[p] = rnum >> offsets[p];
        }
        return selector;
    }

    fn select(selector: *const PartitionSelector, x_in: usize, y_in: usize) usize {
        const x: u32 = @intCast(if (selector.small_block) x_in << 1 else x_in);
        const y: u32 = @intCast(if (selector.small_block) y_in << 1 else y_in);

        var score: [4]u32 = undefined;
        for (&score, 0..) |*v, p| v.* = (selector.x_scale[p] *% x +% selector.y_scale[p] *% y +% selector.offset[p]) & 0x3F;
        if (selector.count < 4) score[3] = 0;
        if (selector.count < 3) score[2] = 0;

        const a, const b, const c, const d = score;
        if (a >= b and a >= c and a >= d) return 0;
        if (b >= c and b >= d) return 1;
        if (c >= d) return 2;
        return 3;
    }
};

fn hash52(seed: u32) u32 {
    var p = seed;
    p ^= p >> 15;
    p -%= p << 17;
    p +%= p << 7;
    p +%= p << 4;
    p ^= p >> 5;
    p +%= p << 16;
    p ^= p >> 7;
    p ^= p >> 3;
    p ^= p << 6;
    p ^= p >> 17;
    return p;
}

test "astc reserved block modes give the error color" {
    // An all zero block mode is reserved
    const texels = decode(4, 4, 0, false);
    for (texels) |t| try std.testing.expectEqual(error_color, t);
}

test "astc void extent" {
    // No extent, color (0x1234, 0x5678, 0x9ABC, 0xFFFF)
    const block: u128 = 0x1FC | (0b11 << 10) | (((@as(u128, 1) << 52) - 1) << 12) |
        (@as(u128, 0x1234) << 64) | (@as(u128, 0x5678) << 80) | (@as(u128, 0x9ABC) << 96) | (@as(u128, 0xFFFF) << 112);
    for (decode(6, 6, block, false)) |t| try std.testing.expectEqual(RGBA8U{ .r = 0x12, .g = 0x56, .b = 0x9A, .a = 0xFF }, t);

    // HDR constant colors aren't allowed in the LDR profile
    for (decode(6, 6, block | (1 << 9), false)) |t| try std.testing.expectEqual(error_color, t);
}

test "astc unquantization tables cover the full output range" {
    // Trit and quint orderings aren't monotonic, but every range reaches both ends
    for (0..21) |ri| {
        const e = Range.encodings[ri];
        const levels: u32 = (@as(u32, 1) << e.bits) * @as(u32, if (e.trit) 3 else if (e.quint) 5 else 1);
        if (levels >= 6) {
            try std.testing.expectEqual(@as(u8, 0), std.mem.min(u8, color_unquantize[ri][0..levels]));
            try std.testing.expectEqual(@as(u8, 255), std.mem.max(u8, color_unquantize[ri][0..levels]));
        }
        if (ri < 12) {
            try std.testing.expectEqual(@as(u8, 0), std.mem.min(u8, weight_unquantize[ri][0..levels]));
            try std.testing.expectEqual(@as(u8, 64), std.mem.max(u8, weight_unquantize[ri][0..levels]));
        }
    }
}

test "astc decode" {
    try testing.expectDecodeHash(.astc_4x4, RGBA8U, "ziggy.astc4x4", .{ .width = 512, .height = 512 }, .{}, 0x25A699BE);
    try testing.expectDecodeHash(.astc_6x5, RGBA8U, "ziggy.astc6x5", .{ .width = 512, .height = 512 }, .{}, 0xBD0AF2FE);
    try testing.expectDecodeHash(.astc_8x8, RGBA8U, "ziggy.astc8x8", .{ .width = 512, .height = 512 }, .{}, 0x28DBBEF2);
    try testing.expectDecodeHash(.astc_12x12, RGBA8U, "ziggy.astc12x12", .{ .width = 512, .height = 512 }, .{}, 0xAD51BF9C);
    try testing.expectDecodeHash(.astc_6x6, RGBA8U, "night.astc6x6", .{ .width = 1024, .height = 512 }, .{}, 0x554848C2);
    try testing.expectDecodeHash(.astc_5x4, RGBA8U, "alpha_gradient.astc5x4", .{ .width = 960, .height = 480 }, .{}, 0x5EBD6A2B);
    try testing.expectDecodeHash(.astc_10x8, RGBA8U, "alpha_gradient.astc10x8", .{ .width = 960, .height = 480 }, .{}, 0x86E0A4B8);
}

test "astc decode srgb" {
    try testing.expectDecodeHash(.astc_8x8, RGBA8U, "ziggy.astc8x8", .{ .width = 512, .height = 512 }, .{ .srgb = true }, 0xB42BB730);
    try testing.expectDecodeHash(.astc_5x4, RGBA8U, "alpha_gradient.astc5x4", .{ .width = 960, .height = 480 }, .{ .srgb = true }, 0x5A038680);
}

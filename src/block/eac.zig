//! EAC blocks: ETC2 RGBA8's alpha, and R11 and RG11, unsigned and signed.
//! 64 bits big endian: 8 bit base, 4 bit multiplier, 4 bit table, then 3 bit indices column by column.

const std = @import("std");

const conversion = @import("../core/conversion.zig");
const pixel_formats = @import("../pixel_formats.zig");
const R16U = pixel_formats.R16U;
const RG16U = pixel_formats.RG16U;
const R16S = pixel_formats.R16S;
const RG16S = pixel_formats.RG16S;
const testing = @import("../testing.zig");

const block_texels = 16;

const modifier_tables = [16][8]i32{
    .{ -3, -6, -9, -15, 2, 5, 8, 14 },
    .{ -3, -7, -10, -13, 2, 6, 9, 12 },
    .{ -2, -5, -8, -13, 1, 4, 7, 12 },
    .{ -2, -4, -6, -13, 1, 3, 5, 12 },
    .{ -3, -6, -8, -12, 2, 5, 7, 11 },
    .{ -3, -7, -9, -11, 2, 6, 8, 10 },
    .{ -4, -7, -8, -11, 3, 6, 7, 10 },
    .{ -3, -5, -8, -11, 2, 4, 7, 10 },
    .{ -2, -6, -8, -10, 1, 5, 7, 9 },
    .{ -2, -5, -8, -10, 1, 4, 7, 9 },
    .{ -2, -4, -8, -10, 1, 3, 7, 9 },
    .{ -2, -5, -7, -10, 1, 4, 6, 9 },
    .{ -3, -4, -7, -10, 2, 3, 6, 9 },
    .{ -1, -2, -3, -10, 0, 1, 2, 9 },
    .{ -4, -6, -8, -9, 3, 5, 7, 8 },
    .{ -3, -5, -7, -9, 2, 4, 6, 8 },
};

/// How the stored fields turn into a value.
pub const Variant = enum {
    /// 8 bit values, used for ETC2 alpha.
    alpha8,
    /// Unsigned 11 bit values.
    r11,
    /// Signed 11 bit values, -1023..1023. The base is signed, with -128 counting as -127.
    signed_r11,

    fn baseRange(comptime variant: Variant) [2]i32 {
        return if (variant == .signed_r11) .{ -127, 127 } else .{ 0, 255 };
    }
};

fn value(comptime variant: Variant, base: i32, multiplier: i32, modifier: i32) i32 {
    return switch (variant) {
        .alpha8 => std.math.clamp(base + modifier * multiplier, 0, 255),
        // A multiplier of 0 acts as 1/8, giving finer steps for flat blocks
        .r11 => if (multiplier == 0)
            std.math.clamp(base * 8 + 4 + modifier, 0, 2047)
        else
            std.math.clamp(base * 8 + 4 + modifier * multiplier * 8, 0, 2047),
        // Same without the + 4
        .signed_r11 => if (multiplier == 0)
            std.math.clamp(base * 8 + modifier, -1023, 1023)
        else
            std.math.clamp(base * 8 + modifier * multiplier * 8, -1023, 1023),
    };
}

/// Two's complement for signed bases.
fn baseBits(base: i32) u64 {
    return @as(u8, @truncate(@as(u32, @bitCast(base))));
}

/// Decodes a block into values in row order.
pub fn decode(bits: u64, comptime variant: Variant) [block_texels]i32 {
    const base: i32 = if (variant == .signed_r11)
        @max(@as(i8, @bitCast(@as(u8, @intCast(bits >> 56)))), -127)
    else
        @intCast(bits >> 56);
    const multiplier: i32 = @intCast((bits >> 52) & 0xF);
    const table = modifier_tables[@intCast((bits >> 48) & 0xF)];

    var palette: [8]i32 = undefined;
    for (&palette, table) |*p, modifier| p.* = value(variant, base, multiplier, modifier);

    var values: [block_texels]i32 = undefined;
    inline for (&values, 0..) |*v, i| v.* = palette[@intCast((bits >> comptime indexShift(i)) & 0b111)];
    return values;
}

/// Encodes values in row order, each in 0..255 for alpha8, 0..2047 for r11 or -1023..1023 for signed_r11.
pub fn encode(values: [block_texels]i32, comptime variant: Variant) u64 {
    const lowest = std.mem.min(i32, &values);
    const highest = std.mem.max(i32, &values);

    // For flat blocks there's an exact match, no need to search
    if (lowest == highest) {
        // Table 13 index 4 is a modifier of 0
        const zero_index_bits = comptime blk: {
            var bits: u64 = 0;
            for (0..block_texels) |i| bits |= 4 << indexShift(i);
            break :blk bits;
        };
        switch (variant) {
            .alpha8 => return (@as(u64, @intCast(lowest)) << 56) | (1 << 52) | (13 << 48) | zero_index_bits,
            .r11 => {
                // With a multiplier of 0 the value is base * 8 + 4 + modifier. Table 13 covers offsets -3..2,
                // the search below finds the rest
                const base = std.math.clamp(@divFloor(lowest, 8), 0, 255);
                const remainder = lowest - (base * 8 + 4);
                if (std.mem.indexOfScalar(i32, &modifier_tables[13], remainder)) |index| {
                    var bits: u64 = (@as(u64, @intCast(base)) << 56) | (13 << 48);
                    for (0..block_texels) |i| bits |= @as(u64, index) << indexShift(i);
                    return bits;
                }
            },
            // With a multiplier of 0 the value is base * 8 + modifier, so try the bases either side
            .signed_r11 => for ([_]i32{ 0, 1 }) |up| {
                const base = std.math.clamp(@divFloor(lowest, 8) + up, -127, 127);
                if (std.mem.indexOfScalar(i32, &modifier_tables[13], lowest - base * 8)) |index| {
                    var bits: u64 = (baseBits(base) << 56) | (13 << 48);
                    for (0..block_texels) |i| bits |= @as(u64, index) << indexShift(i);
                    return bits;
                }
            },
        }
    }

    const unit: i32 = if (variant == .alpha8) 1 else 8;
    const lowest_base, const highest_base = variant.baseRange();

    var best_bits: u64 = 0;
    var best_err: u32 = std.math.maxInt(u32);

    for (modifier_tables, 0..) |table, table_index| {
        const low_modifier = std.mem.min(i32, &table);
        const high_modifier = std.mem.max(i32, &table);
        const spread = high_modifier - low_modifier;

        // The multiplier that stretches the table over the block's range, and its neighbours
        const ideal_multiplier = @divFloor(highest - lowest, spread * unit);
        var multiplier = ideal_multiplier - 1;
        while (multiplier <= ideal_multiplier + 1) : (multiplier += 1) {
            // R11 can use a multiplier of 0, alpha8 is safer without it
            const min_multiplier: i32 = if (variant == .alpha8) 1 else 0;
            if (multiplier < min_multiplier or multiplier > 15) continue;

            const step = if (multiplier == 0) 1 else multiplier * unit;

            // Base that centers the scaled table on the block's range
            const center = @divFloor((lowest - step * low_modifier) + (highest - step * high_modifier), 2);
            const ideal_base = if (variant == .alpha8) center else @divFloor(center, 8);

            var base = ideal_base - 1;
            while (base <= ideal_base + 1) : (base += 1) {
                if (base < lowest_base or base > highest_base) continue;

                var palette: [8]i32 = undefined;
                for (&palette, table) |*p, modifier| p.* = value(variant, base, multiplier, modifier);

                var bits: u64 = (baseBits(base) << 56) | (@as(u64, @intCast(multiplier)) << 52) | (@as(u64, table_index) << 48);
                var err: u32 = 0;
                for (values, 0..) |v, i| {
                    var best_index: u64 = 0;
                    var best_index_err: u32 = std.math.maxInt(u32);
                    for (palette, 0..) |p, index| {
                        const d: u32 = @abs(p - v);
                        if (d < best_index_err) {
                            best_index_err = d;
                            best_index = index;
                        }
                    }
                    err += best_index_err * best_index_err;
                    bits |= best_index << indexShift(i);
                }

                if (err < best_err) {
                    best_err = err;
                    best_bits = bits;
                    if (err == 0) return bits;
                }
            }
        }
    }

    return best_bits;
}

/// Texel `i` in row order is stored column by column from the top bits down.
fn indexShift(i: usize) u6 {
    const j = (i % 4) * 4 + i / 4;
    return @intCast(45 - 3 * j);
}

fn readBits(bytes: [8]u8) u64 {
    return std.mem.readInt(u64, &bytes, .big);
}

fn writeBits(bits: u64) [8]u8 {
    var bytes: [8]u8 = undefined;
    std.mem.writeInt(u64, &bytes, bits, .big);
    return bytes;
}

/// Unsigned single channel EAC, 11 bits per texel.
pub const EACR11Block = extern struct {
    pub const TexelFormat = R16U;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {};
    pub const DecodeOptions = struct {};

    bytes: [8]u8,

    pub fn decodeBlock(self: *const EACR11Block, _: DecodeOptions) [texel_count]TexelFormat {
        const values = decode(readBits(self.bytes), .r11);
        var texels: [texel_count]TexelFormat = undefined;
        for (&texels, values) |*texel, v| texel.* = .{ .r = conversion.scaleBitWidth(@as(u11, @intCast(v)), u16) };
        return texels;
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, _: EncodeOptions) EACR11Block {
        return .{ .bytes = writeBits(encode(channelValues(raw_texels, "r"), .r11)) };
    }
};

/// Two unsigned EAC channels, red then green.
pub const EACRG11Block = extern struct {
    pub const TexelFormat = RG16U;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {};
    pub const DecodeOptions = struct {};

    red: EACR11Block,
    green: EACR11Block,

    pub fn decodeBlock(self: *const EACRG11Block, _: DecodeOptions) [texel_count]TexelFormat {
        const red = self.red.decodeBlock(.{});
        const green = self.green.decodeBlock(.{});
        var texels: [texel_count]TexelFormat = undefined;
        for (&texels, red, green) |*texel, r, g| texel.* = .{ .r = r.r, .g = g.r };
        return texels;
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, _: EncodeOptions) EACRG11Block {
        return .{
            .red = .{ .bytes = writeBits(encode(channelValues(raw_texels, "r"), .r11)) },
            .green = .{ .bytes = writeBits(encode(channelValues(raw_texels, "g"), .r11)) },
        };
    }
};

/// Signed single channel EAC, -1023..1023 for -1..1.
pub const EACR11SBlock = extern struct {
    pub const TexelFormat = R16S;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {};
    pub const DecodeOptions = struct {};

    bytes: [8]u8,

    pub fn decodeBlock(self: *const EACR11SBlock, _: DecodeOptions) [texel_count]TexelFormat {
        const values = decode(readBits(self.bytes), .signed_r11);
        var texels: [texel_count]TexelFormat = undefined;
        for (&texels, values) |*texel, v| texel.* = .{ .r = conversion.scaleSnorm(@as(i11, @intCast(v)), i16) };
        return texels;
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, _: EncodeOptions) EACR11SBlock {
        return .{ .bytes = writeBits(encode(signedChannelValues(raw_texels, "r"), .signed_r11)) };
    }
};

/// Two signed EAC channels, red then green.
pub const EACRG11SBlock = extern struct {
    pub const TexelFormat = RG16S;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {};
    pub const DecodeOptions = struct {};

    red: EACR11SBlock,
    green: EACR11SBlock,

    pub fn decodeBlock(self: *const EACRG11SBlock, _: DecodeOptions) [texel_count]TexelFormat {
        const red = self.red.decodeBlock(.{});
        const green = self.green.decodeBlock(.{});
        var texels: [texel_count]TexelFormat = undefined;
        for (&texels, red, green) |*texel, r, g| texel.* = .{ .r = r.r, .g = g.r };
        return texels;
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, _: EncodeOptions) EACRG11SBlock {
        return .{
            .red = .{ .bytes = writeBits(encode(signedChannelValues(raw_texels, "r"), .signed_r11)) },
            .green = .{ .bytes = writeBits(encode(signedChannelValues(raw_texels, "g"), .signed_r11)) },
        };
    }
};

/// Snorm 16 bit channel values narrowed to -1023..1023.
fn signedChannelValues(texels: anytype, comptime channel: []const u8) [block_texels]i32 {
    var values: [block_texels]i32 = undefined;
    for (&values, texels) |*v, texel| v.* = conversion.scaleSnorm(@field(texel, channel), i11);
    return values;
}

/// 16 bit channel values narrowed to 11 bits.
fn channelValues(texels: anytype, comptime channel: []const u8) [block_texels]i32 {
    var values: [block_texels]i32 = undefined;
    for (&values, texels) |*v, texel| v.* = conversion.scaleBitWidth(@field(texel, channel), u11);
    return values;
}

test "eac alpha8 decode" {
    // Base 100, multiplier 3, table 2, texel j in column order uses index j % 8
    const values = decode(0x6432_053977053977, .alpha8);
    const palette = [8]i32{ 94, 85, 76, 61, 103, 112, 121, 136 };
    for (values, 0..) |v, i| {
        const j = (i % 4) * 4 + i / 4;
        try std.testing.expectEqual(palette[j % 8], v);
    }

    // Base 250, multiplier 15, table 0, all index 7: 250 + 14 * 15 clamps to 255
    try std.testing.expectEqual(@as(i32, 255), decode(0xFAF0_FFFFFFFFFFFF, .alpha8)[0]);
}

test "eac r11 decode" {
    // Same fields as the alpha8 test, in 11 bit units: 100 * 8 + 4 + modifier * 3 * 8
    {
        const values = decode(0x6432_053977053977, .r11);
        const palette = [8]i32{ 756, 684, 612, 492, 828, 900, 972, 1092 };
        for (values, 0..) |v, i| {
            const j = (i % 4) * 4 + i / 4;
            try std.testing.expectEqual(palette[j % 8], v);
        }
    }

    // A multiplier of 0 adds the bare modifier
    {
        const values = decode(0x6402_053977053977, .r11);
        const palette = [8]i32{ 802, 799, 796, 791, 805, 808, 811, 816 };
        for (values, 0..) |v, i| {
            const j = (i % 4) * 4 + i / 4;
            try std.testing.expectEqual(palette[j % 8], v);
        }
    }
}

test "eac flat blocks encode exactly" {
    for ([_]i32{ 0, 1, 2, 3, 4, 5, 100, 254, 255 }) |v| {
        const values: [block_texels]i32 = @splat(v);
        try std.testing.expectEqualSlices(i32, &values, &decode(encode(values, .alpha8), .alpha8));
    }
    var v: i32 = 0;
    while (v <= 2047) : (v += 1) {
        const values: [block_texels]i32 = @splat(v);
        try std.testing.expectEqualSlices(i32, &values, &decode(encode(values, .r11), .r11));
    }
}

test "eac signed r11 decode" {
    // Base -100, multiplier 3, table 2: -100 * 8 + modifier * 3 * 8
    {
        const values = decode(0x9C32_053977053977, .signed_r11);
        const palette = [8]i32{ -848, -920, -992, -1023, -776, -704, -632, -512 };
        for (values, 0..) |v, i| {
            const j = (i % 4) * 4 + i / 4;
            try std.testing.expectEqual(palette[j % 8], v);
        }
    }
    // A base of -128 counts as -127, and a multiplier of 0 adds the bare modifier
    try std.testing.expectEqual(@as(i32, -1016 - 2), decode(0x8002_000000000000, .signed_r11)[0]);
}

test "eac signed flat blocks encode exactly" {
    var v: i32 = -1023;
    while (v <= 1023) : (v += 1) {
        const values: [block_texels]i32 = @splat(v);
        try std.testing.expectEqualSlices(i32, &values, &decode(encode(values, .signed_r11), .signed_r11));
    }
}

test "eac signed round trip" {
    // A gradient over most of the range fits about as well as the same one shifted up does unsigned
    var signed: [block_texels]i32 = undefined;
    var unsigned: [block_texels]i32 = undefined;
    for (&signed, &unsigned, 0..) |*s, *u, i| {
        s.* = @as(i32, @intCast(i)) * 125 - 938;
        u.* = s.* + 1024;
    }
    var signed_worst: u32 = 0;
    var unsigned_worst: u32 = 0;
    for (signed, decode(encode(signed, .signed_r11), .signed_r11)) |want, got| signed_worst = @max(signed_worst, @abs(want - got));
    for (unsigned, decode(encode(unsigned, .r11), .r11)) |want, got| unsigned_worst = @max(unsigned_worst, @abs(want - got));
    try std.testing.expect(signed_worst <= unsigned_worst + 8);
    const blocks = EACRG11SBlock.encodeBlock(@splat(.{ .r = -32767, .g = 32767 }), .{}).decodeBlock(.{});
    try std.testing.expectEqual(RG16S{ .r = -32767, .g = 32767 }, blocks[0]);
}

test "eac r11 decode reference" {
    try testing.expectDecodeHash(.eac_r11, pixel_formats.R8U, "ziggy.eacr", .{ .width = 512, .height = 512 }, .{}, 0x3508AF85);
}

test "eac rg11 decode reference" {
    try testing.expectDecodeHash(.eac_rg11, pixel_formats.RG8U, "ziggy.eacrg", .{ .width = 512, .height = 512 }, .{}, 0x213AD2CD);
}

test "eac r11 encode" {
    try testing.expectEncodeHash(.eac_r11, pixel_formats.R8U, "ziggy.r", .{ .width = 512, .height = 512 }, .{}, 0xEB642F8D);
    try testing.expectRoundTripPsnr(.eac_r11, pixel_formats.R8U, "ziggy.r", .{ .width = 512, .height = 512 }, 55.5);
}

test "eac rg11 encode" {
    try testing.expectEncodeHash(.eac_rg11, pixel_formats.RG8U, "ziggy.rg", .{ .width = 512, .height = 512 }, .{}, 0x8FF49CDA);
    try testing.expectRoundTripPsnr(.eac_rg11, pixel_formats.RG8U, "ziggy.rg", .{ .width = 512, .height = 512 }, 58.5);
}

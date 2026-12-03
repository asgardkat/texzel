const std = @import("std");

const helpers = @import("helpers.zig");

const R8U = @import("../pixel_formats.zig").R8U;
const R8S = @import("../pixel_formats.zig").R8S;
const testing = @import("../testing.zig");

pub const BC4Block = extern struct {
    pub const TexelFormat = R8U;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {};
    pub const DecodeOptions = struct {};

    endpoint0: u8 align(1),
    endpoint1: u8 align(1),
    indices: [6]u8 align(1),

    pub fn decodeBlock(self: *const BC4Block, _: DecodeOptions) [texel_count]TexelFormat {
        var palette: [8]u8 = undefined;
        for (&palette, 0..) |*value, i| value.* = calculateValue(self.endpoint0, self.endpoint1, @intCast(i));

        var texels: [texel_count]TexelFormat = undefined;
        var index_bits: u48 = @bitCast(self.indices);
        for (&texels) |*texel| {
            texel.* = .{ .r = palette[@as(u3, @truncate(index_bits))] };
            index_bits >>= 3;
        }

        return texels;
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, _: EncodeOptions) BC4Block {
        var min_value: u8 = 255;
        var max_value: u8 = 0;
        for (raw_texels) |texel| {
            min_value = @min(min_value, texel.r);
            max_value = @max(max_value, texel.r);
        }

        // e0 > e1 gives 6 interpolated values, e0 <= e1 gives 4 plus exact 0 and 255. Keep whichever fits better.
        const a, const a_error = encodeWithEndpoints(raw_texels, max_value, min_value);
        const b, const b_error = encodeWithEndpoints(raw_texels, min_value, max_value);
        return if (b_error < a_error) b else a;
    }

    fn encodeWithEndpoints(raw_texels: [texel_count]TexelFormat, e0: u8, e1: u8) struct { BC4Block, u32 } {
        var palette: [8]u8 = undefined;
        for (&palette, 0..) |*value, i| value.* = calculateValue(e0, e1, @intCast(i));

        var total_error: u32 = 0;
        var index_bits: u48 = 0;
        for (raw_texels, 0..) |texel, i| {
            var best_index: u3 = 0;
            var best_error: u32 = std.math.maxInt(u32);
            for (palette, 0..) |value, j| {
                const err: u32 = @abs(@as(i16, texel.r) - value);
                if (err < best_error) {
                    best_error = err;
                    best_index = @intCast(j);
                }
            }

            total_error += best_error;
            index_bits |= @as(u48, best_index) << @intCast(i * 3);
        }

        return .{ .{ .endpoint0 = e0, .endpoint1 = e1, .indices = @bitCast(index_bits) }, total_error };
    }

    pub fn calculateValue(endpoint0: u8, endpoint1: u8, selector: u8) u8 {
        if (selector == 0) return endpoint0;
        if (selector == 1) return endpoint1;

        if (endpoint0 > endpoint1) {
            return switch (selector) {
                2 => helpers.mixValue(u8, endpoint0, endpoint1, 6, 1),
                3 => helpers.mixValue(u8, endpoint0, endpoint1, 5, 2),
                4 => helpers.mixValue(u8, endpoint0, endpoint1, 4, 3),
                5 => helpers.mixValue(u8, endpoint0, endpoint1, 3, 4),
                6 => helpers.mixValue(u8, endpoint0, endpoint1, 2, 5),
                7 => helpers.mixValue(u8, endpoint0, endpoint1, 1, 6),
                else => unreachable,
            };
        } else {
            return switch (selector) {
                2 => helpers.mixValue(u8, endpoint0, endpoint1, 4, 1),
                3 => helpers.mixValue(u8, endpoint0, endpoint1, 3, 2),
                4 => helpers.mixValue(u8, endpoint0, endpoint1, 2, 3),
                5 => helpers.mixValue(u8, endpoint0, endpoint1, 1, 4),
                6 => return 0,
                7 => return 255,
                else => unreachable,
            };
        }
    }
};

/// Signed BC4, values -127..127 for -1..1. Interpolated values round like D3D's, so it matches bcdec.
pub const BC4SBlock = extern struct {
    pub const TexelFormat = R8S;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {};
    pub const DecodeOptions = struct {};

    endpoint0: i8 align(1),
    endpoint1: i8 align(1),
    indices: [6]u8 align(1),

    pub fn decodeBlock(self: *const BC4SBlock, _: DecodeOptions) [texel_count]TexelFormat {
        const values = palette(self.endpoint0, self.endpoint1);
        var texels: [texel_count]TexelFormat = undefined;
        var index_bits: u48 = @bitCast(self.indices);
        for (&texels) |*texel| {
            texel.* = .{ .r = values[@as(u3, @truncate(index_bits))] };
            index_bits >>= 3;
        }
        return texels;
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, _: EncodeOptions) BC4SBlock {
        var lowest: i8 = 127;
        var highest: i8 = -127;
        for (raw_texels) |texel| {
            const v = @max(texel.r, -127);
            lowest = @min(lowest, v);
            highest = @max(highest, v);
        }

        // Like BC4: e0 > e1 gives 6 interpolated values, e0 <= e1 gives 4 plus exact -127 and 127
        const a, const a_error = encodeWithEndpoints(raw_texels, highest, lowest);
        const b, const b_error = encodeWithEndpoints(raw_texels, lowest, highest);
        return if (b_error < a_error) b else a;
    }

    fn encodeWithEndpoints(raw_texels: [texel_count]TexelFormat, e0: i8, e1: i8) struct { BC4SBlock, u32 } {
        const values = palette(e0, e1);
        var total_error: u32 = 0;
        var index_bits: u48 = 0;
        for (raw_texels, 0..) |texel, i| {
            var best_index: u3 = 0;
            var best_error: u32 = std.math.maxInt(u32);
            for (values, 0..) |value, j| {
                const err: u32 = @abs(@as(i16, @max(texel.r, -127)) - value);
                if (err < best_error) {
                    best_error = err;
                    best_index = @intCast(j);
                }
            }
            total_error += best_error;
            index_bits |= @as(u48, best_index) << @intCast(i * 3);
        }
        return .{ .{ .endpoint0 = e0, .endpoint1 = e1, .indices = @bitCast(index_bits) }, total_error };
    }

    /// The 8 values a block's indices pick from. -128 endpoints count as -127.
    pub fn palette(endpoint0: i8, endpoint1: i8) [8]i8 {
        const e0: i32 = @max(endpoint0, -127);
        const e1: i32 = @max(endpoint1, -127);
        // Weights out of 65536, as bcdec has them
        const sixths = [6]i32{ 9363, 18724, 28086, 37450, 46812, 56173 };
        const fourths = [4]i32{ 13107, 26215, 39321, 52429 };
        var values: [8]i8 = undefined;
        values[0] = @intCast(e0);
        values[1] = @intCast(e1);
        if (e0 > e1) {
            for (0..6) |i| values[2 + i] = @intCast((sixths[5 - i] * e0 + sixths[i] * e1 + 32768) >> 16);
        } else {
            for (0..4) |i| values[2 + i] = @intCast((fourths[3 - i] * e0 + fourths[i] * e1 + 32768) >> 16);
            values[6] = -127;
            values[7] = 127;
        }
        return values;
    }
};

test "bc4 decode" {
    try testing.expectDecodeHash(.bc4, R8U, "ziggy.bc4", .{ .width = 512, .height = 512 }, .{}, 0x1886221C);
}

test "bc4 encode" {
    try testing.expectEncodeHash(.bc4, R8U, "ziggy.r", .{ .width = 512, .height = 512 }, .{}, 0xE732B20B);
}

test "bc4 signed palette" {
    // 6 interpolated values, rounded, negatives included
    try std.testing.expectEqualSlices(i8, &.{ 100, -100, 71, 43, 14, -14, -43, -71 }, &BC4SBlock.palette(100, -100));
    // 4 interpolated values and the ends, with -128 counting as -127
    try std.testing.expectEqualSlices(i8, &.{ -127, 0, -102, -76, -51, -25, -127, 127 }, &BC4SBlock.palette(-128, 0));
}

test "bc4 signed round trip" {
    var texels: [16]R8S = undefined;
    for (&texels, 0..) |*t, i| t.* = .{ .r = @intCast(@as(i32, @intCast(i)) * 16 - 128) };
    const decoded = BC4SBlock.encodeBlock(texels, .{}).decodeBlock(.{});
    var worst: u32 = 0;
    for (texels, decoded) |want, got| worst = @max(worst, @abs(@as(i16, @max(want.r, -127)) - got.r));
    // Within half of the 7 steps between -128 and 112
    try std.testing.expect(worst <= 17);

    // Flat blocks and the extremes come back exactly
    for ([_]i8{ -128, -127, -1, 0, 1, 127 }) |v| {
        const flat = BC4SBlock.encodeBlock(@splat(.{ .r = v }), .{}).decodeBlock(.{});
        for (flat) |got| try std.testing.expectEqual(@max(v, -127), got.r);
    }
}

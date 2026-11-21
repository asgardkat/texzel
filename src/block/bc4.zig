const std = @import("std");

const helpers = @import("helpers.zig");

const R8U = @import("../pixel_formats.zig").R8U;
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

test "bc4 decode" {
    try testing.expectDecodeHash(.bc4, R8U, "ziggy.bc4", .{ .width = 512, .height = 512 }, .{}, 0x1886221C);
}

test "bc4 encode" {
    try testing.expectEncodeHash(.bc4, R8U, "ziggy.r", .{ .width = 512, .height = 512 }, .{}, 0xE732B20B);
}

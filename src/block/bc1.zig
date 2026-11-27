const std = @import("std");

const conversion = @import("../core/conversion.zig");
const helpers = @import("helpers.zig");
const RGBA8U = @import("../pixel_formats.zig").RGBA8U;
const testing = @import("../testing.zig");

pub const BC1Block = extern struct {
    pub const TexelFormat = RGBA8U;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {
        /// Lets blocks use the three color mode, which gives texels with alpha below 128 a transparent index.
        /// BC2 and BC3 turn this off, since their color blocks always decode in four color mode.
        allow_alpha: bool = true,
        /// Times to re-fit the endpoints to the chosen indices. More is slower and a little better,
        /// stopping early once a pass stops helping.
        refinement_passes: u8 = 1,
    };

    pub const DecodeOptions = struct {};

    colors: [2]Color align(1),
    indices: u32 align(1),

    // 5:6:5 with blue in the low bits
    const Color = bitpack struct(u16) {
        b: u5,
        g: u6,
        r: u5,
    };

    pub fn decodeBlock(self: *const BC1Block, _: DecodeOptions) [texel_count]TexelFormat {
        return self.decodeColors(false);
    }

    /// BC2 and BC3 color blocks always use the four color mode, whatever order the endpoints are in.
    pub fn decodeColors(self: *const BC1Block, four_color_only: bool) [texel_count]TexelFormat {
        const c0 = self.colors[0];
        const c1 = self.colors[1];

        // Tables give the same widening as the generic conversion, and the blends work on all four
        // channels at once with constant divisors
        const e0: @Vector(4, u32) = .{ @intCast(expand5[c0.r]), @intCast(expand6[c0.g]), @intCast(expand5[c0.b]), 255 };
        const e1: @Vector(4, u32) = .{ @intCast(expand5[c1.r]), @intCast(expand6[c1.g]), @intCast(expand5[c1.b]), 255 };

        var colors: [4]TexelFormat = .{ toTexel(e0), toTexel(e1), undefined, undefined };
        if (four_color_only or isFourColor(self.colors)) {
            colors[2] = toTexel((e0 * @as(@Vector(4, u32), @splat(2)) + e1) / @as(@Vector(4, u32), @splat(3)));
            colors[3] = toTexel((e0 + e1 * @as(@Vector(4, u32), @splat(2))) / @as(@Vector(4, u32), @splat(3)));
        } else {
            colors[2] = toTexel((e0 + e1) >> @splat(1));
            colors[3] = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
        }

        var mapped: [texel_count]TexelFormat = undefined;
        var index_bits = self.indices;
        inline for (0..texel_count) |i| {
            mapped[i] = colors[@as(u2, @truncate(index_bits))];
            index_bits >>= 2;
        }
        return mapped;
    }

    fn toTexel(v: @Vector(4, u32)) TexelFormat {
        const c: [4]u32 = v;
        return .{ .r = @intCast(c[0]), .g = @intCast(c[1]), .b = @intCast(c[2]), .a = @intCast(c[3]) };
    }

    fn isFourColor(colors: [2]Color) bool {
        return @as(u16, @bitCast(colors[0])) > @as(u16, @bitCast(colors[1]));
    }

    /// The decoder's four colors, written out plainly so the encoder's faster version can be tested against it.
    fn palette(color0: Color, color1: Color, four_color: bool) [4]TexelFormat {
        var colors: [4]TexelFormat = undefined;
        colors[0] = conversion.convertTexel(color0, TexelFormat);
        colors[1] = conversion.convertTexel(color1, TexelFormat);
        if (four_color) {
            colors[2] = helpers.mixStruct(colors[0], colors[1], 2, 1);
            colors[3] = helpers.mixStruct(colors[0], colors[1], 1, 2);
        } else {
            colors[2] = helpers.mixStruct(colors[0], colors[1], 1, 1);
            colors[3] = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
        }
        return colors;
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, options: EncodeOptions) BC1Block {
        var r: [texel_count]i32 = undefined;
        var g: [texel_count]i32 = undefined;
        var b: [texel_count]i32 = undefined;
        var transparent: [texel_count]bool = undefined;
        for (raw_texels, 0..) |texel, i| {
            r[i] = texel.r;
            g[i] = texel.g;
            b[i] = texel.b;
            transparent[i] = options.allow_alpha and texel.a < 128;
        }
        const block: Encoder = .{ .r = r, .g = g, .b = b, .transparent = transparent };

        // Fully transparent, any colors in three color mode with every index transparent
        if (@reduce(.And, block.transparent)) return .{ .colors = .{ @bitCast(@as(u16, 0)), @bitCast(@as(u16, 0)) }, .indices = 0xFFFF_FFFF };

        // Trying three color mode on opaque blocks too barely helps and doubles the time
        return block.encode(if (@reduce(.Or, block.transparent)) .three_color else .four_color, options.refinement_passes).block;
    }

    const Mode = enum { four_color, three_color };

    const Candidate = struct {
        block: BC1Block,
        err: u32,
    };

    const Rgb = [3]i32;

    // The encoder works on all 16 texels at once
    const Ints = @Vector(texel_count, i32);
    const Floats = @Vector(texel_count, f32);
    const Mask = @Vector(texel_count, bool);

    const index_shifts: @Vector(texel_count, u5) = blk: {
        var shifts: [texel_count]u5 = undefined;
        for (&shifts, 0..) |*s, i| s.* = @intCast(i * 2);
        break :blk shifts;
    };

    const Encoder = struct {
        r: Ints,
        g: Ints,
        b: Ints,
        /// Texels that take the transparent index.
        transparent: Mask,

        fn pixel(e: *const Encoder, i: usize) Rgb {
            const r: [texel_count]i32 = e.r;
            const g: [texel_count]i32 = e.g;
            const b: [texel_count]i32 = e.b;
            return .{ r[i], g[i], b[i] };
        }

        fn encode(e: *const Encoder, mode: Mode, refinement_passes: u8) Candidate {
            const opaque_mask = !e.transparent;
            const zero: Ints = @splat(0);
            const count: f32 = @floatFromInt(@popCount(@as(u16, @bitCast(opaque_mask))));

            // Single colors have exact tables
            const first = std.simd.firstTrue(opaque_mask).?;
            const first_color = e.pixel(first);
            const same = (e.r == @as(Ints, @splat(first_color[0]))) & (e.g == @as(Ints, @splat(first_color[1]))) & (e.b == @as(Ints, @splat(first_color[2])));
            if (@reduce(.And, same | e.transparent)) return e.encodeSingleColor(first_color, mode);

            const rf: Floats = @floatFromInt(@select(i32, opaque_mask, e.r, zero));
            const gf: Floats = @floatFromInt(@select(i32, opaque_mask, e.g, zero));
            const bf: Floats = @floatFromInt(@select(i32, opaque_mask, e.b, zero));
            const mean: [3]f32 = .{ @reduce(.Add, rf) / count, @reduce(.Add, gf) / count, @reduce(.Add, bf) / count };

            // Offsets from the mean, zero for transparent texels so they drop out of the sums
            const zero_f: Floats = @splat(0);
            const dr = @select(f32, opaque_mask, rf - @as(Floats, @splat(mean[0])), zero_f);
            const dg = @select(f32, opaque_mask, gf - @as(Floats, @splat(mean[1])), zero_f);
            const db = @select(f32, opaque_mask, bf - @as(Floats, @splat(mean[2])), zero_f);

            const axis = principalAxis(.{
                @reduce(.Add, dr * dr), @reduce(.Add, dr * dg), @reduce(.Add, dr * db),
                @reduce(.Add, dg * dg), @reduce(.Add, dg * db), @reduce(.Add, db * db),
            });

            // The texels furthest along the axis start off as the endpoints
            const t = dr * @as(Floats, @splat(axis[0])) + dg * @as(Floats, @splat(axis[1])) + db * @as(Floats, @splat(axis[2]));
            const low_t = @reduce(.Min, @select(f32, opaque_mask, t, @as(Floats, @splat(std.math.inf(f32)))));
            const high_t = @reduce(.Max, @select(f32, opaque_mask, t, @as(Floats, @splat(-std.math.inf(f32)))));
            const low = toFloat(e.pixel(std.simd.firstTrue((t == @as(Floats, @splat(low_t))) & opaque_mask).?));
            const high = toFloat(e.pixel(std.simd.firstTrue((t == @as(Floats, @splat(high_t))) & opaque_mask).?));

            // Fit, then move the endpoints to the least squares best for the chosen indices and fit again
            var best = e.evaluate(quantize(high), quantize(low), mode);
            var current = best;
            for (0..refinement_passes) |_| {
                const refined = e.leastSquares(current.block, mode) orelse break;
                current = e.evaluate(quantize(refined[0]), quantize(refined[1]), mode);
                if (current.err < best.err) best = current else break;
            }
            return best;
        }

        /// Power iteration on the covariance, which finds the direction the colors vary most along.
        fn principalAxis(cov: [6]f32) [3]f32 {
            var axis: [3]f32 = .{ 1, 1, 1 };
            for (0..4) |_| {
                const next: [3]f32 = .{
                    cov[0] * axis[0] + cov[1] * axis[1] + cov[2] * axis[2],
                    cov[1] * axis[0] + cov[3] * axis[1] + cov[4] * axis[2],
                    cov[2] * axis[0] + cov[4] * axis[1] + cov[5] * axis[2],
                };
                const len = @sqrt(dot(next, next));
                // The starting guess can be orthogonal to the spread, so fall back to an axis
                if (len < 1e-6) return if (cov[0] >= cov[3] and cov[0] >= cov[5]) .{ 1, 0, 0 } else if (cov[3] >= cov[5]) .{ 0, 1, 0 } else .{ 0, 0, 1 };
                axis = .{ next[0] / len, next[1] / len, next[2] / len };
            }
            return axis;
        }

        /// Picks indices for the endpoints and measures the error. Orders the endpoints for `mode`.
        fn evaluate(e: *const Encoder, a: Color, b: Color, mode: Mode) Candidate {
            const a_bits: u16 = @bitCast(a);
            const b_bits: u16 = @bitCast(b);

            // Four color mode needs color0 > color1, three color mode color0 <= color1
            var colors: [2]Color = switch (mode) {
                .four_color => if (a_bits >= b_bits) .{ a, b } else .{ b, a },
                .three_color => if (a_bits <= b_bits) .{ a, b } else .{ b, a },
            };

            // Equal endpoints can't be in four color mode, but every index but the transparent one is
            // the same color then, so three color mode with index 0 works for both modes
            const equal = a_bits == b_bits;
            const four = mode == .four_color and !equal;
            const p = fastPalette(colors[0], colors[1], four);

            var best_err: Ints = @splat(std.math.maxInt(i32));
            var best_index: Ints = @splat(0);
            const usable: usize = if (four) 4 else 3;
            for (0..usable) |index| {
                const d = sq(e.r - @as(Ints, @splat(p[index][0]))) + sq(e.g - @as(Ints, @splat(p[index][1]))) + sq(e.b - @as(Ints, @splat(p[index][2])));
                const closer = d < best_err;
                best_err = @select(i32, closer, d, best_err);
                best_index = @select(i32, closer, @as(Ints, @splat(@intCast(index))), best_index);
            }
            best_err = @select(i32, e.transparent, @as(Ints, @splat(0)), best_err);
            best_index = @select(i32, e.transparent, @as(Ints, @splat(3)), best_index);

            const indices = @reduce(.Or, @as(@Vector(texel_count, u32), @intCast(best_index)) << index_shifts);

            if (equal) colors = .{ colors[0], colors[0] };
            return .{ .block = .{ .colors = colors, .indices = indices }, .err = @intCast(@reduce(.Add, best_err)) };
        }

        /// The endpoints that minimise the squared error for `block`'s indices, or `null` if they're all the same.
        fn leastSquares(e: *const Encoder, block: BC1Block, mode: Mode) ?[2][3]f32 {
            const indices = (@as(@Vector(texel_count, u32), @splat(block.indices)) >> index_shifts) & @as(@Vector(texel_count, u32), @splat(3));

            // How much of color0 each index blends in
            const weights: [4]f32 = switch (mode) {
                .four_color => .{ 1, 0, 2.0 / 3.0, 1.0 / 3.0 },
                .three_color => .{ 1, 0, 0.5, 0 },
            };
            var wa: Floats = @splat(weights[0]);
            inline for (1..4) |i| wa = @select(f32, indices == @as(@Vector(texel_count, u32), @splat(i)), @as(Floats, @splat(weights[i])), wa);

            const zero: Floats = @splat(0);
            const a = @select(f32, e.transparent, zero, wa);
            const b = @select(f32, e.transparent, zero, @as(Floats, @splat(1)) - wa);

            const aa = @reduce(.Add, a * a);
            const ab = @reduce(.Add, a * b);
            const bb = @reduce(.Add, b * b);
            const det = aa * bb - ab * ab;
            if (@abs(det) < 1e-6) return null;

            var result: [2][3]f32 = undefined;
            inline for (.{ e.r, e.g, e.b }, 0..) |channel, ch| {
                const v: Floats = @floatFromInt(channel);
                const ap = @reduce(.Add, a * v);
                const bp = @reduce(.Add, b * v);
                result[0][ch] = std.math.clamp((ap * bb - bp * ab) / det, 0, 255);
                result[1][ch] = std.math.clamp((bp * aa - ap * ab) / det, 0, 255);
            }
            return result;
        }

        /// Single colors use tables of the endpoint pairs whose blend lands closest to each value.
        fn encodeSingleColor(e: *const Encoder, color: Rgb, mode: Mode) Candidate {
            const r, const g, const b = switch (mode) {
                .four_color => .{ single_color_5_third[@intCast(color[0])], single_color_6_third[@intCast(color[1])], single_color_5_third[@intCast(color[2])] },
                .three_color => .{ single_color_5_half[@intCast(color[0])], single_color_6_half[@intCast(color[1])], single_color_5_half[@intCast(color[2])] },
            };
            const color0: Color = .{ .r = @intCast(r[0]), .g = @intCast(g[0]), .b = @intCast(b[0]) };
            const color1: Color = .{ .r = @intCast(r[1]), .g = @intCast(g[1]), .b = @intCast(b[1]) };

            // Evaluating picks index 2 or, if it had to swap the endpoints, index 3, which is the same blend
            const table = e.evaluate(color0, color1, mode);

            // Plain rounding is sometimes as good
            const nearest = e.evaluate(quantize(toFloat(color)), quantize(toFloat(color)), mode);
            return if (nearest.err <= table.err) nearest else table;
        }
    };

    /// `palette` for the encoder, with table lookups in place of the generic conversions.
    fn fastPalette(color0: Color, color1: Color, four_color: bool) [4]Rgb {
        const c0: Rgb = .{ expand5[color0.r], expand6[color0.g], expand5[color0.b] };
        const c1: Rgb = .{ expand5[color1.r], expand6[color1.g], expand5[color1.b] };
        var colors: [4]Rgb = .{ c0, c1, undefined, .{ 0, 0, 0 } };
        for (0..3) |ch| {
            if (four_color) {
                colors[2][ch] = @divTrunc(2 * c0[ch] + c1[ch], 3);
                colors[3][ch] = @divTrunc(c0[ch] + 2 * c1[ch], 3);
            } else {
                colors[2][ch] = @divTrunc(c0[ch] + c1[ch], 2);
            }
        }
        return colors;
    }

    const expand5 = expandTable(5);
    const expand6 = expandTable(6);

    fn expandTable(comptime bits: u4) [1 << bits]i32 {
        var table: [1 << bits]i32 = undefined;
        for (&table, 0..) |*t, v| t.* = conversion.scaleBitWidth(@as(@Int(.unsigned, bits), @intCast(v)), u8);
        return table;
    }

    fn sq(v: Ints) Ints {
        return v * v;
    }

    /// For each 8 bit value, the endpoint pair whose blend is closest. `bits` is the endpoint precision and
    /// `weight0` color0's share of the blend in thirds or halves.
    fn singleColorTable(comptime bits: u4, comptime weight0: u32, comptime total: u32) [256][2]u8 {
        @setEvalBranchQuota(1_000_000);
        const max = (1 << bits) - 1;
        var table: [256][2]u8 = undefined;
        var best_err: [256]u32 = @splat(std.math.maxInt(u32));
        for (0..max + 1) |q0| {
            for (0..max + 1) |q1| {
                const e0 = conversion.scaleBitWidth(@as(@Int(.unsigned, bits), @intCast(q0)), u8);
                const e1 = conversion.scaleBitWidth(@as(@Int(.unsigned, bits), @intCast(q1)), u8);
                const value: i32 = helpers.mixValue(u8, e0, e1, weight0, total - weight0);
                // Prefer close endpoints, decoders round blends differently and far apart ones drift more
                const spread: u32 = @abs(@as(i32, e0) - e1);
                var v: i32 = @max(0, value - 3);
                while (v <= @min(255, value + 3)) : (v += 1) {
                    const err = @abs(v - value) * 1024 + spread;
                    if (err < best_err[@intCast(v)]) {
                        best_err[@intCast(v)] = err;
                        table[@intCast(v)] = .{ @intCast(q0), @intCast(q1) };
                    }
                }
            }
        }
        return table;
    }

    const single_color_5_third = singleColorTable(5, 2, 3);
    const single_color_6_third = singleColorTable(6, 2, 3);
    const single_color_5_half = singleColorTable(5, 1, 2);
    const single_color_6_half = singleColorTable(6, 1, 2);

    fn quantize(color: [3]f32) Color {
        return .{
            .r = @intFromFloat(@round(std.math.clamp(color[0], 0, 255) * 31 / 255)),
            .g = @intFromFloat(@round(std.math.clamp(color[1], 0, 255) * 63 / 255)),
            .b = @intFromFloat(@round(std.math.clamp(color[2], 0, 255) * 31 / 255)),
        };
    }

    fn toFloat(p: Rgb) [3]f32 {
        return .{ @floatFromInt(p[0]), @floatFromInt(p[1]), @floatFromInt(p[2]) };
    }

    fn sub(a: [3]f32, b: [3]f32) [3]f32 {
        return .{ a[0] - b[0], a[1] - b[1], a[2] - b[2] };
    }

    fn dot(a: [3]f32, b: [3]f32) f32 {
        return a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
    }
};

test "bc1 decode" {
    try testing.expectDecodeHash(.bc1, RGBA8U, "ziggy.bc1", .{ .width = 512, .height = 512 }, .{}, 0x2FF343FE);
    try testing.expectDecodeHash(.bc1, RGBA8U, "zero.bc1", .{ .width = 500, .height = 501 }, .{}, 0xC47FF2F7);
    try testing.expectDecodeHash(.bc1, RGBA8U, "ziggy.bc1a", .{ .width = 512, .height = 512 }, .{}, 0x27616E8F);
    try testing.expectDecodeHash(.bc1, RGBA8U, "ziggy.bc1n", .{ .width = 512, .height = 512 }, .{}, 0x19A7018B);
}

test "bc1 encode" {
    try testing.expectEncodeHash(.bc1, RGBA8U, "ziggy.rgba", .{ .width = 512, .height = 512 }, .{}, 0x8D4A1849);
    try testing.expectEncodeHash(.bc1, RGBA8U, "zero.rgba", .{ .width = 500, .height = 501 }, .{}, 0x1956C2F4);
    try testing.expectRoundTripPsnr(.bc1, RGBA8U, "night.rgba", .{ .width = 1024, .height = 512 }, 40.5);
}

test "bc1 single colors round trip closely" {
    // Every grey level through four color mode, the tables should land within 1 of each
    for (0..256) |v| {
        const texel: RGBA8U = .{ .r = @intCast(v), .g = @intCast(v), .b = @intCast(v) };
        const block = BC1Block.encodeBlock(@splat(texel), .{ .allow_alpha = false });
        for (block.decodeColors(true)) |d| {
            for ([_]u8{ d.r, d.g, d.b }) |c| try std.testing.expect(@abs(@as(i32, c) - @as(i32, @intCast(v))) <= 1);
        }
    }
}

test "bc1 encoder palette matches the decoder" {
    var prng: std.Random.DefaultPrng = .init(1);
    const random = prng.random();
    for (0..4096) |_| {
        const a: BC1Block.Color = @bitCast(random.int(u16));
        const b: BC1Block.Color = @bitCast(random.int(u16));
        for ([_]bool{ false, true }) |four| {
            const slow = BC1Block.palette(a, b, four);
            const fast = BC1Block.fastPalette(a, b, four);
            for (slow[0..3], fast[0..3]) |s, f| try std.testing.expectEqual([3]i32{ s.r, s.g, s.b }, f);
            if (four) try std.testing.expectEqual([3]i32{ slow[3].r, slow[3].g, slow[3].b }, fast[3]);
        }
    }
}

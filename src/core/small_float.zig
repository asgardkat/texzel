//! The small unsigned floats packed formats use: 11 and 10 bit floats with a 5 bit exponent, and
//! RGB9E5's shared exponent.
//!
//! The 11 and 10 bit floats are a half float without the sign and with a shorter mantissa, so they share
//! its exponent bias of 15, its denormals, and its infinity and NaN encodings.

const std = @import("std");

/// An unsigned float with a 5 bit exponent and `mantissa_bits` of mantissa, to an f32. Exact.
pub fn toF32(value: u32, comptime mantissa_bits: u5) f32 {
    const mantissa = value & ((@as(u32, 1) << mantissa_bits) - 1);
    const exponent = value >> mantissa_bits;
    const scale: f32 = @floatFromInt(@as(u32, 1) << mantissa_bits);
    const m: f32 = @floatFromInt(mantissa);

    if (exponent == 0) return std.math.ldexp(m / scale, -14);
    if (exponent == 31) return if (mantissa == 0) std.math.inf(f32) else std.math.nan(f32);
    return std.math.ldexp(1 + m / scale, @as(i32, @intCast(exponent)) - 15);
}

/// An f32 to an unsigned float with a 5 bit exponent, rounding to nearest even.
///
/// Negative values become 0, and finite values too big for the format clamp to its largest finite value.
pub fn fromF32(value: f32, comptime mantissa_bits: u5) u32 {
    const max_finite: u32 = (30 << mantissa_bits) | ((@as(u32, 1) << mantissa_bits) - 1);
    const infinity: u32 = 31 << mantissa_bits;

    if (std.math.isNan(value)) return infinity | 1;
    if (value <= 0) return 0;
    if (std.math.isInf(value)) return infinity;

    const bits: u32 = @bitCast(value);
    const f32_exponent: i32 = @intCast(bits >> 23);
    // The full 24 bit significand, with the implicit one for normal f32s
    const significand: u32 = (bits & 0x7FFFFF) | (if (f32_exponent != 0) @as(u32, 0x800000) else 0);
    var exponent: i32 = f32_exponent - 127 + 15;

    // How many low bits of the significand to drop. Values below the smallest normal drop more and
    // land as denormals.
    var drop: i32 = 23 - @as(i32, mantissa_bits);
    if (exponent < 1) {
        drop += 1 - exponent;
        exponent = 0;
    }
    if (drop > 24) return 0;

    const shift: u5 = @intCast(drop);
    const kept = significand >> shift;
    const remainder = significand & ((@as(u32, 1) << shift) - 1);
    const half = @as(u32, 1) << (shift - 1);
    const rounded = if (remainder > half or (remainder == half and kept & 1 == 1)) kept + 1 else kept;

    // `rounded` still has the implicit one for normals, and rounding up can carry into the exponent
    var result: u32 = undefined;
    if (exponent == 0) {
        // A denormal that rounded up to the smallest normal ends up with the right bits anyway
        result = rounded;
    } else {
        result = (@as(u32, @intCast(exponent)) << mantissa_bits) + (rounded - (@as(u32, 1) << mantissa_bits));
    }
    return @min(result, max_finite);
}

/// The largest value RGB9E5 can hold, (511 / 512) * 2^16.
pub const rgb9e5_max: f32 = 65408;

/// Three channels to RGB9E5's three 9 bit mantissas and shared 5 bit exponent, following
/// EXT_texture_shared_exponent. Negative and NaN channels become 0.
pub fn toRgb9e5(rgb: [3]f32) struct { mantissas: [3]u32, exponent: u32 } {
    var clamped: [3]f32 = undefined;
    for (&clamped, rgb) |*c, v| c.* = if (std.math.isNan(v)) 0 else std.math.clamp(v, 0, rgb9e5_max);
    const largest = @max(clamped[0], clamped[1], clamped[2]);

    // The exponent that fits the largest channel, then one more if rounding pushes it over 9 bits
    const floor_log2: i32 = if (largest > 0) @intFromFloat(@floor(@log2(largest))) else -16;
    var exponent: i32 = @max(-16, floor_log2) + 1 + 15;
    if (@floor(largest / std.math.ldexp(@as(f32, 1), exponent - 15 - 9) + 0.5) == 512) exponent += 1;

    const step = std.math.ldexp(@as(f32, 1), exponent - 15 - 9);
    var mantissas: [3]u32 = undefined;
    for (&mantissas, clamped) |*m, c| m.* = @intFromFloat(@floor(c / step + 0.5));
    return .{ .mantissas = mantissas, .exponent = @intCast(exponent) };
}

pub fn fromRgb9e5(mantissas: [3]u32, exponent: u32) [3]f32 {
    const step = std.math.ldexp(@as(f32, 1), @as(i32, @intCast(exponent)) - 15 - 9);
    var rgb: [3]f32 = undefined;
    for (&rgb, mantissas) |*c, m| c.* = @as(f32, @floatFromInt(m)) * step;
    return rgb;
}

test "small floats round trip exactly" {
    inline for (.{ 6, 5 }) |mantissa_bits| {
        const count = 1 << (5 + mantissa_bits);
        for (0..count) |v| {
            const value: u32 = @intCast(v);
            const f = toF32(value, mantissa_bits);
            // NaNs come back as a NaN, just not necessarily the same one
            if (std.math.isNan(f)) {
                try std.testing.expect(std.math.isNan(toF32(fromF32(f, mantissa_bits), mantissa_bits)));
                continue;
            }
            try std.testing.expectEqual(value, fromF32(f, mantissa_bits));
        }
    }
}

test "small floats match half floats" {
    // An 11 bit float is a half float's top bits without the sign
    for (0..1 << 11) |v| {
        const value: u32 = @intCast(v);
        const half: f16 = @bitCast(@as(u16, @intCast(value << 4)));
        const f = toF32(value, 6);
        if (std.math.isNan(f)) continue;
        try std.testing.expectEqual(@as(f32, half), f);
    }
}

test "small floats round and clamp" {
    try std.testing.expectEqual(@as(u32, 0), fromF32(-1.0, 6));
    try std.testing.expectEqual(@as(u32, 0), fromF32(-0.0, 6));
    // 1.0 is exponent 15, mantissa 0
    try std.testing.expectEqual(@as(u32, 15 << 6), fromF32(1.0, 6));
    // Halfway between 1.0 and the next value rounds to even, just past it rounds up
    try std.testing.expectEqual(@as(u32, 15 << 6), fromF32(1.0 + 0.5 / 64.0, 6));
    try std.testing.expectEqual(@as(u32, (15 << 6) | 1), fromF32(1.0 + 0.51 / 64.0, 6));
    // Too big for the format clamps to the largest finite value, infinity stays infinity
    try std.testing.expectEqual(@as(u32, (30 << 6) | 63), fromF32(1e9, 6));
    try std.testing.expectEqual(@as(u32, 31 << 6), fromF32(std.math.inf(f32), 6));
}

test "rgb9e5" {
    // Exactly representable values come back the same
    for ([_][3]f32{ .{ 0, 0, 0 }, .{ 1, 0.5, 0.25 }, .{ 65408, 0, 128 }, .{ 3.5, 100, 0.25 } }) |rgb| {
        const e = toRgb9e5(rgb);
        try std.testing.expectEqual(rgb, fromRgb9e5(e.mantissas, e.exponent));
    }
    // Out of range clamps, negatives and NaN become 0
    const e = toRgb9e5(.{ 1e9, -3, std.math.nan(f32) });
    try std.testing.expectEqual([3]f32{ rgb9e5_max, 0, 0 }, fromRgb9e5(e.mantissas, e.exponent));
    // Rounding up to 512 moves to the next exponent instead of overflowing the mantissa
    const r = toRgb9e5(.{ 511.9, 0, 0 });
    try std.testing.expectEqual([3]f32{ 512, 0, 0 }, fromRgb9e5(r.mantissas, r.exponent));
}

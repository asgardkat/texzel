const std = @import("std");

const pixel_formats = @import("../pixel_formats.zig");

/// Converts a fixed size array of texels. See `convertTexel`.
pub fn convertTexels(comptime ResultTexel: type, input: anytype) [input.len]ResultTexel {
    return convertTexelsWithSwizzle(ResultTexel, input, struct {});
}

/// Converts a fixed size array of texels with a swizzle. See `convertTexelWithSwizzle`.
pub fn convertTexelsWithSwizzle(comptime ResultTexel: type, input: anytype, comptime SwizzleType: type) [input.len]ResultTexel {
    var result: [input.len]ResultTexel = undefined;
    for (input, &result) |texel, *out| out.* = convertTexelWithSwizzle(texel, ResultTexel, SwizzleType);
    return result;
}

/// `convertTexel` over a slice, into `output` of the same length.
pub fn convertTexelsDynamic(comptime ResultTexel: type, input: anytype, output: []ResultTexel) error{LengthMismatch}!void {
    return convertTexelsDynamicWithSwizzle(ResultTexel, input, output, struct {});
}

/// `convertTexelWithSwizzle` over a slice, into `output` of the same length.
pub fn convertTexelsDynamicWithSwizzle(
    comptime ResultTexel: type,
    input: anytype,
    output: []ResultTexel,
    comptime SwizzleType: type,
) error{LengthMismatch}!void {
    if (input.len != output.len) return error.LengthMismatch;
    for (input, output) |texel, *out| out.* = convertTexelWithSwizzle(texel, ResultTexel, SwizzleType);
}

/// Converts between structs of ints and floats, matching fields by name. Missing fields get the target's
/// default or 0. Unsigned ints are 0..1, signed ones snorm -1..1, and floats clamp to those ranges.
pub fn convertTexel(source_texel: anytype, comptime TargetType: type) TargetType {
    return convertTexelWithSwizzle(source_texel, TargetType, struct {});
}

/// `convertTexel` with fields remapped, like `struct { r: []const u8 = "a" }` for red from alpha.
pub fn convertTexelWithSwizzle(
    source_texel: anytype,
    comptime TargetType: type,
    comptime SwizzleType: type,
) TargetType {
    const SourceType = @TypeOf(source_texel);

    if (@typeInfo(SourceType) != .@"struct" or @typeInfo(TargetType) != .@"struct") {
        @compileError("Both source and target types must be structs");
    }

    // Formats that can't be described field by field, like shared exponents, convert through a plain struct
    if (comptime hasUnpacked(SourceType)) return convertTexelWithSwizzle(source_texel.unpack(), TargetType, SwizzleType);
    if (comptime hasUnpacked(TargetType)) return TargetType.pack(convertTexelWithSwizzle(source_texel, TargetType.Unpacked, SwizzleType));

    const swizzle = comptime SwizzleType{};
    const target_info = @typeInfo(TargetType).@"struct";

    var result: TargetType = undefined;

    inline for (target_info.field_names, target_info.field_types, target_info.field_attrs) |target_name, TargetFieldType, attrs| {
        const source_name = if (@hasField(SwizzleType, target_name)) @field(swizzle, target_name) else target_name;

        @field(result, target_name) = if (@hasField(SourceType, source_name))
            convertField(@field(source_texel, source_name), TargetFieldType)
        else
            attrs.defaultValue(TargetFieldType) orelse 0;
    }

    return result;
}

fn hasUnpacked(comptime T: type) bool {
    return @hasDecl(T, "Unpacked");
}

fn convertField(value: anytype, comptime Target: type) Target {
    const Source = @TypeOf(value);

    return switch (@typeInfo(Target)) {
        .int => |target| switch (@typeInfo(Source)) {
            .int => |source| if (source.signedness == target.signedness)
                (if (target.signedness == .signed) scaleSnorm(value, Target) else scaleBitWidth(value, Target))
            else
                convertField(convertField(value, f64), Target),
            .float => {
                const max: f64 = std.math.maxInt(Target);
                if (target.signedness == .signed) return @intFromFloat(@round(std.math.clamp(value, -1.0, 1.0) * max));
                const clamped = std.math.clamp(value, 0.0, 1.0);
                return @intFromFloat(clamped * max + 0.5);
            },
            else => @compileError("Unsupported source type for integer conversion"),
        },
        .float => switch (@typeInfo(Source)) {
            .float => @floatCast(value),
            .int => @floatCast(@max(@as(f64, @floatFromInt(value)) / @as(f64, std.math.maxInt(Source)), -1.0)),
            else => @compileError("Unsupported source type for float conversion"),
        },
        else => @compileError("Unsupported field type for conversion"),
    };
}

/// An sRGB encoded value, 0..1, as linear light.
pub fn srgbToLinear(v: f32) f32 {
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
}

/// Linear light as an sRGB encoded value, clamped to 0..1.
pub fn linearToSrgb(v: f32) f32 {
    const c = std.math.clamp(v, 0, 1);
    return if (c <= 0.0031308) c * 12.92 else 1.055 * std.math.pow(f32, c, 1.0 / 2.4) - 0.055;
}

/// Scales a snorm int to another width, keeping -max, 0 and max, rounding to nearest.
pub fn scaleSnorm(source_value: anytype, comptime TargetType: type) TargetType {
    const SourceType = @TypeOf(source_value);
    if (SourceType == TargetType) return @max(source_value, -std.math.maxInt(SourceType));

    const source_max: i64 = std.math.maxInt(SourceType);
    const target_max: i64 = std.math.maxInt(TargetType);
    const scaled = @as(i64, @max(source_value, -std.math.maxInt(SourceType))) * target_max;
    const half = if (scaled < 0) -@divTrunc(source_max, 2) else @divTrunc(source_max, 2);
    return @intCast(@divTrunc(scaled + half, source_max));
}

/// Scales an int to another width, keeping 0 and max, rounding to nearest (`u5` 30 is `u8` 247).
pub fn scaleBitWidth(source_value: anytype, comptime TargetType: type) TargetType {
    const SourceType = @TypeOf(source_value);

    if (@typeInfo(SourceType) != .int or @typeInfo(TargetType) != .int) {
        @compileError("Both source and target types must be integers");
    }

    const source_max = std.math.maxInt(SourceType);
    const target_max = std.math.maxInt(TargetType);

    if (SourceType == TargetType) return source_value;

    const Wide = @Int(.unsigned, @bitSizeOf(SourceType) + @bitSizeOf(TargetType) + 1);
    return @intCast((@as(Wide, source_value) * target_max + source_max / 2) / source_max);
}

test convertTexel {
    {
        const input = pixel_formats.RGBA8U{
            .r = 255,
            .g = 128,
            .b = 64,
            .a = 0,
        };

        const output = convertTexel(input, pixel_formats.RGBA16U);

        const expected = pixel_formats.RGBA16U{
            .r = 65535,
            .g = 32896,
            .b = 16448,
            .a = 0,
        };

        try std.testing.expectEqual(expected, output);
    }

    {
        const input = pixel_formats.RGBA8U{
            .r = 255,
            .g = 128,
            .b = 64,
            .a = 0,
        };

        const output = convertTexel(input, pixel_formats.RGBA16F);

        const expected = pixel_formats.RGBA16F{
            .r = 1.0,
            .g = 0.5,
            .b = 0.25,
            .a = 0.0,
        };

        try std.testing.expectApproxEqRel(expected.r, output.r, 0.01);
        try std.testing.expectApproxEqRel(expected.g, output.g, 0.01);
        try std.testing.expectApproxEqRel(expected.b, output.b, 0.01);
        try std.testing.expectApproxEqRel(expected.a, output.a, 0.01);
    }

    {
        const input = pixel_formats.RGBA16F{
            .r = 1.0,
            .g = 0.5,
            .b = 0.25,
            .a = 0.0,
        };

        const output = convertTexel(input, pixel_formats.RGBA8U);

        const expected = pixel_formats.RGBA8U{
            .r = 255,
            .g = 128,
            .b = 64,
            .a = 0,
        };

        try std.testing.expectEqual(expected, output);
    }

    {
        const input = pixel_formats.RGBA8U{
            .r = 255,
            .g = 128,
            .b = 64,
            .a = 255,
        };

        const MiniTexel = struct {
            r: u5,
            g: u6,
            b: u5,
            a: u1,
        };

        const mini = convertTexel(input, MiniTexel);

        const expected = MiniTexel{
            .r = 31,
            .g = 32,
            .b = 8,
            .a = 1,
        };

        try std.testing.expectEqual(expected, mini);
    }
}

test convertTexelWithSwizzle {
    const input = pixel_formats.RGBA8U{
        .r = 255,
        .g = 128,
        .b = 64,
        .a = 0,
    };

    const output = convertTexelWithSwizzle(
        input,
        pixel_formats.RGBA8U,
        struct {
            r: []const u8 = "b",
        },
    );

    const expected = pixel_formats.RGBA8U{
        .r = 64,
        .g = 128,
        .b = 64,
        .a = 0,
    };

    try std.testing.expectEqual(expected, output);
}

test scaleBitWidth {
    try std.testing.expectEqual(65535, scaleBitWidth(@as(u8, 255), u16));
    try std.testing.expectEqual(32896, scaleBitWidth(@as(u8, 128), u16));
    try std.testing.expectEqual(247, scaleBitWidth(@as(u5, 30), u8));
    try std.testing.expectEqual(238, scaleBitWidth(@as(u4, 14), u8));
    try std.testing.expectEqual(30, scaleBitWidth(@as(u8, 247), u5));
    try std.testing.expectEqual(0, scaleBitWidth(@as(u8, 4), u5));
    try std.testing.expectEqual(1, scaleBitWidth(@as(u8, 5), u5));
}

test scaleSnorm {
    try std.testing.expectEqual(32767, scaleSnorm(@as(i8, 127), i16));
    try std.testing.expectEqual(-32767, scaleSnorm(@as(i8, -128), i16));
    try std.testing.expectEqual(-127, scaleSnorm(@as(i8, -128), i8));
    try std.testing.expectEqual(1023, scaleSnorm(@as(i16, 32767), i11));
    try std.testing.expectEqual(-1, scaleSnorm(@as(i16, -32), i11));
    try std.testing.expectEqual(0, scaleSnorm(@as(i16, -15), i11));
}

test "signed fields are snorm" {
    const S = struct { r: i8 = 0, g: i8 = 0 };
    const F = struct { r: f32 = 0, g: f32 = 0 };
    const U = struct { r: u8 = 0, g: u8 = 0 };
    try std.testing.expectEqual(F{ .r = -1, .g = 1 }, convertTexel(S{ .r = -128, .g = 127 }, F));
    try std.testing.expectEqual(S{ .r = -127, .g = 64 }, convertTexel(F{ .r = -2, .g = 0.5 }, S));
    try std.testing.expectEqual(U{ .r = 0, .g = 255 }, convertTexel(S{ .r = -50, .g = 127 }, U));
    try std.testing.expectEqual(S{ .r = 0, .g = 127 }, convertTexel(U{ .r = 0, .g = 255 }, S));
}

test convertTexels {
    const input = [_]pixel_formats.R8U{ .{ .r = 0 }, .{ .r = 255 } };
    const output = convertTexels(pixel_formats.RGBA8U, input);

    try std.testing.expectEqual(pixel_formats.RGBA8U{ .r = 0, .g = 0, .b = 0, .a = 255 }, output[0]);
    try std.testing.expectEqual(pixel_formats.RGBA8U{ .r = 255, .g = 0, .b = 0, .a = 255 }, output[1]);
}

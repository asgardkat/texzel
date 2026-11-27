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

/// Converts a slice of texels into `output`. See `convertTexel`.
///
/// `input` and `output` must have the same length.
pub fn convertTexelsDynamic(comptime ResultTexel: type, input: anytype, output: []ResultTexel) error{LengthMismatch}!void {
    return convertTexelsDynamicWithSwizzle(ResultTexel, input, output, struct {});
}

/// Converts a slice of texels into `output` with a swizzle. See `convertTexelWithSwizzle`.
///
/// `input` and `output` must have the same length.
pub fn convertTexelsDynamicWithSwizzle(
    comptime ResultTexel: type,
    input: anytype,
    output: []ResultTexel,
    comptime SwizzleType: type,
) error{LengthMismatch}!void {
    if (input.len != output.len) return error.LengthMismatch;
    for (input, output) |texel, *out| out.* = convertTexelWithSwizzle(texel, ResultTexel, SwizzleType);
}

/// Converts a texel from one format to another, preserving relative magnitudes.
///
/// Both the source texel and `TargetType` must be structs which only contain integers and floats.
///
/// Fields are matched by name. Fields missing from the source get the target's default value or 0,
/// and source fields missing from the target are ignored.
///
/// Int to int uses `scaleBitWidth`. Float to float uses `@floatCast`.
/// Int to float maps the int range to 0..1, and float to int clamps to 0..1 then scales to the int range.
pub fn convertTexel(source_texel: anytype, comptime TargetType: type) TargetType {
    return convertTexelWithSwizzle(source_texel, TargetType, struct {});
}

/// Like `convertTexel`, but lets you remap which source field feeds each target field.
///
/// `SwizzleType` is a struct whose fields are named after target fields and default to the
/// source field name as a `[]const u8`. For example `struct { r: []const u8 = "a" }` reads
/// the target's red channel from the source's alpha channel.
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
        .int => switch (@typeInfo(Source)) {
            .int => scaleBitWidth(value, Target),
            .float => {
                const clamped = std.math.clamp(value, 0.0, 1.0);
                return @intFromFloat(clamped * @as(f64, std.math.maxInt(Target)) + 0.5);
            },
            else => @compileError("Unsupported source type for integer conversion"),
        },
        .float => switch (@typeInfo(Source)) {
            .float => @floatCast(value),
            .int => @floatCast(@as(f64, @floatFromInt(value)) / @as(f64, std.math.maxInt(Source))),
            else => @compileError("Unsupported source type for float conversion"),
        },
        else => @compileError("Unsupported field type for conversion"),
    };
}

/// Scales an integer from one bit width to another so 0 stays 0 and max stays max.
///
/// Rounds to the nearest value, so `u5` 30 becomes `u8` 247 like the BCn formats expect.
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

test convertTexels {
    const input = [_]pixel_formats.R8U{ .{ .r = 0 }, .{ .r = 255 } };
    const output = convertTexels(pixel_formats.RGBA8U, input);

    try std.testing.expectEqual(pixel_formats.RGBA8U{ .r = 0, .g = 0, .b = 0, .a = 255 }, output[0]);
    try std.testing.expectEqual(pixel_formats.RGBA8U{ .r = 255, .g = 0, .b = 0, .a = 255 }, output[1]);
}

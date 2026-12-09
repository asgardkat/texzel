//! Whole texture conversion: edits, colour between sRGB and linear light, mips and encoding in one call.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Format = @import("core/format.zig").Format;
const RawImageData = @import("core/raw_image_data.zig").RawImageData;
const conversion = @import("core/conversion.zig");
const mips = @import("core/mips.zig");
const images_ = @import("images.zig");
const surface = @import("surface.zig");
const tex = @import("core/texture.zig");
const Texture = tex.Texture;
const RGBA32F = @import("pixel_formats.zig").RGBA32F;

/// How a format's values relate to light.
pub const Transfer = enum {
    srgb,
    /// Floats in linear light
    linear,
    /// Whatever they were stored as, like normals or masks
    raw,

    pub fn of(format: Format) Transfer {
        if (format.isSrgb()) return .srgb;
        return switch (format.info().numeric) {
            .sfloat, .ufloat => .linear,
            else => .raw,
        };
    }
};

/// Re-encodes colour between sRGB and linear light. Raw values and alpha stay as they are.
pub fn retransfer(pixels: []RGBA32F, from: Transfer, to: Transfer) void {
    if (from == to or from == .raw or to == .raw) return;
    const f = if (to == .linear) &conversion.srgbToLinear else &conversion.linearToSrgb;
    for (pixels) |*p| {
        p.r = f(p.r);
        p.g = f(p.g);
        p.b = f(p.b);
    }
}

pub const Channel = enum { r, g, b, a, zero, one };

/// Changes to pixels, made before anything else. Dilating comes first, then swizzling.
pub const Edits = struct {
    /// Spread kept colour into empty texels
    dilate: ?mips.BleedOptions = null,
    /// Each channel from one of the input's, or 0 or 1
    swizzle: ?[4]Channel = null,

    pub fn any(e: Edits) bool {
        return e.dilate != null or e.swizzle != null;
    }

    pub fn apply(e: Edits, allocator: Allocator, image: *RawImageData(RGBA32F)) !void {
        if (e.dilate) |d| try mips.bleed(allocator, RGBA32F, image, d);
        if (e.swizzle) |sw| for (image.data) |*p| {
            const v = [4]f32{ p.r, p.g, p.b, p.a };
            p.* = .{ .r = channel(v, sw[0]), .g = channel(v, sw[1]), .b = channel(v, sw[2]), .a = channel(v, sw[3]) };
        };
    }
};

fn channel(v: [4]f32, c: Channel) f32 {
    return switch (c) {
        .zero => 0,
        .one => 1,
        else => v[@backingInt(c)],
    };
}

pub const Options = struct {
    /// The format to write. Null keeps the texture's
    format: ?Format = null,
    /// Levels to make, 0 for a full chain. Null keeps the texture's, unless `mip` asks for more than defaults.
    levels: ?u32 = null,
    /// How mips are made, when they are. Its `levels` and `encode` are ignored for the ones here.
    mip: images_.MipOptions = .{},
    edits: Edits = .{},
    /// Multiply colour by alpha
    premultiply: bool = false,
    /// Convert between sRGB and linear light where the formats differ. Off keeps values as stored.
    convert_colour: bool = true,
    encode: surface.EncodeOptions = .{},
    /// Laid out like the texture when null
    order: ?tex.Order = null,
};

pub const Error = images_.DecodeError || images_.EncodeError || Allocator.Error;

/// `texture` as `options` ask. Untouched levels are copied, not decoded and encoded again. Call `deinit` on it.
pub fn convert(allocator: Allocator, texture: Texture, options: Options) Error!Texture {
    const s = texture.shape;
    const target = options.format orelse s.format;
    const order = options.order orelse texture.order;
    const levels = newLevels(options, s.levels);
    var mip = options.mip;
    mip.levels = levels orelse 0;
    mip.encode = options.encode;
    // Normals are data even in an sRGB file like a PNG
    if (mip.normals != .none) mip.srgb = mip.srgb orelse false;

    if (target == s.format and !options.premultiply and !options.edits.any()) {
        // Nothing to re-encode, so the first level stays exactly as it is
        if (levels == null) return copy(allocator, texture, order);
        var out = try images_.regenerateMips(allocator, texture, mip);
        if (out.order == order) return out;
        defer out.deinit();
        return copy(allocator, out, order);
    }

    var images = try images_.decodeTexture(allocator, RGBA32F, texture, options.encode.io);
    defer images.deinit();
    for (images.images) |image| try options.edits.apply(allocator, image);
    const from: Transfer = if (options.convert_colour) .of(s.format) else .raw;
    var to: Transfer = .of(target);
    for (images.images) |image| retransfer(image.data, from, to);
    // Values stored as they were keep the input's meaning
    if (to == .raw) to = from;
    images.shape.format = target;
    if (options.premultiply) try images.premultiply();

    if (levels == null) return images_.encodeTexture(allocator, RGBA32F, images, target, order, options.encode);
    mip.srgb = mip.srgb orelse (to == .srgb);
    var mipped = try images_.generateMips(allocator, RGBA32F, images, mip);
    defer mipped.deinit();
    return images_.encodeTexture(allocator, RGBA32F, mipped, target, order, options.encode);
}

/// Levels `options` make from a texture with `have`, null to keep them.
/// Mip options alone remake the chain there is, or a full one if there's none.
fn newLevels(options: Options, have: u32) ?u32 {
    const m = options.mip;
    const asked = m.normals != .none or m.alpha_cutoff != null or m.srgb != null or !m.bleed;
    return options.levels orelse if (asked) (if (have > 1) have else 0) else null;
}

fn copy(allocator: Allocator, texture: Texture, order: tex.Order) Error!Texture {
    const s = texture.shape;
    var t = try Texture.alloc(allocator, s, order);
    errdefer t.deinit();
    for (0..s.items()) |item| for (0..s.levels) |level| {
        const l: u32 = @intCast(level);
        @memcpy(try t.surfaceMut(item, l), try texture.surface(item, l));
    };
    return t;
}

const testing = std.testing;

test "converting keeps colour's meaning, or values as stored when asked" {
    const gpa = testing.allocator;
    var srgb = try Texture.alloc(gpa, .{ .format = .r8g8b8a8_srgb, .width = 4, .height = 4 }, .level_major);
    defer srgb.deinit();
    @memset(@constCast(srgb.data), 128);

    var linear = try convert(gpa, srgb, .{ .format = .r32g32b32a32_sfloat });
    defer linear.deinit();
    const texel = std.mem.bytesAsValue(RGBA32F, (try linear.surface(0, 0))[0..16]);
    try testing.expectApproxEqAbs(0.216, texel.r, 0.001);
    try testing.expectApproxEqAbs(128.0 / 255.0, texel.a, 0.001);

    var stored = try convert(gpa, srgb, .{ .format = .r32g32b32a32_sfloat, .convert_colour = false });
    defer stored.deinit();
    try testing.expectApproxEqAbs(128.0 / 255.0, std.mem.bytesAsValue(RGBA32F, (try stored.surface(0, 0))[0..16]).r, 0.001);
}

test "mip options alone make a chain, and the same format copies the first level" {
    const gpa = testing.allocator;
    var t = try Texture.alloc(gpa, .{ .format = .bc1_rgba_unorm, .width = 8, .height = 8 }, .level_major);
    defer t.deinit();
    for (@constCast(t.data), 0..) |*b, i| b.* = @truncate(i * 7);

    var mipped = try convert(gpa, t, .{ .mip = .{ .alpha_cutoff = 0.5 } });
    defer mipped.deinit();
    try testing.expectEqual(4, mipped.shape.levels);
    try testing.expectEqualSlices(u8, t.data, try mipped.surface(0, 0));

    var same = try convert(gpa, t, .{});
    defer same.deinit();
    try testing.expectEqualSlices(u8, t.data, same.data);
}

test "edits dilate then swizzle" {
    const gpa = testing.allocator;
    const image = try RawImageData(RGBA32F).init(gpa, .{ .width = 2, .height = 1 });
    defer image.deinit();
    image.data[0] = .{ .r = 1, .g = 0.5, .a = 1 };
    image.data[1] = .{ .a = 0 };
    try (Edits{ .dilate = .{}, .swizzle = .{ .g, .r, .zero, .one } }).apply(gpa, image);
    try testing.expectEqual(RGBA32F{ .r = 0.5, .g = 1, .b = 0, .a = 1 }, image.data[1]);
}

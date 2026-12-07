//! Mip chains: each level half the last, down to 1 x 1, averaged in float over the exact area each
//! texel covers, so odd sizes come out right too.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Dimensions = @import("Dimensions.zig");
const RawImageData = @import("raw_image_data.zig").RawImageData;
const RGBA32F = @import("../pixel_formats.zig").RGBA32F;

pub const Options = struct {
    /// Colour is sRGB encoded, as most 8-bit images are: averaged in linear light, so it doesn't darken.
    srgb: bool = false,
    /// Colour weighted by alpha, for straight alpha, so clear texels don't darken what's beside them.
    /// Off for alpha that isn't coverage, like a mask or roughness.
    alpha_weighted: bool = true,
    /// Clear texels take their visible neighbours' colour, as bilinear sampling mixes it in at edges.
    bleed: bool = true,
    /// Levels made below the image, 0 for all of them.
    max_levels: u32 = 0,
};

/// Levels from `dimensions` down to 1 x 1, the image itself among them.
pub fn count(dimensions: Dimensions) u32 {
    return std.math.log2_int(u32, @max(dimensions.width, dimensions.height, 1)) + 1;
}

/// Level `level`'s size, 0 being the image's.
pub fn dimensionsOf(dimensions: Dimensions, level: u32) Dimensions {
    return .{ .width = @max(1, dimensions.width >> @intCast(level)), .height = @max(1, dimensions.height >> @intCast(level)) };
}

/// Every level below an image, largest first.
pub fn Chain(comptime PixelFormat: type) type {
    return struct {
        allocator: Allocator,
        levels: []*RawImageData(PixelFormat),

        pub fn deinit(chain: @This()) void {
            for (chain.levels) |l| l.deinit();
            chain.allocator.free(chain.levels);
        }
    };
}

/// The levels below `image`, as its format. The image is left as it is.
pub fn generate(allocator: Allocator, comptime PixelFormat: type, image: *const RawImageData(PixelFormat), options: Options) !Chain(PixelFormat) {
    const all = count(image.dimensions) - 1;
    const n = if (options.max_levels == 0) all else @min(all, options.max_levels);
    const levels = try allocator.alloc(*RawImageData(PixelFormat), n);
    var made: usize = 0;
    errdefer {
        for (levels[0..made]) |l| l.deinit();
        allocator.free(levels);
    }

    // Linear, alpha weighted, in float, as each level's made from the last
    var above = try image.convertTo(allocator, RGBA32F);
    defer above.deinit();
    for (above.data) |*t| t.* = toWorking(t.*, options);

    for (levels, 1..) |*level, i| {
        const below = try RawImageData(RGBA32F).init(allocator, dimensionsOf(image.dimensions, @intCast(i)));
        errdefer below.deinit();
        try shrink(allocator, above, below);

        // Back to straight, encoded colour for the level
        const out = try RawImageData(RGBA32F).init(allocator, below.dimensions);
        defer out.deinit();
        for (out.data, below.data) |*o, t| o.* = fromWorking(t, options);
        if (options.bleed) try bleedFloat(allocator, out);
        level.* = try out.convertTo(allocator, PixelFormat);
        made += 1;

        above.deinit();
        above = below;
    }
    return .{ .allocator = allocator, .levels = levels };
}

/// Gives `image`'s clear texels their visible neighbours' colour, as `Options.bleed` does a level's.
pub fn bleed(allocator: Allocator, comptime PixelFormat: type, image: *RawImageData(PixelFormat)) !void {
    const float = try image.convertTo(allocator, RGBA32F);
    defer float.deinit();
    try bleedFloat(allocator, float);
    const back = try float.convertTo(allocator, PixelFormat);
    defer back.deinit();
    // Only colour changes, where alpha's 0, so alpha's untouched
    @memcpy(image.data, back.data);
}

fn toWorking(t: RGBA32F, options: Options) RGBA32F {
    var c = t;
    if (options.srgb) {
        c.r = toLinear(c.r);
        c.g = toLinear(c.g);
        c.b = toLinear(c.b);
    }
    if (options.alpha_weighted) {
        c.r *= c.a;
        c.g *= c.a;
        c.b *= c.a;
    }
    return c;
}

fn fromWorking(t: RGBA32F, options: Options) RGBA32F {
    var c = t;
    if (options.alpha_weighted) {
        const k: f32 = if (c.a > 0) 1 / c.a else 0;
        c.r *= k;
        c.g *= k;
        c.b *= k;
    }
    if (options.srgb) {
        c.r = toSrgb(c.r);
        c.g = toSrgb(c.g);
        c.b = toSrgb(c.b);
    }
    return c;
}

fn toLinear(v: f32) f32 {
    return if (v <= 0.04045) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
}

fn toSrgb(v: f32) f32 {
    const c = std.math.clamp(v, 0, 1);
    return if (c <= 0.0031308) c * 12.92 else 1.055 * std.math.pow(f32, c, 1.0 / 2.4) - 0.055;
}

/// Source texels one output texel covers along an axis, and how much of each.
const Span = struct { first: u32, weights: [3]f32, len: u2 };

/// Shrinking by two or less, each output texel covers at most three source ones.
fn spanOf(i: u32, from: u32, to: u32) Span {
    const scale = @as(f64, @floatFromInt(from)) / @as(f64, @floatFromInt(to));
    const start = @as(f64, @floatFromInt(i)) * scale;
    const end = start + scale;
    const first: u32 = @intFromFloat(@floor(start));
    var span: Span = .{ .first = first, .weights = @splat(0), .len = 0 };
    var s = first;
    while (@as(f64, @floatFromInt(s)) < end and s < from and span.len < 3) : (s += 1) {
        const lo = @max(start, @as(f64, @floatFromInt(s)));
        const hi = @min(end, @as(f64, @floatFromInt(s + 1)));
        span.weights[span.len] = @floatCast((hi - lo) / scale);
        span.len += 1;
    }
    return span;
}

fn shrink(allocator: Allocator, from: *const RawImageData(RGBA32F), to: *RawImageData(RGBA32F)) !void {
    const fw = from.dimensions.width;
    const tw = to.dimensions.width;
    const th = to.dimensions.height;
    const xs = try allocator.alloc(Span, tw);
    defer allocator.free(xs);
    for (xs, 0..) |*s, x| s.* = spanOf(@intCast(x), fw, tw);
    for (0..th) |y| {
        const ys = spanOf(@intCast(y), from.dimensions.height, th);
        for (xs, 0..) |xspan, x| {
            var sum: @Vector(4, f32) = @splat(0);
            for (0..ys.len) |j| for (0..xspan.len) |k| {
                const t = from.data[(ys.first + j) * fw + xspan.first + k];
                const w: @Vector(4, f32) = @splat(ys.weights[j] * xspan.weights[k]);
                sum += @as(@Vector(4, f32), .{ t.r, t.g, t.b, t.a }) * w;
            };
            to.data[y * tw + x] = .{ .r = sum[0], .g = sum[1], .b = sum[2], .a = sum[3] };
        }
    }
}

/// Two rings out from what's visible, as bilinear sampling only reaches the next texel.
fn bleedFloat(allocator: Allocator, image: *RawImageData(RGBA32F)) !void {
    const w = image.dimensions.width;
    const h = image.dimensions.height;
    const coloured = try allocator.alloc(bool, image.data.len);
    defer allocator.free(coloured);
    const filled = try allocator.alloc(bool, image.data.len);
    defer allocator.free(filled);
    for (coloured, image.data) |*c, t| c.* = t.a > 0;
    for (0..2) |_| {
        @memset(filled, false);
        for (0..h) |y| for (0..w) |x| {
            const at = y * w + x;
            if (coloured[at]) continue;
            var sum: [3]f32 = @splat(0);
            var n: f32 = 0;
            for ([_]i64{ -1, 0, 1 }) |dy| for ([_]i64{ -1, 0, 1 }) |dx| {
                const ny = @as(i64, @intCast(y)) + dy;
                const nx = @as(i64, @intCast(x)) + dx;
                if (ny < 0 or nx < 0 or ny >= h or nx >= w) continue;
                const near: usize = @intCast(ny * w + nx);
                if (!coloured[near]) continue;
                const t = image.data[near];
                sum[0] += t.r;
                sum[1] += t.g;
                sum[2] += t.b;
                n += 1;
            };
            if (n == 0) continue;
            image.data[at].r = sum[0] / n;
            image.data[at].g = sum[1] / n;
            image.data[at].b = sum[2] / n;
            filled[at] = true;
        };
        for (coloured, filled) |*c, f| c.* = c.* or f;
    }
}

const testing = std.testing;
const pixel_formats = @import("../pixel_formats.zig");

test "levels halve down to one texel, odd sizes too" {
    try testing.expectEqual(10, count(.{ .width = 512, .height = 300 }));
    try testing.expectEqual(Dimensions{ .width = 1, .height = 37 }, dimensionsOf(.{ .width = 5, .height = 300 }, 3));

    // 3 wide to 1: each a third
    const image = try RawImageData(RGBA32F).init(testing.allocator, .{ .width = 3, .height = 1 });
    defer image.deinit();
    image.data[0] = .{ .r = 1 };
    image.data[1] = .{ .r = 0.5 };
    image.data[2] = .{ .r = 0 };
    const chain = try generate(testing.allocator, RGBA32F, image, .{});
    defer chain.deinit();
    try testing.expectEqual(1, chain.levels.len);
    try testing.expectApproxEqAbs(0.5, chain.levels[0].data[0].r, 1e-6);
}

test "sRGB averages in linear light, and clear texels neither darken nor stay black" {
    const image = try RawImageData(pixel_formats.RGBA8U).init(testing.allocator, .{ .width = 4, .height = 4 });
    defer image.deinit();
    // Left half white, right half clear black
    for (image.data, 0..) |*t, i| t.* = if (i % 4 < 2) .{ .r = 255, .g = 255, .b = 255, .a = 255 } else .{ .a = 0 };
    const chain = try generate(testing.allocator, pixel_formats.RGBA8U, image, .{ .srgb = true });
    defer chain.deinit();
    try testing.expectEqual(2, chain.levels.len);
    const half = chain.levels[0];
    // Still white where visible, and white where clear, so filtering it doesn't darken
    try testing.expectEqual(pixel_formats.RGBA8U{ .r = 255, .g = 255, .b = 255, .a = 255 }, half.data[0]);
    try testing.expectEqual(pixel_formats.RGBA8U{ .r = 255, .g = 255, .b = 255, .a = 0 }, half.data[1]);
    // Half covered at 1 x 1
    try testing.expectEqual(128, chain.levels[1].data[0].a);

    // Opaque black and white average to sRGB 188, not 128
    const grey = try RawImageData(pixel_formats.RGBA8U).init(testing.allocator, .{ .width = 2, .height = 1 });
    defer grey.deinit();
    grey.data[0] = .{ .a = 255 };
    grey.data[1] = .{ .r = 255, .g = 255, .b = 255, .a = 255 };
    const g = try generate(testing.allocator, pixel_formats.RGBA8U, grey, .{ .srgb = true });
    defer g.deinit();
    try testing.expectEqual(188, g.levels[0].data[0].r);
}

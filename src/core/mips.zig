//! Mip chains, averaged in float over the exact area each texel covers, so odd sizes work.

const std = @import("std");
const Allocator = std.mem.Allocator;

const conversion = @import("conversion.zig");
const Dimensions = @import("Dimensions.zig");
const RawImageData = @import("raw_image_data.zig").RawImageData;
const RGBA32F = @import("../pixel_formats.zig").RGBA32F;

pub const Options = struct {
    /// Colour is sRGB encoded, as most 8-bit images are: averaged in linear light, so it doesn't darken.
    srgb: bool = false,
    /// Weight colour by alpha so clear texels don't darken others. Off for masks and the like.
    alpha_weighted: bool = true,
    /// Clear texels take their visible neighbours' colour, as bilinear sampling mixes it in at edges.
    bleed: bool = true,
    /// Levels made below the image, 0 for all of them.
    max_levels: u32 = 0,
    /// Alpha is a cutout at this value. Each level keeps the image's share of texels at or above it.
    alpha_cutoff: ?f32 = null,
    /// Texels are normals, renormalized after averaging and never alpha weighted.
    normals: Normals = .none,
    /// Values run -1 to 1, as in snorm formats, not 0 to 1.
    snorm: bool = false,
};

pub const Normals = enum {
    none,
    /// RGB holds XYZ
    xyz,
    /// RG holds XY. Z is rebuilt for averaging and written to blue.
    xy,
};

/// Levels from `dimensions` down to 1 x 1 x 1, the image itself among them.
pub fn count(dimensions: Dimensions) u32 {
    return @as(u32, std.math.log2_int(u32, @max(dimensions.width, dimensions.height, dimensions.depth, 1))) + 1;
}

/// Level `level`'s size, 0 being the image's.
pub fn dimensionsOf(dimensions: Dimensions, level: u32) Dimensions {
    const l: u5 = @intCast(@min(level, 31));
    return .{ .width = @max(1, dimensions.width >> l), .height = @max(1, dimensions.height >> l), .depth = @max(1, dimensions.depth >> l) };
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
    errdefer allocator.free(levels);
    try generateInto(allocator, PixelFormat, image, levels, options);
    return .{ .allocator = allocator, .levels = levels };
}

/// `generate` into `levels`, as many as it holds, ignoring `max_levels`. None are left made on error.
pub fn generateInto(allocator: Allocator, comptime PixelFormat: type, image: *const RawImageData(PixelFormat), levels: []*RawImageData(PixelFormat), options: Options) !void {
    std.debug.assert(levels.len < count(image.dimensions));
    if (levels.len == 0) return;
    var made: usize = 0;
    errdefer for (levels[0..made]) |l| l.deinit();

    // Linear, alpha weighted, in float, as each level's made from the last
    var above = try image.convertTo(allocator, RGBA32F);
    defer above.deinit();
    const covered = if (options.alpha_cutoff) |cutoff| coverage(above.data, cutoff, 1) else 0;
    for (above.data) |*t| t.* = toWorking(t.*, options);

    for (levels, 1..) |*level, i| {
        const below = try RawImageData(RGBA32F).init(allocator, dimensionsOf(image.dimensions, @intCast(i)));
        errdefer below.deinit();
        try shrink(allocator, above, below);

        // Back to straight, encoded colour for the level
        const out = try RawImageData(RGBA32F).init(allocator, below.dimensions);
        defer out.deinit();
        for (out.data, below.data) |*o, t| o.* = fromWorking(t, options);
        if (options.alpha_cutoff) |cutoff| keepCoverage(out.data, cutoff, covered);
        if (options.bleed) try bleedFloat(allocator, out, .{});
        level.* = try out.convertTo(allocator, PixelFormat);
        made += 1;

        above.deinit();
        above = below;
    }
}

pub const BleedOptions = struct {
    /// Rings of texels filled out from what's kept, null to fill everything. Filtering reaches one.
    margin: ?u32 = 2,
    /// Texels of this colour are empty, instead of clear ones, for images with no alpha like ID maps.
    /// Matches within half an 8 bit step, ignoring alpha.
    key: ?RGBA32F = null,
};

/// Gives `image`'s empty texels their kept neighbours' colour, as `Options.bleed` does a level's.
/// Alpha is untouched.
pub fn bleed(allocator: Allocator, comptime PixelFormat: type, image: *RawImageData(PixelFormat), options: BleedOptions) !void {
    const float = try image.convertTo(allocator, RGBA32F);
    defer float.deinit();
    try bleedFloat(allocator, float, options);
    const back = try float.convertTo(allocator, PixelFormat);
    defer back.deinit();
    @memcpy(image.data, back.data);
}

fn toWorking(t: RGBA32F, options: Options) RGBA32F {
    var c = t;
    if (options.normals != .none) {
        if (!options.snorm) {
            c.r = c.r * 2 - 1;
            c.g = c.g * 2 - 1;
            c.b = c.b * 2 - 1;
        }
        if (options.normals == .xy) c.b = @sqrt(@max(0, 1 - c.r * c.r - c.g * c.g));
        return c;
    }
    if (options.srgb) {
        c.r = conversion.srgbToLinear(c.r);
        c.g = conversion.srgbToLinear(c.g);
        c.b = conversion.srgbToLinear(c.b);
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
    if (options.normals != .none) {
        const length = @sqrt(c.r * c.r + c.g * c.g + c.b * c.b);
        const k: f32 = if (length > 0) 1 / length else 0;
        const half: f32 = if (options.snorm) 1 else 0.5;
        const base: f32 = if (options.snorm) 0 else 0.5;
        c.r = c.r * k * half + base;
        c.g = c.g * k * half + base;
        c.b = c.b * k * half + base;
        return c;
    }
    if (options.alpha_weighted) {
        const k: f32 = if (c.a > 0) 1 / c.a else 0;
        c.r *= k;
        c.g *= k;
        c.b *= k;
    }
    if (options.srgb) {
        c.r = conversion.linearToSrgb(c.r);
        c.g = conversion.linearToSrgb(c.g);
        c.b = conversion.linearToSrgb(c.b);
    }
    return c;
}

/// The share of texels whose alpha, times `scale`, is at or above `cutoff`.
fn coverage(data: []const RGBA32F, cutoff: f32, scale: f32) f32 {
    var n: usize = 0;
    for (data) |t| {
        if (t.a * scale >= cutoff) n += 1;
    }
    return @as(f32, @floatFromInt(n)) / @as(f32, @floatFromInt(data.len));
}

/// Scales alpha so `coverage` is as near `target` as it gets without going under.
fn keepCoverage(data: []RGBA32F, cutoff: f32, target: f32) void {
    var lo: f32 = 0;
    var hi: f32 = 256;
    for (0..24) |_| {
        const mid = (lo + hi) / 2;
        if (coverage(data, cutoff, mid) < target) lo = mid else hi = mid;
    }
    for (data) |*t| t.a = @min(1, t.a * hi);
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
    const fh = from.dimensions.height;
    const tw = to.dimensions.width;
    const th = to.dimensions.height;
    const xs = try allocator.alloc(Span, tw);
    defer allocator.free(xs);
    for (xs, 0..) |*s, x| s.* = spanOf(@intCast(x), fw, tw);
    var at: usize = 0;
    for (0..to.dimensions.depth) |z| {
        const zs = spanOf(@intCast(z), from.dimensions.depth, to.dimensions.depth);
        for (0..th) |y| {
            const ys = spanOf(@intCast(y), fh, th);
            for (xs) |xspan| {
                var sum: @Vector(4, f32) = @splat(0);
                for (0..zs.len) |i| for (0..ys.len) |j| for (0..xspan.len) |k| {
                    const t = from.data[((zs.first + i) * fh + ys.first + j) * fw + xspan.first + k];
                    const w: @Vector(4, f32) = @splat(zs.weights[i] * ys.weights[j] * xspan.weights[k]);
                    sum += @as(@Vector(4, f32), .{ t.r, t.g, t.b, t.a }) * w;
                };
                to.data[at] = .{ .r = sum[0], .g = sum[1], .b = sum[2], .a = sum[3] };
                at += 1;
            }
        }
    }
}

/// Fills ring after ring out from the kept texels, each from the ones kept or filled before it.
/// Volumes bleed across slices too.
fn bleedFloat(allocator: Allocator, image: *RawImageData(RGBA32F), options: BleedOptions) !void {
    const dims = image.dimensions;
    const kept = try allocator.alloc(bool, image.data.len);
    defer allocator.free(kept);
    for (kept, image.data) |*k, t| k.* = if (options.key) |key| !sameColour(t, key) else t.a > 0;
    // Kept, or in a ring already
    const reached = try allocator.dupe(bool, kept);
    defer allocator.free(reached);

    var ring: std.ArrayList(usize) = .empty;
    defer ring.deinit(allocator);
    var next: std.ArrayList(usize) = .empty;
    defer next.deinit(allocator);
    var colours: std.ArrayList([3]f32) = .empty;
    defer colours.deinit(allocator);

    var around: [26]usize = undefined;
    for (kept, 0..) |k, at| if (k) for (neighbours(dims, at, &around)) |n| if (!reached[n]) {
        reached[n] = true;
        try ring.append(allocator, n);
    };
    var rings: u32 = 0;
    while (ring.items.len > 0 and (options.margin == null or rings < options.margin.?)) : (rings += 1) {
        // Every texel in a ring touches a kept one, so none divide by 0
        try colours.resize(allocator, ring.items.len);
        for (ring.items, colours.items) |at, *c| {
            var sum: [3]f32 = @splat(0);
            var n: f32 = 0;
            for (neighbours(dims, at, &around)) |near| if (kept[near]) {
                const t = image.data[near];
                sum = .{ sum[0] + t.r, sum[1] + t.g, sum[2] + t.b };
                n += 1;
            };
            c.* = .{ sum[0] / n, sum[1] / n, sum[2] / n };
        }
        next.clearRetainingCapacity();
        for (ring.items, colours.items) |at, c| {
            image.data[at].r = c[0];
            image.data[at].g = c[1];
            image.data[at].b = c[2];
            kept[at] = true;
            for (neighbours(dims, at, &around)) |n| if (!reached[n]) {
                reached[n] = true;
                try next.append(allocator, n);
            };
        }
        std.mem.swap(std.ArrayList(usize), &ring, &next);
    }
}

fn sameColour(t: RGBA32F, key: RGBA32F) bool {
    const step = 0.5 / 255.0;
    return @abs(t.r - key.r) <= step and @abs(t.g - key.g) <= step and @abs(t.b - key.b) <= step;
}

/// The texels around `at`, up to 26 for volumes, 8 for images.
fn neighbours(dims: Dimensions, at: usize, out: *[26]usize) []usize {
    const w = dims.width;
    const h = dims.height;
    const x = at % w;
    const y = (at / w) % h;
    const z = at / w / h;
    var n: usize = 0;
    for ([_]i64{ -1, 0, 1 }) |dz| for ([_]i64{ -1, 0, 1 }) |dy| for ([_]i64{ -1, 0, 1 }) |dx| {
        if (dx == 0 and dy == 0 and dz == 0) continue;
        const nz = @as(i64, @intCast(z)) + dz;
        const ny = @as(i64, @intCast(y)) + dy;
        const nx = @as(i64, @intCast(x)) + dx;
        if (nz < 0 or ny < 0 or nx < 0 or nz >= dims.depth or ny >= h or nx >= w) continue;
        out[n] = @intCast((nz * h + ny) * w + nx);
        n += 1;
    };
    return out[0..n];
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

test "volumes halve in depth too, averaging slices" {
    try testing.expectEqual(4, count(.{ .width = 2, .height = 2, .depth = 8 }));
    try testing.expectEqual(Dimensions{ .width = 1, .height = 1, .depth = 2 }, dimensionsOf(.{ .width = 2, .height = 2, .depth = 8 }, 2));

    // 1 x 1 x 4: slices 0, 1, 0, 1 average to a half, then stay there
    const image = try RawImageData(RGBA32F).init(testing.allocator, .{ .width = 1, .height = 1, .depth = 4 });
    defer image.deinit();
    for (image.data, 0..) |*t, z| t.* = .{ .r = @floatFromInt(z % 2) };
    const chain = try generate(testing.allocator, RGBA32F, image, .{});
    defer chain.deinit();
    try testing.expectEqual(2, chain.levels.len);
    try testing.expectEqual(2, chain.levels[0].dimensions.depth);
    for (chain.levels[0].data) |t| try testing.expectApproxEqAbs(0.5, t.r, 1e-6);
    try testing.expectApproxEqAbs(0.5, chain.levels[1].data[0].r, 1e-6);
}

test "cutout alpha keeps its coverage down the chain" {
    // A 4 x 4 checker of alpha 1 and 0: half covered at a cutoff of 0.6, none once averaged
    const image = try RawImageData(RGBA32F).init(testing.allocator, .{ .width = 4, .height = 4 });
    defer image.deinit();
    for (image.data, 0..) |*t, i| t.* = .{ .r = 1, .a = if ((i + i / 4) % 2 == 0) 1 else 0 };
    const plain = try generate(testing.allocator, RGBA32F, image, .{});
    defer plain.deinit();
    try testing.expectEqual(0, coverage(plain.levels[0].data, 0.6, 1));

    const kept = try generate(testing.allocator, RGBA32F, image, .{ .alpha_cutoff = 0.6 });
    defer kept.deinit();
    for (kept.levels) |l| try testing.expect(coverage(l.data, 0.6, 1) >= 0.5);
}

test "normals come out unit length, from XYZ or rebuilt from XY" {
    // Two normals 90 degrees apart average to one halfway, not a shorter vector
    const image = try RawImageData(RGBA32F).init(testing.allocator, .{ .width = 2, .height = 1 });
    defer image.deinit();
    image.data[0] = .{ .r = 1, .g = 0.5, .b = 0.5, .a = 1 };
    image.data[1] = .{ .r = 0.5, .g = 0.5, .b = 1, .a = 1 };
    const chain = try generate(testing.allocator, RGBA32F, image, .{ .normals = .xyz });
    defer chain.deinit();
    const n = chain.levels[0].data[0];
    try testing.expectApproxEqAbs(0.5 + 0.5 * std.math.sqrt1_2, n.r, 1e-5);
    try testing.expectApproxEqAbs(0.5 + 0.5 * std.math.sqrt1_2, n.b, 1e-5);

    // Signed XY, as from BC5: Z comes back in blue
    image.data[0] = .{ .r = 1, .g = 0, .a = 1 };
    image.data[1] = .{ .r = 0, .g = 0, .a = 1 };
    const xy = try generate(testing.allocator, RGBA32F, image, .{ .normals = .xy, .snorm = true });
    defer xy.deinit();
    const v = xy.levels[0].data[0];
    try testing.expectApproxEqAbs(std.math.sqrt1_2, v.r, 1e-5);
    try testing.expectApproxEqAbs(std.math.sqrt1_2, v.b, 1e-5);
}

test "bleed fills as far as asked, from alpha or a key colour" {
    // A red texel at the left of a row of 6, the rest clear
    const image = try RawImageData(RGBA32F).init(testing.allocator, .{ .width = 6, .height = 1 });
    defer image.deinit();
    for (image.data, 0..) |*t, i| t.* = if (i == 0) .{ .r = 1, .a = 1 } else .{ .b = 1, .a = 0 };
    try bleed(testing.allocator, RGBA32F, image, .{ .margin = 2 });
    try testing.expectEqual(RGBA32F{ .r = 1, .a = 0 }, image.data[2]);
    try testing.expectEqual(RGBA32F{ .b = 1, .a = 0 }, image.data[3]);
    try bleed(testing.allocator, RGBA32F, image, .{ .margin = null });
    for (image.data) |t| try testing.expectEqual(1, t.r);

    // Black is empty and alpha's ignored: green spreads one ring over it
    for (image.data, 0..) |*t, i| t.* = if (i == 5) .{ .g = 1, .a = 1 } else .{ .a = 1 };
    try bleed(testing.allocator, RGBA32F, image, .{ .margin = 1, .key = .{} });
    try testing.expectEqual(RGBA32F{ .g = 1, .a = 1 }, image.data[4]);
    try testing.expectEqual(RGBA32F{ .a = 1 }, image.data[3]);
}

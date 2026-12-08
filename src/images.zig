//! Whole textures as pixels, and their mips.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Format = @import("core/format.zig").Format;
const RawImageData = @import("core/raw_image_data.zig").RawImageData;
const mips = @import("core/mips.zig");
const surface = @import("surface.zig");
const tex = @import("core/texture.zig");
const Shape = tex.Shape;
const Texture = tex.Texture;
const RGBA32F = @import("pixel_formats.zig").RGBA32F;

/// Every surface of a texture as `PixelFormat` images. Call `deinit` on it.
pub fn Images(comptime PixelFormat: type) type {
    return struct {
        const Self = @This();

        allocator: Allocator,
        /// Items, levels and sizes. The format is the one they were decoded from or will be encoded to
        shape: Shape,
        /// Item after item, each item's levels largest first
        images: []*RawImageData(PixelFormat),

        /// Every surface of `shape`, with undefined pixels.
        pub fn init(allocator: Allocator, shape: Shape) (tex.Error || Allocator.Error)!Self {
            var b = try Builder(PixelFormat).init(allocator, shape);
            errdefer b.abandon();
            for (0..shape.items()) |_| for (0..shape.levels) |level| {
                b.add(try RawImageData(PixelFormat).init(allocator, shape.levelDimensions(@intCast(level))));
            };
            return b.finish();
        }

        pub fn deinit(self: *Self) void {
            for (self.images) |i| i.deinit();
            self.allocator.free(self.images);
            self.* = undefined;
        }

        /// One item at one level: layer times six, plus the face for cubes. See `Shape.item`.
        pub fn get(self: Self, item: usize, level: u32) *RawImageData(PixelFormat) {
            std.debug.assert(item < self.shape.items() and level < self.shape.levels);
            return self.images[item * self.shape.levels + level];
        }

        /// Multiplies colour by alpha, as stored, and marks the shape premultiplied.
        pub fn premultiply(self: *Self) !void {
            try self.mapAlpha(true);
            self.shape.alpha = .premultiplied;
        }

        /// Divides colour by alpha, as stored, and marks the shape straight.
        pub fn unpremultiply(self: *Self) !void {
            try self.mapAlpha(false);
            self.shape.alpha = .straight;
        }

        fn mapAlpha(self: *Self, multiply: bool) !void {
            for (self.images) |image| {
                const float = try image.convertTo(self.allocator, RGBA32F);
                defer float.deinit();
                for (float.data) |*t| {
                    const k = if (multiply) t.a else if (t.a > 0) 1 / t.a else 0;
                    t.r *= k;
                    t.g *= k;
                    t.b *= k;
                }
                try copyInto(self.allocator, PixelFormat, float, image);
            }
        }
    };
}

/// Fills an `Images` in order, freeing what it made if it's abandoned.
fn Builder(comptime PixelFormat: type) type {
    return struct {
        const Self = @This();

        images: Images(PixelFormat),
        made: usize = 0,

        fn init(allocator: Allocator, shape: Shape) (tex.Error || Allocator.Error)!Self {
            try shape.check();
            const list = try allocator.alloc(*RawImageData(PixelFormat), shape.items() * shape.levels);
            return .{ .images = .{ .allocator = allocator, .shape = shape, .images = list } };
        }

        fn add(self: *Self, image: *RawImageData(PixelFormat)) void {
            self.images.images[self.made] = image;
            self.made += 1;
        }

        /// The next `n` places, for whoever fills them to call `filled` after.
        fn next(self: *Self, n: usize) []*RawImageData(PixelFormat) {
            return self.images.images[self.made..][0..n];
        }

        fn filled(self: *Self, n: usize) void {
            self.made += n;
        }

        fn abandon(self: *Self) void {
            for (self.images.images[0..self.made]) |i| i.deinit();
            self.images.allocator.free(self.images.images);
        }

        fn finish(self: *Self) Images(PixelFormat) {
            std.debug.assert(self.made == self.images.images.len);
            return self.images;
        }
    };
}

pub const DecodeError = surface.DecodeError || tex.Error;

/// Every surface of `texture` as `PixelFormat`. sRGB stays encoded. `io` spreads blocks over threads.
pub fn decodeTexture(allocator: Allocator, comptime PixelFormat: type, texture: Texture, io: ?std.Io) DecodeError!Images(PixelFormat) {
    const s = texture.shape;
    var b = try Builder(PixelFormat).init(allocator, s);
    errdefer b.abandon();
    for (0..s.items()) |item| for (0..s.levels) |level| {
        const l: u32 = @intCast(level);
        b.add(try surface.decodeSurface(allocator, PixelFormat, s.format, s.levelDimensions(l), try texture.surface(item, l), .{ .io = io }));
    };
    return b.finish();
}

pub const EncodeError = surface.EncodeError || tex.Error;

/// `images` as a texture of `format`, laid out in `order`. Call `deinit` on it.
pub fn encodeTexture(
    allocator: Allocator,
    comptime PixelFormat: type,
    images: Images(PixelFormat),
    format: Format,
    order: tex.Order,
    options: surface.EncodeOptions,
) EncodeError!Texture {
    var shape = images.shape;
    shape.format = format;
    var out = try Texture.alloc(allocator, shape, order);
    errdefer out.deinit();
    for (0..shape.items()) |item| for (0..shape.levels) |level| {
        const l: u32 = @intCast(level);
        try encodeInto(allocator, PixelFormat, images.get(item, l), format, options, try out.surfaceMut(item, l));
    };
    return out;
}

fn encodeInto(allocator: Allocator, comptime PixelFormat: type, image: *const RawImageData(PixelFormat), format: Format, options: surface.EncodeOptions, into: []u8) surface.EncodeError!void {
    const bytes = try surface.encodeSurface(allocator, format, PixelFormat, image, options);
    defer allocator.free(bytes);
    @memcpy(into, bytes);
}

/// `texture` as `format`, laid out in `order`. Colour stays as stored. Call `deinit` on it.
pub fn convertTexture(allocator: Allocator, texture: Texture, format: Format, order: tex.Order, options: surface.EncodeOptions) (DecodeError || EncodeError)!Texture {
    const s = texture.shape;
    var shape = s;
    shape.format = format;
    var out = try Texture.alloc(allocator, shape, order);
    errdefer out.deinit();
    for (0..s.items()) |item| for (0..s.levels) |level| {
        const l: u32 = @intCast(level);
        const image = try surface.decodeSurface(allocator, RGBA32F, s.format, s.levelDimensions(l), try texture.surface(item, l), .{ .io = options.io });
        defer image.deinit();
        try encodeInto(allocator, RGBA32F, image, format, options, try out.surfaceMut(item, l));
    };
    return out;
}

/// `from` converted into `to`, which is the same size.
fn copyInto(allocator: Allocator, comptime PixelFormat: type, from: *const RawImageData(RGBA32F), to: *RawImageData(PixelFormat)) !void {
    const back = try from.convertTo(allocator, PixelFormat);
    defer back.deinit();
    @memcpy(to.data, back.data);
}

pub const MipOptions = struct {
    /// Average colour in linear light. Null takes it from the format.
    srgb: ?bool = null,
    /// Weight colour by alpha so clear texels don't darken others. Null for yes unless premultiplied.
    alpha_weighted: ?bool = null,
    /// Clear texels take their visible neighbours' colour
    bleed: bool = true,
    /// Levels including the first. 0 for a full chain.
    levels: u32 = 0,
    /// Alpha is a cutout at this value. Each level keeps the first's share of texels at or above it.
    alpha_cutoff: ?f32 = null,
    /// Texels are normals, renormalized after averaging. Snorm formats count as -1 to 1.
    normals: mips.Normals = .none,
    /// Average the edges cube faces share, so they don't seam where faces are filtered apart
    cube_edges: bool = true,
    /// For `regenerateMips`, how levels are compressed
    encode: surface.EncodeOptions = .{},
};

/// `images` with each item's lower levels remade from its first. Call `deinit` on it.
pub fn generateMips(allocator: Allocator, comptime PixelFormat: type, images: Images(PixelFormat), options: MipOptions) !Images(PixelFormat) {
    const shape = mipShape(images.shape, options);
    var b = try Builder(PixelFormat).init(allocator, shape);
    errdefer b.abandon();
    for (0..shape.items()) |item| {
        const top = images.get(item, 0);
        b.add(try top.convertTo(allocator, PixelFormat));
        const below = b.next(shape.levels - 1);
        try mips.generateInto(allocator, PixelFormat, top, below, mipOptions(shape, options));
        b.filled(below.len);
    }
    var out = b.finish();
    errdefer out.deinit();
    if (shape.cube and options.cube_edges) {
        for (0..shape.layers) |layer| for (1..shape.levels) |level| {
            var faces: [6]*RawImageData(PixelFormat) = undefined;
            for (&faces, 0..) |*f, face| f.* = out.get(layer * 6 + face, @intCast(level));
            try joinCubeEdges(allocator, PixelFormat, faces);
        };
    }
    return out;
}

/// `texture` with lower levels remade from the first, which is kept as is. Call `deinit` on it.
pub fn regenerateMips(allocator: Allocator, texture: Texture, options: MipOptions) !Texture {
    const shape = mipShape(texture.shape, options);
    var out = try Texture.alloc(allocator, shape, texture.order);
    errdefer out.deinit();
    var first = texture.shape;
    first.levels = 1;
    var tops = try Images(RGBA32F).init(allocator, first);
    defer tops.deinit();
    for (0..shape.items()) |item| {
        const top_bytes = try texture.surface(item, 0);
        @memcpy(try out.surfaceMut(item, 0), top_bytes);
        const top = tops.get(item, 0);
        const decoded = try surface.decodeSurface(allocator, RGBA32F, shape.format, shape.dimensions(), top_bytes, .{ .io = options.encode.io });
        defer decoded.deinit();
        @memcpy(top.data, decoded.data);
    }
    if (shape.levels == 1) return out;
    var mipped = try generateMips(allocator, RGBA32F, tops, options);
    defer mipped.deinit();
    for (0..shape.items()) |item| for (1..shape.levels) |level| {
        const l: u32 = @intCast(level);
        try encodeInto(allocator, RGBA32F, mipped.get(item, l), shape.format, options.encode, try out.surfaceMut(item, l));
    };
    return out;
}

fn mipShape(shape: Shape, options: MipOptions) Shape {
    var s = shape;
    s.levels = if (options.levels == 0) shape.fullLevels() else options.levels;
    return s;
}

fn mipOptions(shape: Shape, options: MipOptions) mips.Options {
    return .{
        .srgb = options.srgb orelse shape.format.isSrgb(),
        .alpha_weighted = options.alpha_weighted orelse (shape.alpha != .premultiplied),
        .bleed = options.bleed,
        .max_levels = shape.levels - 1,
        .alpha_cutoff = options.alpha_cutoff,
        .normals = options.normals,
        .snorm = shape.format.info().numeric == .snorm,
    };
}

/// Averages each edge texel of a cube's faces with the ones it touches on other faces.
fn joinCubeEdges(allocator: Allocator, comptime PixelFormat: type, faces: [6]*RawImageData(PixelFormat)) !void {
    const n = faces[0].dimensions.width;
    var from: [6]*RawImageData(RGBA32F) = undefined;
    var made: usize = 0;
    defer for (from[0..made]) |f| f.deinit();
    for (&from, faces) |*f, face| {
        f.* = try face.convertTo(allocator, RGBA32F);
        made += 1;
    }
    var to: [6]*RawImageData(RGBA32F) = undefined;
    var copied: usize = 0;
    defer for (to[0..copied]) |t| t.deinit();
    for (&to, from) |*t, f| {
        t.* = try f.convertTo(allocator, RGBA32F);
        copied += 1;
    }

    for (0..6) |face| for (0..n) |y| for (0..n) |x| {
        if (n > 1 and x != 0 and y != 0 and x != n - 1 and y != n - 1) continue;
        var sum = vec(from[face].data[y * n + x]);
        var count: f32 = 1;
        if (n == 1) {
            // One texel a face touches every other face but its opposite, so take them all
            for (0..6) |other| if (other != face) {
                sum += vec(from[other].data[0]);
                count += 1;
            };
        } else {
            const sides = [_]struct { bool, i32, i32 }{ .{ x == 0, -1, 0 }, .{ x == n - 1, 1, 0 }, .{ y == 0, 0, -1 }, .{ y == n - 1, 0, 1 } };
            for (sides) |side| if (side[0]) {
                const at = across(@intCast(face), @intCast(x), @intCast(y), side[1], side[2], n);
                sum += vec(from[at.face].data[at.y * n + at.x]);
                count += 1;
            };
        }
        const v = sum / @as(@Vector(4, f32), @splat(count));
        to[face].data[y * n + x] = .{ .r = v[0], .g = v[1], .b = v[2], .a = v[3] };
    };
    for (to, faces) |t, face| try copyInto(allocator, PixelFormat, t, face);
}

fn vec(t: RGBA32F) @Vector(4, f32) {
    return .{ t.r, t.g, t.b, t.a };
}

/// The texel on the next face over from texel `x`, `y`, a step of `dx`, `dy` off its edge.
fn across(face: u3, x: u32, y: u32, dx: i32, dy: i32, n: u32) struct { face: u3, x: u32, y: u32 } {
    const size: f32 = @floatFromInt(n);
    // A texel past the edge, in -1 to 1 face coordinates
    const s = (2 * @as(f32, @floatFromInt(x)) + 1 + 2 * @as(f32, @floatFromInt(dx))) / size - 1;
    const t = (2 * @as(f32, @floatFromInt(y)) + 1 + 2 * @as(f32, @floatFromInt(dy))) / size - 1;
    const d: [3]f32 = switch (face) {
        0 => .{ 1, -t, -s },
        1 => .{ -1, -t, s },
        2 => .{ s, 1, t },
        3 => .{ s, -1, -t },
        4 => .{ s, -t, 1 },
        else => .{ -s, -t, -1 },
    };
    const ax = @abs(d[0]);
    const ay = @abs(d[1]);
    const az = @abs(d[2]);
    var to: u3 = undefined;
    var u: f32 = undefined;
    var v: f32 = undefined;
    if (ax >= ay and ax >= az) {
        to = if (d[0] > 0) 0 else 1;
        u = if (d[0] > 0) -d[2] / ax else d[2] / ax;
        v = -d[1] / ax;
    } else if (ay >= az) {
        to = if (d[1] > 0) 2 else 3;
        u = d[0] / ay;
        v = if (d[1] > 0) d[2] / ay else -d[2] / ay;
    } else {
        to = if (d[2] > 0) 4 else 5;
        u = if (d[2] > 0) d[0] / az else -d[0] / az;
        v = -d[1] / az;
    }
    const texel = struct {
        fn of(c: f32, count: u32) u32 {
            const i: i64 = @intFromFloat(@floor((c + 1) / 2 * @as(f32, @floatFromInt(count))));
            return @intCast(std.math.clamp(i, 0, count - 1));
        }
    };
    return .{ .face = to, .x = texel.of(u, n), .y = texel.of(v, n) };
}

const testing = std.testing;
const pf = @import("pixel_formats.zig");
const dds = @import("container/dds.zig");
const ktx2 = @import("container/ktx2.zig");

test "a cube made from six faces keeps each face's colour down its mips, through DDS" {
    const gpa = testing.allocator;
    const colours = [6]pf.RGBA8U{ .{ .r = 255 }, .{ .g = 255 }, .{ .b = 255 }, .{ .r = 255, .g = 255 }, .{ .g = 255, .b = 255 }, .{ .r = 255, .b = 255 } };
    var faces = try Images(pf.RGBA8U).init(gpa, .{ .format = .bc1_rgba_srgb, .width = 8, .height = 8, .cube = true });
    defer faces.deinit();
    for (colours, 0..) |c, face| @memset(faces.get(face, 0).data, c);

    var mipped = try generateMips(gpa, pf.RGBA8U, faces, .{ .cube_edges = false });
    defer mipped.deinit();
    try testing.expectEqual(4, mipped.shape.levels);
    var texture = try encodeTexture(gpa, pf.RGBA8U, mipped, .bc1_rgba_srgb, .item_major, .{});
    defer texture.deinit();

    var file: std.Io.Writer.Allocating = .init(gpa);
    defer file.deinit();
    try dds.write(&file.writer, texture, .{});
    var back = try decodeTexture(gpa, pf.RGBA8U, try dds.parse(file.written(), .{}), null);
    defer back.deinit();
    for (colours, 0..) |c, face| for (0..4) |level| {
        const image = back.get(face, @intCast(level));
        try testing.expectEqual(@as(u32, 8) >> @intCast(level), image.dimensions.width);
        for (image.data) |t| try testing.expectEqual(c, t);
    };
}

test "a block compressed volume encodes slice by slice, and its mips shrink in depth" {
    const gpa = testing.allocator;
    // 4 x 4 x 4, each slice one grey
    var slices = try Images(pf.RGBA8U).init(gpa, .{ .format = .bc7_unorm, .width = 4, .height = 4, .depth = 4, .dimension = .texture3d });
    defer slices.deinit();
    const volume = slices.get(0, 0);
    for (volume.data, 0..) |*t, i| {
        const v: u8 = @intCast(i / 16 * 80);
        t.* = .{ .r = v, .g = v, .b = v };
    }
    var texture = try encodeTexture(gpa, pf.RGBA8U, slices, .bc7_unorm, .level_major, .{});
    defer texture.deinit();
    try testing.expectEqual(4 * 16, texture.data.len);

    var mipped = try regenerateMips(gpa, texture, .{});
    defer mipped.deinit();
    try testing.expectEqual(3, mipped.shape.levels);
    try testing.expectEqualSlices(u8, texture.data, try mipped.surface(0, 0));
    // 2 x 2 x 2 then 1 x 1 x 1, each a block per slice
    try testing.expectEqual(2 * 16, (try mipped.surface(0, 1)).len);
    try testing.expectEqual(16, (try mipped.surface(0, 2)).len);

    var file: std.Io.Writer.Allocating = .init(gpa);
    defer file.deinit();
    try ktx2.write(gpa, &file.writer, mipped, .{});
    var parsed = try ktx2.parse(gpa, file.written(), .{});
    defer parsed.deinit();
    var back = try decodeTexture(gpa, pf.RGBA8U, parsed, null);
    defer back.deinit();
    // Slices 0 and 1 average to 40, 2 and 3 to 200, all four to 120
    const half = back.get(0, 1);
    try testing.expectEqual(2, half.dimensions.depth);
    try testing.expect(@abs(@as(i16, half.data[0].r) - 40) <= 2);
    try testing.expect(@abs(@as(i16, half.data[4].r) - 200) <= 2);
    try testing.expect(@abs(@as(i16, back.get(0, 2).data[0].r) - 120) <= 2);
}

test "each array layer gets its own chain, and sRGB ones average in linear light" {
    const gpa = testing.allocator;
    const shape: Shape = .{ .format = .r8g8b8a8_srgb, .width = 2, .height = 1, .layers = 2 };
    var layers = try Images(pf.RGBA8U).init(gpa, shape);
    defer layers.deinit();
    // Black and white in layer 0, all white in layer 1
    layers.get(0, 0).data[0] = .{};
    layers.get(0, 0).data[1] = .{ .r = 255, .g = 255, .b = 255 };
    @memset(layers.get(1, 0).data, .{ .r = 255, .g = 255, .b = 255 });
    var texture = try encodeTexture(gpa, pf.RGBA8U, layers, shape.format, .level_major, .{});
    defer texture.deinit();

    var mipped = try regenerateMips(gpa, texture, .{});
    defer mipped.deinit();
    try testing.expectEqualSlices(u8, &.{ 188, 188, 188, 255 }, try mipped.surface(0, 1));
    try testing.expectEqualSlices(u8, &.{ 255, 255, 255, 255 }, try mipped.surface(1, 1));
    // Asked as plain values, they average as numbers
    var plain = try regenerateMips(gpa, texture, .{ .srgb = false });
    defer plain.deinit();
    try testing.expectEqual(128, (try plain.surface(0, 1))[0]);
}

test "cube faces meet at the same colour along every edge and corner" {
    const gpa = testing.allocator;
    var faces = try Images(RGBA32F).init(gpa, .{ .format = .r32g32b32a32_sfloat, .width = 8, .height = 8, .cube = true });
    defer faces.deinit();
    for (0..6) |face| @memset(faces.get(face, 0).data, .{ .r = @floatFromInt(face), .a = 1 });
    var mipped = try generateMips(gpa, RGBA32F, faces, .{});
    defer mipped.deinit();

    // At 4 x 4 every edge texel matches the one across the edge, and the middle keeps its face's colour
    const n = 4;
    for (0..6) |face| for (0..n) |y| for (0..n) |x| {
        const here = mipped.get(face, 1).data[y * n + x];
        if (x == 1 or x == 2) if (y == 1 or y == 2) {
            try testing.expectEqual(@as(f32, @floatFromInt(face)), here.r);
            continue;
        };
        const sides = [_]struct { bool, i32, i32 }{ .{ x == 0, -1, 0 }, .{ x == n - 1, 1, 0 }, .{ y == 0, 0, -1 }, .{ y == n - 1, 0, 1 } };
        for (sides) |side| if (side[0]) {
            const at = across(@intCast(face), @intCast(x), @intCast(y), side[1], side[2], n);
            try testing.expect(at.face != face);
            try testing.expectApproxEqAbs(here.r, mipped.get(at.face, 1).data[at.y * n + at.x].r, 1e-5);
        };
    };
    // Edges between +X (0) and +Y (2) are their average, corners of three faces theirs
    try testing.expectApproxEqAbs(1, mipped.get(0, 1).data[1].r, 1e-5);
    try testing.expectApproxEqAbs(2, mipped.get(0, 1).data[0].r, 1e-5);
    // At 1 x 1 all six are one colour
    for (0..6) |face| try testing.expectApproxEqAbs(2.5, mipped.get(face, 3).data[0].r, 1e-5);
}

test "converting a texture keeps its shape and pixels" {
    const gpa = testing.allocator;
    const shape: Shape = .{ .format = .r8g8b8a8_unorm, .width = 4, .height = 4, .levels = 3, .layers = 2 };
    var images = try Images(pf.RGBA8U).init(gpa, shape);
    defer images.deinit();
    for (images.images, 0..) |image, i| @memset(image.data, .{ .r = @intCast(i * 20), .g = 100, .b = 200, .a = 255 });
    var texture = try encodeTexture(gpa, pf.RGBA8U, images, shape.format, .level_major, .{});
    defer texture.deinit();

    var wide = try convertTexture(gpa, texture, .r16g16b16a16_unorm, .item_major, .{});
    defer wide.deinit();
    try testing.expectEqual(tex.Order.item_major, wide.order);
    var back = try convertTexture(gpa, wide, .r8g8b8a8_unorm, .level_major, .{});
    defer back.deinit();
    try testing.expectEqualSlices(u8, texture.data, back.data);
}

test "premultiplying and back keeps colour where alpha's over 0" {
    const gpa = testing.allocator;
    var images = try Images(RGBA32F).init(gpa, .{ .format = .r32g32b32a32_sfloat, .width = 2, .height = 1 });
    defer images.deinit();
    const image = images.get(0, 0);
    image.data[0] = .{ .r = 1, .g = 0.5, .b = 0.25, .a = 0.5 };
    image.data[1] = .{ .r = 1, .a = 0 };
    try images.premultiply();
    try testing.expectEqual(.premultiplied, images.shape.alpha);
    try testing.expectEqual(RGBA32F{ .r = 0.5, .g = 0.25, .b = 0.125, .a = 0.5 }, image.data[0]);
    try testing.expectEqual(RGBA32F{ .a = 0 }, image.data[1]);
    try images.unpremultiply();
    try testing.expectEqual(RGBA32F{ .r = 1, .g = 0.5, .b = 0.25, .a = 0.5 }, image.data[0]);
}

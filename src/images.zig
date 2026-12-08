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

/// Every surface of `texture` as `PixelFormat`. sRGB stays encoded.
pub fn decodeTexture(allocator: Allocator, comptime PixelFormat: type, texture: Texture) DecodeError!Images(PixelFormat) {
    const s = texture.shape;
    var b = try Builder(PixelFormat).init(allocator, s);
    errdefer b.abandon();
    for (0..s.items()) |item| for (0..s.levels) |level| {
        const l: u32 = @intCast(level);
        b.add(try surface.decodeSurface(allocator, PixelFormat, s.format, s.levelDimensions(l), try texture.surface(item, l), .{}));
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

pub const MipOptions = struct {
    /// Average colour in linear light. Null takes it from the format.
    srgb: ?bool = null,
    /// Weight colour by alpha so clear texels don't darken others. Null for yes unless premultiplied.
    alpha_weighted: ?bool = null,
    /// Clear texels take their visible neighbours' colour
    bleed: bool = true,
    /// Levels including the first. 0 for a full chain.
    levels: u32 = 0,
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
    return b.finish();
}

/// `texture` with lower levels remade from the first, which is kept as is. Call `deinit` on it.
pub fn regenerateMips(allocator: Allocator, texture: Texture, options: MipOptions) !Texture {
    const shape = mipShape(texture.shape, options);
    var out = try Texture.alloc(allocator, shape, texture.order);
    errdefer out.deinit();
    const mip_options = mipOptions(shape, options);
    for (0..shape.items()) |item| {
        const top_bytes = try texture.surface(item, 0);
        @memcpy(try out.surfaceMut(item, 0), top_bytes);
        if (shape.levels == 1) continue;
        const top = try surface.decodeSurface(allocator, RGBA32F, shape.format, shape.dimensions(), top_bytes, .{});
        defer top.deinit();
        const chain = try mips.generate(allocator, RGBA32F, top, mip_options);
        defer chain.deinit();
        for (chain.levels, 1..) |l, level| try encodeInto(allocator, RGBA32F, l, shape.format, options.encode, try out.surfaceMut(item, @intCast(level)));
    }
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
    };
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

    var mipped = try generateMips(gpa, pf.RGBA8U, faces, .{});
    defer mipped.deinit();
    try testing.expectEqual(4, mipped.shape.levels);
    var texture = try encodeTexture(gpa, pf.RGBA8U, mipped, .bc1_rgba_srgb, .item_major, .{});
    defer texture.deinit();

    var file: std.Io.Writer.Allocating = .init(gpa);
    defer file.deinit();
    try dds.write(&file.writer, texture, .{});
    var back = try decodeTexture(gpa, pf.RGBA8U, try dds.parse(file.written(), .{}));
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
    var back = try decodeTexture(gpa, pf.RGBA8U, parsed);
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

//! Whole textures: mips, arrays, cubes and volumes in any format, as DDS and KTX2 hold them.

const std = @import("std");
const Allocator = std.mem.Allocator;

const Dimensions = @import("Dimensions.zig");
const Format = @import("format.zig").Format;
const mips = @import("mips.zig");

pub const Error = error{
    /// Sizes, counts or flags that don't go together, like a cube that isn't square
    InvalidShape,
    /// Shorter than the shape needs
    TruncatedData,
    /// A surface past the last item or level
    OutOfRange,
};

pub const Dimension = enum { texture1d, texture2d, texture3d };

/// What the alpha channel means.
pub const AlphaMode = enum(u3) {
    unknown = 0,
    straight = 1,
    premultiplied = 2,
    opaque_ = 3,
    /// Alpha holds something else, like a mask
    custom = 4,
    _,
};

/// Levels a texture can have, down to 1 x 1 x 1 from the largest side 2^31.
pub const max_levels = 32;

/// A texture's format, size and parts.
pub const Shape = struct {
    format: Format,
    width: u32,
    height: u32 = 1,
    /// More than 1 only for 3D textures
    depth: u32 = 1,
    /// Mips, the full size first. At least 1
    levels: u32 = 1,
    /// Array layers, or cubes in a cube array. At least 1
    layers: u32 = 1,
    dimension: Dimension = .texture2d,
    /// Each layer is six faces: +X, -X, +Y, -Y, +Z, -Z
    cube: bool = false,
    alpha: AlphaMode = .unknown,

    /// 2D images or volumes in a level: layers, times six for cubes.
    pub fn items(self: Shape) usize {
        return @as(usize, self.layers) * @as(usize, if (self.cube) 6 else 1);
    }

    /// The item for a layer and cube face.
    pub fn item(self: Shape, layer: usize, face: usize) usize {
        return if (self.cube) layer * 6 + face else layer;
    }

    /// The full size halved `level` times, down to 1.
    pub fn levelDimensions(self: Shape, level: u32) Dimensions {
        return mips.dimensionsOf(self.dimensions(), level);
    }

    pub fn dimensions(self: Shape) Dimensions {
        return .{ .width = self.width, .height = self.height, .depth = self.depth };
    }

    /// Bytes in one item at `level`, all its depth slices.
    pub fn surfaceSize(self: Shape, level: u32) usize {
        return self.format.imageSize(self.levelDimensions(level));
    }

    /// Bytes in every item at `level`.
    pub fn levelSize(self: Shape, level: u32) usize {
        return self.surfaceSize(level) * self.items();
    }

    /// Bytes in every level of one item.
    pub fn itemSize(self: Shape) usize {
        var total: usize = 0;
        for (0..self.levels) |l| total += self.surfaceSize(@intCast(l));
        return total;
    }

    pub fn dataSize(self: Shape) usize {
        return self.itemSize() * self.items();
    }

    /// `dataSize` without overflowing, for sizes that may not fit in memory. Needs at most `max_levels`.
    pub fn byteCount(self: Shape) u128 {
        std.debug.assert(self.levels <= max_levels);
        const b = self.format.block();
        var total: u128 = 0;
        for (0..self.levels) |l| {
            const d = self.levelDimensions(@intCast(l));
            const blocks = ((@as(u128, d.width) + b.width - 1) / b.width) * ((@as(u128, d.height) + b.height - 1) / b.height);
            total += blocks * b.bytes * d.depth;
        }
        return total * self.layers * @as(u128, if (self.cube) 6 else 1);
    }

    /// Levels down to 1 x 1 x 1.
    pub fn fullLevels(self: Shape) u32 {
        return mips.count(self.dimensions());
    }

    pub fn check(self: Shape) Error!void {
        if (self.width == 0 or self.height == 0 or self.depth == 0 or self.levels == 0 or self.layers == 0) return error.InvalidShape;
        if (self.levels > self.fullLevels()) return error.InvalidShape;
        if (self.dimension == .texture3d and self.cube) return error.InvalidShape;
        if (self.dimension != .texture3d and self.depth != 1) return error.InvalidShape;
        if (self.dimension == .texture1d and (self.height != 1 or self.cube)) return error.InvalidShape;
        if (self.cube and self.width != self.height) return error.InvalidShape;
        // Sizes have to fit in memory
        if (self.byteCount() > std.math.maxInt(usize)) return error.InvalidShape;
    }
};

/// How surfaces follow one another.
pub const Order = enum {
    /// Each level with every item in it, largest first: KTX2's and Vulkan's
    level_major,
    /// Each item with every level of it: DDS's and Direct3D's subresources
    item_major,
};

/// A texture's bytes and where each surface is in them. Borrowed unless made with `alloc`.
pub const Texture = struct {
    shape: Shape,
    order: Order,
    data: []const u8,
    /// Where each level starts: in `data` for level major, in each item for item major
    level_at: [max_levels]usize,
    /// Set when the texture owns `data`
    allocator: ?Allocator = null,

    /// `data` laid out in `order`, surfaces back to back. Trailing bytes are left out.
    pub fn view(shape: Shape, order: Order, data: []const u8) Error!Texture {
        try shape.check();
        const size = shape.dataSize();
        if (data.len < size) return error.TruncatedData;
        return .{ .shape = shape, .order = order, .data = data[0..size], .level_at = packedLevels(shape, order) };
    }

    /// A texture with undefined bytes, for `surfaceMut`. Call `deinit` on it.
    pub fn alloc(allocator: Allocator, shape: Shape, order: Order) (Error || Allocator.Error)!Texture {
        try shape.check();
        const data = try allocator.alloc(u8, shape.dataSize());
        return .{ .shape = shape, .order = order, .data = data, .level_at = packedLevels(shape, order), .allocator = allocator };
    }

    /// Levels at their own offsets in `data`, each holding every item: as KTX2 files store them.
    pub fn levelsAt(shape: Shape, data: []const u8, offsets: []const usize) Error!Texture {
        try shape.check();
        if (offsets.len != shape.levels) return error.InvalidShape;
        var t: Texture = .{ .shape = shape, .order = .level_major, .data = data, .level_at = @splat(0) };
        for (offsets, 0..) |at, l| {
            if (at > data.len or data.len - at < shape.levelSize(@intCast(l))) return error.TruncatedData;
            t.level_at[l] = at;
        }
        return t;
    }

    pub fn deinit(self: *Texture) void {
        if (self.allocator) |a| a.free(self.data);
        self.* = undefined;
    }

    /// One item at one level: layer times six, plus the face for cubes. All depth slices for 3D.
    pub fn surface(self: Texture, item: usize, level: u32) Error![]const u8 {
        if (item >= self.shape.items() or level >= self.shape.levels) return error.OutOfRange;
        const len = self.shape.surfaceSize(level);
        const at = switch (self.order) {
            .level_major => self.level_at[level] + item * len,
            .item_major => item * self.shape.itemSize() + self.level_at[level],
        };
        return self.data[at..][0..len];
    }

    /// `surface`, to write to. Only for textures made with `alloc`.
    pub fn surfaceMut(self: Texture, item: usize, level: u32) Error![]u8 {
        std.debug.assert(self.allocator != null);
        return @constCast(try self.surface(item, level));
    }

    /// Every item at `level`, when they're back to back: always for level major.
    pub fn levelData(self: Texture, l: u32) Error![]const u8 {
        if (l >= self.shape.levels) return error.OutOfRange;
        if (self.order == .item_major and self.shape.items() > 1) return error.OutOfRange;
        return self.data[self.level_at[l]..][0..self.shape.levelSize(l)];
    }
};

fn packedLevels(shape: Shape, order: Order) [max_levels]usize {
    var at: [max_levels]usize = @splat(0);
    var next: usize = 0;
    for (0..shape.levels) |l| {
        at[l] = next;
        next += switch (order) {
            .level_major => shape.levelSize(@intCast(l)),
            .item_major => shape.surfaceSize(@intCast(l)),
        };
    }
    return at;
}

const testing = std.testing;

test "surfaces are found in either order" {
    const shape: Shape = .{ .format = .r8_unorm, .width = 4, .height = 2, .levels = 3, .layers = 2 };
    try testing.expectEqual(8 + 2 + 1, shape.itemSize());
    var bytes: [22]u8 = undefined;
    for (&bytes, 0..) |*b, i| b.* = @intCast(i);

    // Level 0 of both items, then level 1 of both, then 2
    const by_level = try Texture.view(shape, .level_major, &bytes);
    try testing.expectEqual(8, (try by_level.surface(1, 0))[0]);
    try testing.expectEqual(18, (try by_level.surface(1, 1))[0]);
    try testing.expectEqual(21, (try by_level.surface(1, 2))[0]);
    try testing.expectEqual(4, (try by_level.levelData(1)).len);

    // Every level of item 0, then of item 1
    const by_item = try Texture.view(shape, .item_major, &bytes);
    try testing.expectEqual(11, (try by_item.surface(1, 0))[0]);
    try testing.expectEqual(8, (try by_item.surface(0, 1))[0]);
    try testing.expectEqual(21, (try by_item.surface(1, 2))[0]);
    try testing.expectError(error.OutOfRange, by_item.surface(2, 0));
    try testing.expectError(error.OutOfRange, by_item.levelData(0));
    try testing.expectError(error.TruncatedData, Texture.view(shape, .item_major, bytes[0..21]));
}

test "shapes that don't go together are refused" {
    const bad = [_]Shape{
        .{ .format = .r8_unorm, .width = 4, .height = 4, .levels = 4 },
        .{ .format = .r8_unorm, .width = 4, .height = 2, .cube = true },
        .{ .format = .r8_unorm, .width = 4, .height = 4, .depth = 2 },
        .{ .format = .r8_unorm, .width = 4, .height = 2, .dimension = .texture1d },
        .{ .format = .r8_unorm, .width = 0 },
        .{ .format = .r32g32b32a32_sfloat, .width = 1 << 31, .height = 1 << 31, .layers = 1 << 31 },
    };
    for (bad) |s| try testing.expectError(error.InvalidShape, s.check());
    // A volume's depth counts toward its levels
    try (Shape{ .format = .r8_unorm, .width = 2, .height = 2, .depth = 8, .levels = 4, .dimension = .texture3d }).check();
}

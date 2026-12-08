const std = @import("std");
const Allocator = std.mem.Allocator;

const conversion = @import("../core/conversion.zig");
const RawImageData = @import("../core/raw_image_data.zig").RawImageData;
const Dimensions = @import("../core/Dimensions.zig");

/// Decodes a whole image made of `BlockType` blocks. See `texzel.decode`.
pub fn decodeImage(
    allocator: Allocator,
    comptime BlockType: type,
    comptime PixelFormat: type,
    dimensions: Dimensions,
    compressed_data: []const u8,
    options: BlockType.DecodeOptions,
    io: ?std.Io,
) !*RawImageData(PixelFormat) {
    // Check before allocating
    if (compressed_data.len < compressedSize(BlockType, dimensions)) return error.SourceTooSmall;

    const image_data = try RawImageData(PixelFormat).init(allocator, dimensions);
    errdefer image_data.deinit();

    try decodeInto(BlockType, PixelFormat, dimensions, compressed_data, options, image_data.data, io);
    return image_data;
}

/// `decodeImage` into `pixels`, at least `dimensions.size()` of them, so a buffer can be reused.
/// With `io`, rows of blocks are spread over its threads. The output is the same either way.
pub fn decodeInto(
    comptime BlockType: type,
    comptime PixelFormat: type,
    dimensions: Dimensions,
    compressed_data: []const u8,
    options: BlockType.DecodeOptions,
    pixels: []PixelFormat,
    io: ?std.Io,
) !void {
    if (compressed_data.len < compressedSize(BlockType, dimensions)) return error.SourceTooSmall;
    if (pixels.len < dimensions.size()) return error.DestinationTooSmall;
    // Volumes are slices of 2D blocks, one after another
    const slice = dimensions.slice();
    const slice_bytes = compressedSize(BlockType, slice);
    const Task = struct {
        fn run(d: Dimensions, data: []const u8, o: BlockType.DecodeOptions, out: []PixelFormat, first: usize, end: usize) void {
            decodeRows(BlockType, PixelFormat, d, data, o, out, first, end);
        }
    };
    var group: std.Io.Group = .init;
    for (0..dimensions.depth) |z| {
        const data = compressed_data[z * slice_bytes ..][0..slice_bytes];
        const out = pixels[z * slice.size() ..][0..slice.size()];
        var tasks = taskRows(BlockType, slice);
        while (tasks.next()) |rows| {
            if (io) |i| group.async(i, Task.run, .{ slice, data, options, out, rows[0], rows[1] }) else Task.run(slice, data, options, out, rows[0], rows[1]);
        }
    }
    if (io) |i| try group.await(i);
}

/// A slice's block rows in runs for tasks: about 64, each big enough that handing it over costs little.
fn taskRows(comptime BlockType: type, slice: Dimensions) struct {
    row: usize = 0,
    height: usize,
    step: usize,

    fn next(self: *@This()) ?[2]usize {
        if (self.row >= self.height) return null;
        defer self.row += self.step;
        return .{ self.row, @min(self.height, self.row + self.step) };
    }
} {
    const blocks = calculateBlocksInTexture(BlockType, slice);
    return .{ .height = blocks.height, .step = @max(1, std.math.divCeil(usize, blocks.height, 64) catch unreachable, 256 / blocks.width) };
}

/// Block rows `first` up to `end` of one slice.
fn decodeRows(
    comptime BlockType: type,
    comptime PixelFormat: type,
    dimensions: Dimensions,
    compressed_data: []const u8,
    options: BlockType.DecodeOptions,
    pixels: []PixelFormat,
    first: usize,
    end: usize,
) void {
    const blocks = calculateBlocksInTexture(BlockType, dimensions);
    const compressed_blocks = std.mem.bytesAsSlice(BlockType, compressed_data);

    for (first..end) |by| {
        for (0..blocks.width) |bx| {
            const texels = compressed_blocks[by * blocks.width + bx].decodeBlock(options);

            // Edge blocks can hang off the image, so only copy the part that's inside
            const x0 = bx * BlockType.texel_width;
            const y0 = by * BlockType.texel_height;
            const cols = @min(BlockType.texel_width, dimensions.width - x0);
            const rows = @min(BlockType.texel_height, dimensions.height - y0);

            const full_block = cols == BlockType.texel_width and rows == BlockType.texel_height;

            if (full_block) {
                // Unrolled so the compiler can write straight from the decoder
                inline for (0..BlockType.texel_height) |y| {
                    const dst = pixels[(y0 + y) * dimensions.width + x0 ..][0..BlockType.texel_width];
                    inline for (dst, 0..) |*out, x| out.* = convert(PixelFormat, texels[y * BlockType.texel_width + x]);
                }
            } else {
                for (0..rows) |y| {
                    const dst = pixels[(y0 + y) * dimensions.width + x0 ..][0..cols];
                    for (dst, 0..) |*out, x| out.* = convert(PixelFormat, texels[y * BlockType.texel_width + x]);
                }
            }
        }
    }
}

/// Bytes of `BlockType` blocks needed to cover `dimensions`.
pub fn compressedSize(comptime BlockType: type, dimensions: Dimensions) usize {
    return calculateBlocksInTexture(BlockType, dimensions).size() * @sizeOf(BlockType);
}

inline fn convert(comptime Target: type, texel: anytype) Target {
    return if (@TypeOf(texel) == Target) texel else conversion.convertTexel(texel, Target);
}

/// Encodes a whole image into `BlockType` blocks. See `texzel.encode`.
pub fn encodeImage(
    allocator: Allocator,
    comptime BlockType: type,
    comptime PixelFormat: type,
    image_data: *const RawImageData(PixelFormat),
    options: BlockType.EncodeOptions,
    io: ?std.Io,
) ![]u8 {
    // The result is handed back as bytes, so the block type can't need extra alignment.
    comptime std.debug.assert(@alignOf(BlockType) == 1);

    const compressed_blocks = try allocator.alloc(BlockType, calculateBlocksInTexture(BlockType, image_data.dimensions).size());
    errdefer allocator.free(compressed_blocks);

    try encodeInto(BlockType, PixelFormat, image_data.dimensions, image_data.data, options, std.mem.sliceAsBytes(compressed_blocks), io);
    return std.mem.sliceAsBytes(compressed_blocks);
}

/// `encodeImage` of `pixels` into `compressed`, at least `compressedSize` bytes, allocating nothing.
/// With `io`, rows of blocks are spread over its threads. The output is the same either way.
pub fn encodeInto(
    comptime BlockType: type,
    comptime PixelFormat: type,
    dimensions: Dimensions,
    pixels: []const PixelFormat,
    options: BlockType.EncodeOptions,
    compressed: []u8,
    io: ?std.Io,
) !void {
    comptime std.debug.assert(@alignOf(BlockType) == 1);

    if (pixels.len < dimensions.size()) return error.SourceTooSmall;
    if (compressed.len < compressedSize(BlockType, dimensions)) return error.DestinationTooSmall;
    const slice = dimensions.slice();
    const slice_bytes = compressedSize(BlockType, slice);
    const Task = struct {
        fn run(d: Dimensions, p: []const PixelFormat, o: BlockType.EncodeOptions, out: []u8, first: usize, end: usize) void {
            encodeRows(BlockType, PixelFormat, d, p, o, out, first, end);
        }
    };
    var group: std.Io.Group = .init;
    for (0..dimensions.depth) |z| {
        const part = pixels[z * slice.size() ..][0..slice.size()];
        const out = compressed[z * slice_bytes ..][0..slice_bytes];
        var tasks = taskRows(BlockType, slice);
        while (tasks.next()) |rows| {
            if (io) |i| group.async(i, Task.run, .{ slice, part, options, out, rows[0], rows[1] }) else Task.run(slice, part, options, out, rows[0], rows[1]);
        }
    }
    if (io) |i| try group.await(i);
}

/// Block rows `first` up to `end` of one slice.
fn encodeRows(
    comptime BlockType: type,
    comptime PixelFormat: type,
    dimensions: Dimensions,
    pixels: []const PixelFormat,
    options: BlockType.EncodeOptions,
    compressed: []u8,
    first: usize,
    end: usize,
) void {
    const blocks = calculateBlocksInTexture(BlockType, dimensions);
    const compressed_blocks = std.mem.bytesAsSlice(BlockType, compressed);

    // Pixels past the edge reuse the last valid texel so padding doesn't skew the endpoints much.
    var last_valid: BlockType.TexelFormat = .{};

    for (first..end) |by| {
        for (0..blocks.width) |bx| {
            var texels: [BlockType.texel_count]BlockType.TexelFormat = undefined;

            for (0..BlockType.texel_height) |y| {
                for (0..BlockType.texel_width) |x| {
                    const global_x = bx * BlockType.texel_width + x;
                    const global_y = by * BlockType.texel_height + y;

                    if (global_x < dimensions.width and global_y < dimensions.height) {
                        const pixel = pixels[global_y * dimensions.width + global_x];
                        last_valid = if (BlockType.TexelFormat == PixelFormat)
                            pixel
                        else
                            conversion.convertTexel(pixel, BlockType.TexelFormat);
                    }

                    texels[y * BlockType.texel_width + x] = last_valid;
                }
            }

            compressed_blocks[by * blocks.width + bx] = BlockType.encodeBlock(texels, options);
        }
    }
}

/// Weighted average of two ints, `(a * w0 + b * w1) / (w0 + w1)`.
pub fn mixValue(comptime T: type, a: T, b: T, w0: u32, w1: u32) T {
    // Wide enough for value * weight without overflowing.
    const Wide = @Int(.unsigned, @bitSizeOf(T) + 32);

    const a_wide: Wide = a;
    const b_wide: Wide = b;
    const interpolated = (@as(Wide, w0) * a_wide + @as(Wide, w1) * b_wide) / (@as(Wide, w0) + w1);
    return @intCast(interpolated);
}

/// `mixValue` applied to every field of a struct.
pub fn mixStruct(a: anytype, b: @TypeOf(a), w0: u32, w1: u32) @TypeOf(a) {
    const T = @TypeOf(a);
    const info = @typeInfo(T).@"struct";

    var result: T = undefined;
    inline for (info.field_names, info.field_types) |name, FieldType| {
        @field(result, name) = mixValue(FieldType, @field(a, name), @field(b, name), w0, w1);
    }
    return result;
}

/// Number of blocks needed to cover a texture, rounding partial blocks up.
pub fn calculateBlocksInTexture(comptime BlockType: type, dimensions: Dimensions) Dimensions {
    return .{
        .width = std.math.divCeil(u32, dimensions.width, BlockType.texel_width) catch unreachable,
        .height = std.math.divCeil(u32, dimensions.height, BlockType.texel_height) catch unreachable,
        .depth = dimensions.depth,
    };
}

test calculateBlocksInTexture {
    const Block = struct {
        const texel_width = 4;
        const texel_height = 4;
    };

    try std.testing.expectEqual(Dimensions{ .width = 128, .height = 128 }, calculateBlocksInTexture(Block, .{ .width = 512, .height = 512 }));
    try std.testing.expectEqual(Dimensions{ .width = 125, .height = 126 }, calculateBlocksInTexture(Block, .{ .width = 500, .height = 501 }));
    try std.testing.expectEqual(Dimensions{ .width = 1, .height = 1 }, calculateBlocksInTexture(Block, .{ .width = 1, .height = 3 }));
}

test "decodeImage rejects short input" {
    const BC1Block = @import("bc1.zig").BC1Block;
    const RGBA8U = @import("../pixel_formats.zig").RGBA8U;

    const too_short: [@sizeOf(BC1Block)]u8 = @splat(0);
    try std.testing.expectError(
        error.SourceTooSmall,
        decodeImage(std.testing.allocator, BC1Block, RGBA8U, .{ .width = 8, .height = 4 }, &too_short, .{}, null),
    );
}

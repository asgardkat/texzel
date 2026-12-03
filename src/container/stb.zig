//! PNG, JPEG, BMP, TGA and GIF in, PNG out, through stb. Only with `-Dstb=true`, else a compile error.

const std = @import("std");
const build_options = @import("build_options");

const RawImageData = @import("../core/raw_image_data.zig").RawImageData;
const Dimensions = @import("../core/Dimensions.zig");
const RGBA8U = @import("../pixel_formats.zig").RGBA8U;

pub const enabled = build_options.stb;

pub const Error = error{
    OutOfMemory,
    /// Not a file stb can read, or sizes that don't add up
    InvalidImage,
    /// Wider or taller than `DecodeOptions.max_side`
    TooBig,
};

pub const DecodeOptions = struct {
    /// Bigger files are refused before decoding, so a bad one can't ask for gigabytes
    max_side: u32 = 16384,
};

/// Any of PNG, JPEG, BMP, TGA or GIF (its first frame), as RGBA. Call `deinit` on it.
pub fn decode(allocator: std.mem.Allocator, bytes: []const u8, options: DecodeOptions) Error!*RawImageData(RGBA8U) {
    needStb();
    if (bytes.len == 0 or bytes.len > std.math.maxInt(c_int)) return error.InvalidImage;
    var gpa = allocator;
    const hooks: Hooks = .of(&gpa);

    var width: c_int = 0;
    var height: c_int = 0;
    if (texzel_stb_info(&hooks, bytes.ptr, @intCast(bytes.len), &width, &height) == 0) return error.InvalidImage;
    if (width <= 0 or height <= 0) return error.InvalidImage;
    if (width > options.max_side or height > options.max_side) return error.TooBig;
    var failure: ?[*:0]const u8 = null;
    const decoded = texzel_stb_decode(&hooks, bytes.ptr, @intCast(bytes.len), &width, &height, &failure) orelse {
        const reason = std.mem.span(failure orelse "");
        return if (std.mem.eql(u8, reason, "outofmem")) error.OutOfMemory else error.InvalidImage;
    };
    defer texzel_stb_release(&hooks, decoded);
    const dimensions: Dimensions = .{ .width = @intCast(width), .height = @intCast(height) };
    return RawImageData(RGBA8U).initFromBuffer(allocator, dimensions, decoded[0 .. dimensions.size() * 4]) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidImage,
    };
}

/// A PNG file of `image`. The caller owns it.
pub fn encodePng(allocator: std.mem.Allocator, image: *const RawImageData(RGBA8U)) Error![]u8 {
    needStb();
    const width = image.dimensions.width;
    const height = image.dimensions.height;
    if (width == 0 or height == 0 or width > std.math.maxInt(i32) / 4 or height > std.math.maxInt(i32)) return error.InvalidImage;
    const bytes = std.math.mul(usize, image.dimensions.size(), 4) catch return error.InvalidImage;
    if (bytes > std.math.maxInt(i32) - height) return error.InvalidImage;
    var gpa = allocator;
    const hooks: Hooks = .of(&gpa);

    var out: Output = .{ .gpa = allocator };
    const stride: c_int = @intCast(width * 4);
    if (texzel_stb_png(&hooks, Output.write, &out, @intCast(width), @intCast(height), image.asBuffer().ptr, stride) == 0 or out.bytes == null) {
        if (out.bytes) |b| allocator.free(b);
        return error.OutOfMemory;
    }
    return out.bytes.?;
}

fn needStb() void {
    if (!enabled) @compileError("texzel's stb container needs texzel built with -Dstb=true");
}

/// stb_image_write hands over the whole file in one call.
const Output = struct {
    gpa: std.mem.Allocator,
    bytes: ?[]u8 = null,

    fn write(context: ?*anyopaque, data: ?*anyopaque, size: c_int) callconv(.c) void {
        const self: *Output = @ptrCast(@alignCast(context.?));
        if (self.bytes != null or size <= 0) return;
        const from: [*]const u8 = @ptrCast(data orelse return);
        self.bytes = self.gpa.dupe(u8, from[0..@intCast(size)]) catch null;
    }
};

/// The allocator, passed into each call so stb.c needs nothing linked from Zig. Matches its struct.
const Hooks = extern struct {
    context: *anyopaque,
    alloc: *const fn (context: *anyopaque, size: usize) callconv(.c) ?*anyopaque = allocBlock,
    realloc: *const fn (context: *anyopaque, ptr: ?*anyopaque, size: usize) callconv(.c) ?*anyopaque = reallocBlock,
    free: *const fn (context: *anyopaque, ptr: ?*anyopaque) callconv(.c) void = freeBlock,
    assert_failed: *const fn (expr: [*:0]const u8) callconv(.c) void = assertFailed,

    fn of(gpa: *std.mem.Allocator) Hooks {
        return .{ .context = gpa };
    }

    /// Each block keeps its size just before what stb gets.
    const header = 16;

    fn allocatorOf(context: *anyopaque) *std.mem.Allocator {
        return @ptrCast(@alignCast(context));
    }

    fn blockOf(ptr: *anyopaque) []align(header) u8 {
        const base: [*]align(header) u8 = @alignCast(@as([*]u8, @ptrCast(ptr)) - header);
        const total = std.mem.bytesToValue(usize, base[0..@sizeOf(usize)]);
        return base[0..total];
    }

    fn allocBlock(context: *anyopaque, size: usize) callconv(.c) ?*anyopaque {
        const total = std.math.add(usize, size, header) catch return null;
        const block = allocatorOf(context).alignedAlloc(u8, .fromByteUnits(header), total) catch return null;
        block[0..@sizeOf(usize)].* = std.mem.toBytes(total);
        return block.ptr + header;
    }

    fn reallocBlock(context: *anyopaque, ptr: ?*anyopaque, size: usize) callconv(.c) ?*anyopaque {
        const old = ptr orelse return allocBlock(context, size);
        const total = std.math.add(usize, size, header) catch return null;
        const block = allocatorOf(context).realloc(blockOf(old), total) catch return null;
        block[0..@sizeOf(usize)].* = std.mem.toBytes(total);
        return block.ptr + header;
    }

    fn freeBlock(context: *anyopaque, ptr: ?*anyopaque) callconv(.c) void {
        allocatorOf(context).free(blockOf(ptr orelse return));
    }

    fn assertFailed(expr: [*:0]const u8) callconv(.c) void {
        std.debug.panic("stb assertion failed: {s}", .{expr});
    }
};

extern fn texzel_stb_info(hooks: *const Hooks, bytes: [*]const u8, len: c_int, width: *c_int, height: *c_int) c_int;
extern fn texzel_stb_decode(hooks: *const Hooks, bytes: [*]const u8, len: c_int, width: *c_int, height: *c_int, failure: *?[*:0]const u8) ?[*]u8;
extern fn texzel_stb_release(hooks: *const Hooks, pixels: ?*anyopaque) void;
extern fn texzel_stb_png(
    hooks: *const Hooks,
    write: *const fn (context: ?*anyopaque, data: ?*anyopaque, size: c_int) callconv(.c) void,
    context: ?*anyopaque,
    width: c_int,
    height: c_int,
    rgba: [*]const u8,
    stride: c_int,
) c_int;

const tests = struct {
    const testing = std.testing;

    test "png round trip" {
        var pixels = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 0, 10, 20, 30, 255 };
        const image = try RawImageData(RGBA8U).initFromBuffer(testing.allocator, .{ .width = 2, .height = 2 }, &pixels);
        defer image.deinit();
        const png = try encodePng(testing.allocator, image);
        defer testing.allocator.free(png);
        try testing.expectEqualSlices(u8, "\x89PNG", png[0..4]);
        const back = try decode(testing.allocator, png, .{});
        defer back.deinit();
        try testing.expectEqual(Dimensions{ .width = 2, .height = 2 }, back.dimensions);
        try testing.expectEqualSlices(u8, &pixels, back.asBuffer());
    }

    test "bmp and tga come out RGBA" {
        // 1x1 24-bit BMP, blue then green then red
        const bmp = [_]u8{ 'B', 'M', 58, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0, 40, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 24, 0, 0, 0, 0, 0, 4, 0, 0, 0 } ++ @as([16]u8, @splat(0)) ++ [_]u8{ 30, 20, 10, 0 };
        const a = try decode(testing.allocator, &bmp, .{});
        defer a.deinit();
        try testing.expectEqualSlices(u8, &.{ 10, 20, 30, 255 }, a.asBuffer());

        // 1x1 uncompressed 32-bit TGA, BGRA
        const tga = [_]u8{ 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 1, 0, 32, 8, 3, 2, 1, 4 };
        const b = try decode(testing.allocator, &tga, .{});
        defer b.deinit();
        try testing.expectEqualSlices(u8, &.{ 1, 2, 3, 4 }, b.asBuffer());
    }

    test "junk and huge sizes are refused" {
        try testing.expectError(error.InvalidImage, decode(testing.allocator, "not an image", .{}));
        try testing.expectError(error.InvalidImage, decode(testing.allocator, "", .{}));
        // A PNG claiming 20000 by 1, with an empty IDAT since that's where stb stops looking
        var png = [_]u8{ 0x89, 'P', 'N', 'G', 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 13, 'I', 'H', 'D', 'R', 0, 0, 0x4e, 0x20, 0, 0, 0, 1, 8, 6, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 'I', 'D', 'A', 'T' };
        std.mem.writeInt(u32, png[29..33], std.hash.Crc32.hash(png[12..29]), .big);
        try testing.expectError(error.TooBig, decode(testing.allocator, &png, .{}));
    }
};

test {
    if (enabled) _ = tests;
}

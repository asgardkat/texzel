//! Texture files. `read` and `write` handle single image ones; DDS has its own API in `dds`.

const std = @import("std");
const RawImageData = @import("core/raw_image_data.zig").RawImageData;
const pixel_formats = @import("pixel_formats.zig");

pub const dds = @import("container/dds.zig");
pub const exr = @import("container/exr.zig");
/// Only with `-Dstb=true`, see `stb.enabled`.
pub const stb = @import("container/stb.zig");

/// What `write` can make.
pub const FileFormat = enum {
    /// Needs `-Dstb=true`
    png,
    /// Half or full floats, so HDR survives
    exr,

    /// What `write` takes for each format.
    pub fn WriteOptions(comptime format: FileFormat) type {
        return switch (format) {
            .png => struct {},
            .exr => exr.WriteOptions,
        };
    }
};

pub const Error = error{
    OutOfMemory,
    /// Not a file it can read, or sizes that don't add up
    InvalidImage,
    /// Wider or taller than `ReadOptions.max_side`
    TooBig,
    /// A format it can't read in this build, like PNG without `-Dstb=true`, or tiled EXR
    UnsupportedFormat,
};

pub const ReadOptions = struct {
    /// Bigger files are refused before decoding, so a bad one can't ask for gigabytes
    max_side: u32 = 16384,
};

/// EXR, or with `-Dstb=true` PNG, JPEG, BMP, TGA or GIF, as `PixelFormat`. Call `deinit` on it.
pub fn read(allocator: std.mem.Allocator, comptime PixelFormat: type, bytes: []const u8, options: ReadOptions) Error!*RawImageData(PixelFormat) {
    if (std.mem.startsWith(u8, bytes, &exr.magic)) return exr.decode(allocator, PixelFormat, bytes, .{ .max_side = options.max_side });
    if (!stb.enabled) return error.UnsupportedFormat;
    const rgba = try stb.decode(allocator, bytes, .{ .max_side = options.max_side });
    if (PixelFormat == pixel_formats.RGBA8U) return rgba;
    defer rgba.deinit();
    return convert(allocator, PixelFormat, rgba);
}

/// `image` as a `format` file, converted to what the format holds first. The caller owns it.
pub fn write(
    allocator: std.mem.Allocator,
    comptime format: FileFormat,
    comptime PixelFormat: type,
    image: *const RawImageData(PixelFormat),
    options: format.WriteOptions(),
) Error![]u8 {
    switch (format) {
        .png => {
            if (!stb.enabled) @compileError("writing PNG needs texzel built with -Dstb=true");
            if (PixelFormat == pixel_formats.RGBA8U) return stb.encodePng(allocator, image);
            const rgba = try convert(allocator, pixel_formats.RGBA8U, image);
            defer rgba.deinit();
            return stb.encodePng(allocator, rgba);
        },
        .exr => return exr.encode(allocator, PixelFormat, image, options),
    }
}

fn convert(allocator: std.mem.Allocator, comptime To: type, image: anytype) Error!*RawImageData(To) {
    return image.convertTo(allocator, To) catch |err| if (err == error.OutOfMemory) error.OutOfMemory else error.InvalidImage;
}

test "read and write" {
    const testing = std.testing;
    const gpa = testing.allocator;
    var halves = [_]pixel_formats.RGB16F{ .{ .r = 1, .g = 1, .b = 0 }, .{ .r = 0, .g = 0, .b = 1 } };
    const image: RawImageData(pixel_formats.RGB16F) = .{ .allocator = gpa, .dimensions = .{ .width = 2, .height = 1 }, .data = &halves };

    const file = try write(gpa, .exr, pixel_formats.RGB16F, &image, .{ .compression = .rle });
    defer gpa.free(file);
    const from_exr = try read(gpa, pixel_formats.RGB16F, file, .{});
    defer from_exr.deinit();
    try testing.expectEqualSlices(pixel_formats.RGB16F, &halves, from_exr.data);

    if (!stb.enabled) {
        try testing.expectError(error.UnsupportedFormat, read(gpa, pixel_formats.RGBA8U, "\x89PNG", .{}));
        return;
    }
    const png = try write(gpa, .png, pixel_formats.RGB16F, &image, .{});
    defer gpa.free(png);
    const back = try read(gpa, pixel_formats.RGB16F, png, .{});
    defer back.deinit();
    try testing.expectEqualSlices(pixel_formats.RGB16F, &halves, back.data);
    try testing.expectError(error.TooBig, read(gpa, pixel_formats.RGBA8U, png, .{ .max_side = 1 }));
}

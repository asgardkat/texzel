//! Texture files. `read` and `write` handle single image ones; DDS and KTX2 have their own APIs.

const std = @import("std");
const RawImageData = @import("core/raw_image_data.zig").RawImageData;
const pixel_formats = @import("pixel_formats.zig");

pub const dds = @import("container/dds.zig");
pub const exr = @import("container/exr.zig");
pub const png = @import("container/png.zig");
pub const bmp = @import("container/bmp.zig");
pub const tga = @import("container/tga.zig");
pub const ktx2 = @import("container/ktx2.zig");

/// What `write` can make.
pub const FileFormat = enum {
    /// 8 bit gray, RGB or RGBA
    png,
    /// 24 bit, or 32 with alpha
    bmp,
    /// 24 bit, or 32 with alpha
    tga,
    /// Half or full floats, so HDR survives
    exr,

    /// What `write` takes for each format.
    pub fn WriteOptions(comptime format: FileFormat) type {
        return switch (format) {
            .png, .bmp => struct {},
            .tga => tga.WriteOptions,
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
    /// A format it can't read, like JPEG, or a part of one, like tiled EXR
    UnsupportedFormat,
};

pub const ReadOptions = struct {
    /// Bigger files are refused before decoding, so a bad one can't ask for gigabytes
    max_side: u32 = 16384,
};

/// EXR, PNG, BMP or TGA, as `PixelFormat`. Call `deinit` on it.
pub fn read(allocator: std.mem.Allocator, comptime PixelFormat: type, bytes: []const u8, options: ReadOptions) Error!*RawImageData(PixelFormat) {
    if (std.mem.startsWith(u8, bytes, &exr.magic)) return exr.decode(allocator, PixelFormat, bytes, .{ .max_side = options.max_side });
    if (std.mem.startsWith(u8, bytes, &png.magic)) return png.decode(allocator, PixelFormat, bytes, .{ .max_side = options.max_side });
    const rgba = if (bmp.looksLike(bytes))
        try bmp.decode(allocator, bytes, .{ .max_side = options.max_side })
        // TGA has no magic, so it's last: JPEG and GIF never look like it
    else if (tga.looksLike(bytes))
        try tga.decode(allocator, bytes, .{ .max_side = options.max_side })
    else
        return error.UnsupportedFormat;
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
    if (format == .exr) return exr.encode(allocator, PixelFormat, image, options);
    if (PixelFormat != pixel_formats.RGBA8U) {
        const rgba = try convert(allocator, pixel_formats.RGBA8U, image);
        defer rgba.deinit();
        return write(allocator, format, pixel_formats.RGBA8U, rgba, options);
    }
    return switch (format) {
        .png => png.encode(allocator, image),
        .bmp => bmp.encode(allocator, image),
        .tga => tga.encode(allocator, image, options),
        .exr => unreachable,
    };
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

    inline for (.{ .png, .bmp, .tga }) |format| {
        const other = try write(gpa, format, pixel_formats.RGB16F, &image, .{});
        defer gpa.free(other);
        const back = try read(gpa, pixel_formats.RGB16F, other, .{});
        defer back.deinit();
        try testing.expectEqualSlices(pixel_formats.RGB16F, &halves, back.data);
        try testing.expectError(error.TooBig, read(gpa, pixel_formats.RGBA8U, other, .{ .max_side = 1 }));
    }
    try testing.expectError(error.UnsupportedFormat, read(gpa, pixel_formats.RGBA8U, "ÿØÿà", .{}));
}

test "files from another writer match its own decode" {
    const resources = @import("testing.zig");
    // Made with Pillow from `ziggy.rgba` shrunk to 37 by 29; CRC32s of Pillow's RGBA decode of each
    const files = [_]struct { []const u8, u32 }{
        .{ "ziggy_rgba.png", 0x32c629b0 },
        .{ "ziggy_rgb.png", 0xabb32cd3 },
        .{ "ziggy_gray.png", 0x4a22e8dd },
        .{ "ziggy_gray_alpha.png", 0xd357edbe },
        .{ "ziggy_palette.png", 0x3f76ee82 },
        .{ "ziggy_palette4.png", 0xc59aaa99 },
        .{ "ziggy_1bit.png", 0xeae73bb4 },
        .{ "ziggy_rgb.bmp", 0xabb32cd3 },
        // 32 bit with no masks: Pillow drops the alpha, but it's set, so it's kept as most readers do
        .{ "ziggy_rgba.bmp", 0x32c629b0 },
        .{ "ziggy_palette.bmp", 0xc59aaa99 },
        .{ "ziggy_1bit.bmp", 0xeae73bb4 },
        .{ "ziggy_rgb.tga", 0xabb32cd3 },
        .{ "ziggy_rgba_rle.tga", 0x32c629b0 },
        .{ "ziggy_gray_rle.tga", 0x4a22e8dd },
        .{ "ziggy_palette.tga", 0xc59aaa99 },
        .{ "ziggy_rgba_top.tga", 0x32c629b0 },
    };
    for (files) |file| {
        var path: [64]u8 = undefined;
        const bytes = try resources.readResource(try std.fmt.bufPrint(&path, "files/{s}", .{file[0]}));
        defer std.testing.allocator.free(bytes);
        const image = try read(std.testing.allocator, pixel_formats.RGBA8U, bytes, .{});
        defer image.deinit();
        std.testing.expectEqual(file[1], std.hash.Crc32.hash(image.asBuffer())) catch |err| {
            std.debug.print("{s}\n", .{file[0]});
            return err;
        };
    }
}

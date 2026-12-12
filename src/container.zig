//! Texture files. `readTexture` reads any whole, and `read` and `write` handle single images.

const std = @import("std");
const RawImageData = @import("core/raw_image_data.zig").RawImageData;
const pixel_formats = @import("pixel_formats.zig");
const surface = @import("surface.zig");
const tex = @import("core/texture.zig");

pub const dds = @import("container/dds.zig");
pub const exr = @import("container/exr.zig");
pub const png = @import("container/png.zig");
pub const jpeg = @import("container/jpeg.zig");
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

/// What every file format's reading and writing can fail with.
pub const Error = error{
    OutOfMemory,
    /// Not a file of its kind, or one that's cut short or doesn't add up
    InvalidImage,
    /// Bigger than `ReadOptions` allows
    TooBig,
    /// Not handled here, like GIF, lossless JPEG, tiled EXR, Basis Universal, or a format the file can't hold
    UnsupportedFormat,
};

pub const ReadOptions = struct {
    /// Wider, taller or deeper files are refused before decoding, so a bad one can't ask for gigabytes
    max_side: u32 = 16384,
    /// DDS and KTX2 holding more than this are refused too, as layers and faces add up past `max_side`
    max_bytes: u64 = 1 << 32,
};

/// Refuses a shape from a header that's bigger than `options` allow, then one that doesn't add up.
pub fn checkShape(shape: tex.Shape, options: ReadOptions) Error!void {
    if (@max(shape.width, shape.height, shape.depth) > options.max_side) return error.TooBig;
    if (shape.levels > tex.max_levels) return error.InvalidImage;
    if (shape.byteCount() > options.max_bytes) return error.TooBig;
    shape.check() catch return error.InvalidImage;
}

/// The file formats texzel reads. All but JPEG are written too.
pub const Kind = enum { dds, ktx2, exr, png, jpeg, bmp, tga };

/// What `bytes` look like, or null.
pub fn kindOf(bytes: []const u8) ?Kind {
    if (std.mem.startsWith(u8, bytes, dds.magic)) return .dds;
    if (std.mem.startsWith(u8, bytes, &ktx2.identifier)) return .ktx2;
    if (std.mem.startsWith(u8, bytes, &exr.magic)) return .exr;
    if (std.mem.startsWith(u8, bytes, &png.magic)) return .png;
    if (std.mem.startsWith(u8, bytes, &jpeg.magic)) return .jpeg;
    if (bmp.looksLike(bytes)) return .bmp;
    // TGA has no magic, so it's last: GIF never looks like it
    if (tga.looksLike(bytes)) return .tga;
    return null;
}

/// Any file texzel reads, whole. A DDS points into `bytes`. Call `deinit` on it.
/// Images are one level of `r8g8b8a8_srgb`, or `r32g32b32a32_sfloat` for EXR.
pub fn readTexture(allocator: std.mem.Allocator, bytes: []const u8, options: ReadOptions) Error!tex.Texture {
    const kind = kindOf(bytes) orelse return error.UnsupportedFormat;
    switch (kind) {
        .dds => return dds.parse(bytes, options),
        .ktx2 => return ktx2.parse(allocator, bytes, options),
        .exr => return imageTexture(allocator, .r32g32b32a32_sfloat, try exr.decode(allocator, pixel_formats.RGBA32F, bytes, options)),
        .png, .jpeg, .bmp, .tga => return imageTexture(allocator, .r8g8b8a8_srgb, try readImage(allocator, kind, pixel_formats.RGBA8U, bytes, options)),
    }
}

/// `image` as a texture of its own bytes, which are `format`. Frees the image.
fn imageTexture(allocator: std.mem.Allocator, format: @import("core/format.zig").Format, image: anytype) Error!tex.Texture {
    defer image.deinit();
    var t = tex.Texture.alloc(allocator, .{ .format = format, .width = image.dimensions.width, .height = image.dimensions.height }, .level_major) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.InvalidImage,
    };
    @memcpy(t.surfaceMut(0, 0) catch unreachable, image.asBuffer());
    return t;
}

/// Any file texzel reads as `PixelFormat`: the first surface of a DDS or KTX2. Call `deinit` on it.
pub fn read(allocator: std.mem.Allocator, comptime PixelFormat: type, bytes: []const u8, options: ReadOptions) Error!*RawImageData(PixelFormat) {
    const kind = kindOf(bytes) orelse return error.UnsupportedFormat;
    return readImage(allocator, kind, PixelFormat, bytes, options);
}

fn readImage(allocator: std.mem.Allocator, kind: Kind, comptime PixelFormat: type, bytes: []const u8, options: ReadOptions) Error!*RawImageData(PixelFormat) {
    const rgba = switch (kind) {
        .dds, .ktx2 => {
            var t = try readTexture(allocator, bytes, options);
            defer t.deinit();
            return surface.decodeSurface(allocator, PixelFormat, t.shape.format, t.shape.dimensions(), t.surface(0, 0) catch unreachable, .{}) catch |err| switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.UnsupportedFormat => error.UnsupportedFormat,
                else => error.InvalidImage,
            };
        },
        .exr => return exr.decode(allocator, PixelFormat, bytes, options),
        .png => return png.decode(allocator, PixelFormat, bytes, options),
        .jpeg => try jpeg.decode(allocator, bytes, options),
        .bmp => try bmp.decode(allocator, bytes, options),
        .tga => try tga.decode(allocator, bytes, options),
    };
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

pub const TextureWriteOptions = struct {
    dds: dds.WriteOptions = .{},
    ktx2: ktx2.WriteOptions = .{},
    tga: tga.WriteOptions = .{},
    /// EXR as 32 bit floats instead of halves. Alpha's written unless it's all 1.
    exr_float: bool = false,
    /// PNG, BMP, TGA and EXR hold one surface: this item, level, and slice of a volume
    item: usize = 0,
    level: u32 = 0,
    slice: u32 = 0,
};

pub const TextureWriteError = Error || tex.Error;

/// `texture` as a file of `kind`. Images take one surface, its colour moved to what the file holds:
/// linear light for EXR, sRGB for the rest. JPEG is `error.UnsupportedFormat`. Free it with `allocator`.
pub fn writeTexture(allocator: std.mem.Allocator, texture: tex.Texture, kind: Kind, options: TextureWriteOptions) TextureWriteError![]u8 {
    switch (kind) {
        .jpeg => return error.UnsupportedFormat,
        .dds, .ktx2 => {
            var out: std.Io.Writer.Allocating = .init(allocator);
            defer out.deinit();
            const written = if (kind == .dds) dds.write(&out.writer, texture, options.dds) else ktx2.write(allocator, &out.writer, texture, options.ktx2);
            written catch |err| return switch (err) {
                error.WriteFailed => error.OutOfMemory,
                else => |e| e,
            };
            return out.toOwnedSlice();
        },
        .png, .bmp, .tga, .exr => {
            const s = texture.shape;
            if (options.level >= s.levels or options.item >= s.items()) return error.OutOfRange;
            const dims = s.levelDimensions(options.level);
            if (options.slice >= dims.depth) return error.OutOfRange;
            const volume = surface.decodeSurface(allocator, pixel_formats.RGBA32F, s.format, dims, try texture.surface(options.item, options.level), .{}) catch |err| return switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                error.UnsupportedFormat => error.UnsupportedFormat,
                else => error.InvalidImage,
            };
            defer volume.deinit();
            const n = dims.slice().size();
            const image: RawImageData(pixel_formats.RGBA32F) = .{ .allocator = allocator, .dimensions = dims.slice(), .data = volume.data[options.slice * n ..][0..n] };
            const convert_ = @import("convert.zig");
            convert_.retransfer(image.data, .of(s.format), if (kind == .exr) .linear else .srgb);
            return switch (kind) {
                .png => write(allocator, .png, pixel_formats.RGBA32F, &image, .{}),
                .bmp => write(allocator, .bmp, pixel_formats.RGBA32F, &image, .{}),
                .tga => write(allocator, .tga, pixel_formats.RGBA32F, &image, options.tga),
                .exr => write(allocator, .exr, pixel_formats.RGBA32F, &image, .{ .alpha = hasAlpha(image.data), .float = options.exr_float }),
                else => unreachable,
            };
        },
    }
}

fn hasAlpha(pixels: []const pixel_formats.RGBA32F) bool {
    for (pixels) |p| if (p.a != 1) return true;
    return false;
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
    try testing.expectError(error.UnsupportedFormat, read(gpa, pixel_formats.RGBA8U, "GIF89a", .{}));
}

test "files from another writer match its own decode" {
    const resources = @import("testing.zig");
    // Made with Pillow from `ziggy.rgba` shrunk to 37 by 29, with CRC32s of Pillow's RGBA decode of each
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
        .{ "ziggy_444.jpg", 0x9aa78602 },
        .{ "ziggy_422.jpg", 0x4cf992c4 },
        .{ "ziggy_420.jpg", 0x66e99f2c },
        .{ "ziggy_gray.jpg", 0xdf933e75 },
        .{ "ziggy_progressive.jpg", 0x66e99f2c },
        .{ "ziggy_restart.jpg", 0x66e99f2c },
        .{ "ziggy_rgb.jpg", 0x3e025df4 },
        .{ "ziggy_cmyk.jpg", 0x74b12e07 },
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

test "a texture goes from DDS to KTX2 and back unchanged" {
    const gpa = std.testing.allocator;
    const core = @import("core.zig");
    const shape: core.Shape = .{ .format = .bc7_srgb, .width = 8, .height = 8, .levels = 4, .layers = 1, .cube = true, .alpha = .premultiplied };
    const bytes = try gpa.alloc(u8, shape.dataSize());
    defer gpa.free(bytes);
    for (bytes, 0..) |*b, i| b.* = @truncate(i * 3);

    var first: std.Io.Writer.Allocating = .init(gpa);
    defer first.deinit();
    try dds.write(&first.writer, try core.Texture.view(shape, .item_major, bytes), .{});
    const from_dds = try dds.parse(first.written(), .{});

    var middle: std.Io.Writer.Allocating = .init(gpa);
    defer middle.deinit();
    try ktx2.write(gpa, &middle.writer, from_dds, .{ .supercompression = .zlib });
    var from_ktx2 = try ktx2.parse(gpa, middle.written(), .{});
    defer from_ktx2.deinit();
    try std.testing.expectEqualDeep(shape, from_ktx2.shape);

    var last: std.Io.Writer.Allocating = .init(gpa);
    defer last.deinit();
    try dds.write(&last.writer, from_ktx2, .{});
    try std.testing.expectEqualSlices(u8, first.written(), last.written());
}

test "any file reads as a texture, and textures past the limits are refused" {
    const gpa = std.testing.allocator;
    const core = @import("core.zig");
    var rgba = [_]pixel_formats.RGBA8U{ .{ .r = 1 }, .{ .g = 2 } };
    const image: RawImageData(pixel_formats.RGBA8U) = .{ .allocator = gpa, .dimensions = .{ .width = 2, .height = 1 }, .data = &rgba };
    const file = try write(gpa, .png, pixel_formats.RGBA8U, &image, .{});
    defer gpa.free(file);
    var from_png = try readTexture(gpa, file, .{});
    defer from_png.deinit();
    try std.testing.expectEqual(core.Format.r8g8b8a8_srgb, from_png.shape.format);
    try std.testing.expectEqualSlices(u8, std.mem.sliceAsBytes(&rgba), try from_png.surface(0, 0));

    // A 4096 x 4096 RGBA float array of 64, written zlib compressed so it's small
    const shape: core.Shape = .{ .format = .r32g32b32a32_sfloat, .width = 4096, .height = 4096, .layers = 64 };
    var levels: std.Io.Writer.Allocating = .init(gpa);
    defer levels.deinit();
    try ktx2.write(gpa, &levels.writer, try core.Texture.view(.{ .format = .r8_unorm, .width = 1 }, .level_major, &.{0}), .{ .supercompression = .zlib });
    // Claims the big shape, so it's refused before anything that size is made
    const bytes = levels.written();
    std.mem.writeInt(u32, bytes[12..16], 109, .little);
    std.mem.writeInt(u32, bytes[20..24], shape.width, .little);
    std.mem.writeInt(u32, bytes[24..28], shape.height, .little);
    std.mem.writeInt(u32, bytes[32..36], shape.layers, .little);
    try std.testing.expectError(error.TooBig, readTexture(gpa, bytes, .{}));
    try std.testing.expectError(error.TooBig, readTexture(gpa, file, .{ .max_side = 1 }));

    // A DDS's first surface reads as an image
    var dds_file: std.Io.Writer.Allocating = .init(gpa);
    defer dds_file.deinit();
    try dds.write(&dds_file.writer, from_png, .{});
    const first = try read(gpa, pixel_formats.RGBA8U, dds_file.written(), .{});
    defer first.deinit();
    try std.testing.expectEqualSlices(pixel_formats.RGBA8U, &rgba, first.data);
}

test "any texture writes as any file, images taking one surface" {
    const gpa = std.testing.allocator;
    const core = @import("core.zig");
    // A 2 level cube, each face its own grey
    var cube = try core.Texture.alloc(gpa, .{ .format = .r8g8b8a8_unorm, .width = 2, .height = 2, .levels = 2, .cube = true }, .item_major);
    defer cube.deinit();
    for (0..6) |face| for (0..2) |level| @memset(try cube.surfaceMut(face, @intCast(level)), @intCast(face * 40));

    inline for (.{ Kind.dds, Kind.ktx2 }) |kind| {
        const file = try writeTexture(gpa, cube, kind, .{});
        defer gpa.free(file);
        var back = try readTexture(gpa, file, .{});
        defer back.deinit();
        try std.testing.expectEqualDeep(cube.shape, back.shape);
    }
    const png_file = try writeTexture(gpa, cube, .png, .{ .item = 3, .level = 1 });
    defer gpa.free(png_file);
    const face = try read(gpa, pixel_formats.RGBA8U, png_file, .{});
    defer face.deinit();
    try std.testing.expectEqual(1, face.dimensions.width);
    try std.testing.expectEqual(120, face.data[0].r);
    try std.testing.expectError(error.OutOfRange, writeTexture(gpa, cube, .png, .{ .level = 2 }));
}

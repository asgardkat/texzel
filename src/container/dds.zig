//! DDS files: mips, arrays, cubes and volumes, with DX10 or legacy headers.

const std = @import("std");
const container = @import("../container.zig");
const Error = container.Error;

const Format = @import("../core/format.zig").Format;
const tex = @import("../core/texture.zig");
const Shape = tex.Shape;
const Texture = tex.Texture;

pub const magic = "DDS ";
const header_size = 124;
const header_dx10_size = 20;

const flags = struct {
    const caps = 0x1;
    const height = 0x2;
    const width = 0x4;
    const pitch = 0x8;
    const pixel_format = 0x1000;
    const mip_map_count = 0x20000;
    const linear_size = 0x80000;
    const depth = 0x800000;
};

const pf_flags = struct {
    const alpha_pixels = 0x1;
    const alpha = 0x2;
    const four_cc = 0x4;
    const rgb = 0x40;
    const luminance = 0x20000;
    const bump_dudv = 0x80000;
};

const caps = struct {
    const complex = 0x8;
    const texture = 0x1000;
    const mip_map = 0x400000;
};

const caps2 = struct {
    const cube_map = 0x200;
    const all_faces = 0xFC00;
    const volume = 0x200000;
};

const misc_texture_cube = 0x4;

const PixelFormat = extern struct {
    size: u32,
    flags: u32,
    four_cc: u32,
    rgb_bit_count: u32,
    r_mask: u32,
    g_mask: u32,
    b_mask: u32,
    a_mask: u32,
};

const Header = extern struct {
    size: u32,
    flags: u32,
    height: u32,
    width: u32,
    pitch_or_linear_size: u32,
    depth: u32,
    mip_map_count: u32,
    reserved1: [11]u32,
    pixel_format: PixelFormat,
    caps: u32,
    caps2: u32,
    caps3: u32,
    caps4: u32,
    reserved2: u32,
};

const HeaderDx10 = extern struct {
    format: u32,
    /// 2, 3 or 4 for 1D, 2D or 3D
    resource_dimension: u32,
    misc_flag: u32,
    array_size: u32,
    /// The alpha mode in its low three bits
    misc_flags2: u32,
};

comptime {
    std.debug.assert(@sizeOf(Header) == header_size);
    std.debug.assert(@sizeOf(HeaderDx10) == header_dx10_size);
}

fn fourCC(comptime code: *const [4]u8) u32 {
    return std.mem.readInt(u32, code, .little);
}

/// Reads its header. The texture is item major and points into `bytes`.
pub fn parse(bytes: []const u8, options: container.ReadOptions) Error!Texture {
    if (bytes.len < magic.len + header_size or !std.mem.eql(u8, bytes[0..magic.len], magic)) return error.InvalidImage;
    const header = readStruct(Header, bytes[magic.len..]);
    if (header.size != header_size or header.pixel_format.size != @sizeOf(PixelFormat)) return error.InvalidImage;
    var at: usize = magic.len + header_size;

    var s: Shape = .{
        .format = undefined,
        .width = header.width,
        .height = header.height,
        .levels = if (header.flags & flags.mip_map_count != 0) @max(header.mip_map_count, 1) else 1,
    };
    const pf = header.pixel_format;
    if (pf.flags & pf_flags.four_cc != 0 and pf.four_cc == fourCC("DX10")) {
        if (bytes.len < at + header_dx10_size) return error.InvalidImage;
        const dx10 = readStruct(HeaderDx10, bytes[at..]);
        at += header_dx10_size;
        s.format = Format.fromDxgi(@fromBackingInt(dx10.format)) orelse return error.UnsupportedFormat;
        s.layers = dx10.array_size;
        s.alpha = @fromBackingInt(@as(u3, @truncate(dx10.misc_flags2)));
        switch (dx10.resource_dimension) {
            2 => {
                s.dimension = .texture1d;
                s.height = 1;
            },
            3 => s.cube = dx10.misc_flag & misc_texture_cube != 0,
            4 => {
                s.dimension = .texture3d;
                s.depth = header.depth;
            },
            else => return error.InvalidImage,
        }
    } else {
        s.format, const premultiplied = legacyFormat(pf) orelse return error.UnsupportedFormat;
        if (premultiplied) s.alpha = .premultiplied;
        if (header.caps2 & caps2.volume != 0) {
            s.dimension = .texture3d;
            s.depth = header.depth;
        } else if (header.caps2 & caps2.cube_map != 0) {
            // Cubes missing faces can't be laid out like the rest
            if (header.caps2 & caps2.all_faces != caps2.all_faces) return error.UnsupportedFormat;
            s.cube = true;
        }
    }
    if (s.dimension == .texture3d and s.layers != 1) return error.InvalidImage;
    try container.checkShape(s, options);
    return Texture.view(s, .item_major, bytes[at..]) catch error.InvalidImage;
}

fn readStruct(comptime T: type, bytes: []const u8) T {
    var out: T = undefined;
    @memcpy(std.mem.asBytes(&out), bytes[0..@sizeOf(T)]);
    if (@import("builtin").cpu.arch.endian() == .big) std.mem.byteSwapAllFields(T, &out);
    return out;
}

/// What a header without the DX10 part means, and whether its alpha's premultiplied (DXT2 and DXT4).
fn legacyFormat(pf: PixelFormat) ?struct { Format, bool } {
    if (pf.flags & pf_flags.four_cc != 0) {
        const f: Format = switch (pf.four_cc) {
            fourCC("DXT1") => .bc1_rgba_unorm,
            fourCC("DXT2") => return .{ .bc2_unorm, true },
            fourCC("DXT3") => .bc2_unorm,
            fourCC("DXT4") => return .{ .bc3_unorm, true },
            fourCC("DXT5") => .bc3_unorm,
            fourCC("ATI1"), fourCC("BC4U") => .bc4_unorm,
            fourCC("BC4S") => .bc4_snorm,
            fourCC("ATI2"), fourCC("BC5U") => .bc5_unorm,
            fourCC("BC5S") => .bc5_snorm,
            fourCC("RGBG") => .r8g8_b8g8_unorm,
            fourCC("GRGB") => .g8r8_g8b8_unorm,
            fourCC("YUY2") => .yuy2,
            // D3DFORMAT numbers
            36 => .r16g16b16a16_unorm,
            110 => .r16g16b16a16_snorm,
            111 => .r16_sfloat,
            112 => .r16g16_sfloat,
            113 => .r16g16b16a16_sfloat,
            114 => .r32_sfloat,
            115 => .r32g32_sfloat,
            116 => .r32g32b32a32_sfloat,
            else => return null,
        };
        return .{ f, false };
    }
    const masks = [4]u32{ pf.r_mask, pf.g_mask, pf.b_mask, pf.a_mask };
    for (known_masks) |k| {
        if (pf.flags & k.flag == 0 or pf.rgb_bit_count != k.bits) continue;
        // Without the alpha flag its mask doesn't count, so it's one without alpha
        var have = masks;
        if (pf.flags & (pf_flags.alpha_pixels | pf_flags.alpha) == 0) {
            if (k.masks[3] != 0) continue;
            have[3] = 0;
        }
        if (std.mem.eql(u32, &k.masks, &have)) return .{ k.format, false };
    }
    return null;
}

const Known = struct { flag: u32, bits: u32, masks: [4]u32, format: Format };

/// Legacy pixel formats by their masks. The first for a format is what `write` uses.
const known_masks = [_]Known{
    .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0xff, 0xff00, 0xff0000, 0xff000000 }, .format = .r8g8b8a8_unorm },
    .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0xff, 0xff00, 0xff0000, 0 }, .format = .r8g8b8a8_unorm },
    .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0xff0000, 0xff00, 0xff, 0xff000000 }, .format = .b8g8r8a8_unorm },
    .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0xff0000, 0xff00, 0xff, 0 }, .format = .b8g8r8x8_unorm },
    .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0x3ff, 0xffc00, 0x3ff00000, 0xc0000000 }, .format = .a2b10g10r10_unorm },
    // D3DX wrote 10:10:10:2 with red and blue swapped, so either is taken for it
    .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0x3ff00000, 0xffc00, 0x3ff, 0xc0000000 }, .format = .a2b10g10r10_unorm },
    .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0xffff, 0xffff0000, 0, 0 }, .format = .r16g16_unorm },
    .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0xffffffff, 0, 0, 0 }, .format = .r32_sfloat },
    .{ .flag = pf_flags.rgb, .bits = 24, .masks = .{ 0xff0000, 0xff00, 0xff, 0 }, .format = .b8g8r8_unorm },
    .{ .flag = pf_flags.rgb, .bits = 24, .masks = .{ 0xff, 0xff00, 0xff0000, 0 }, .format = .r8g8b8_unorm },
    .{ .flag = pf_flags.rgb, .bits = 16, .masks = .{ 0xf800, 0x7e0, 0x1f, 0 }, .format = .r5g6b5_unorm },
    .{ .flag = pf_flags.rgb, .bits = 16, .masks = .{ 0x7c00, 0x3e0, 0x1f, 0x8000 }, .format = .a1r5g5b5_unorm },
    .{ .flag = pf_flags.rgb, .bits = 16, .masks = .{ 0x7c00, 0x3e0, 0x1f, 0 }, .format = .a1r5g5b5_unorm },
    .{ .flag = pf_flags.rgb, .bits = 16, .masks = .{ 0xf00, 0xf0, 0xf, 0xf000 }, .format = .a4r4g4b4_unorm },
    .{ .flag = pf_flags.rgb, .bits = 16, .masks = .{ 0xf00, 0xf0, 0xf, 0 }, .format = .a4r4g4b4_unorm },
    .{ .flag = pf_flags.luminance, .bits = 8, .masks = .{ 0xff, 0, 0, 0 }, .format = .r8_unorm },
    .{ .flag = pf_flags.luminance, .bits = 16, .masks = .{ 0xffff, 0, 0, 0 }, .format = .r16_unorm },
    .{ .flag = pf_flags.luminance, .bits = 16, .masks = .{ 0xff, 0, 0, 0xff00 }, .format = .r8g8_unorm },
    .{ .flag = pf_flags.alpha, .bits = 8, .masks = .{ 0, 0, 0, 0xff }, .format = .a8_unorm },
    .{ .flag = pf_flags.bump_dudv, .bits = 16, .masks = .{ 0xff, 0xff00, 0, 0 }, .format = .r8g8_snorm },
    .{ .flag = pf_flags.bump_dudv, .bits = 32, .masks = .{ 0xff, 0xff00, 0xff0000, 0xff000000 }, .format = .r8g8b8a8_snorm },
    .{ .flag = pf_flags.bump_dudv, .bits = 32, .masks = .{ 0xffff, 0xffff0000, 0, 0 }, .format = .r16g16_snorm },
};

pub const WriteOptions = struct {
    /// Legacy headers where the texture fits one, as older tools only read those
    header: enum { auto, dx10 } = .auto,
};

pub const WriteError = Error || std.Io.Writer.Error;

/// Writes `texture` as a DDS file, in either order.
pub fn write(writer: *std.Io.Writer, texture: Texture, options: WriteOptions) WriteError!void {
    const s = texture.shape;
    // DDS has no arrays of volumes
    if (s.dimension == .texture3d and s.layers != 1) return error.UnsupportedFormat;
    const legacy = if (options.header == .auto) legacyPixelFormat(s) else null;
    const dxgi = s.format.toDxgi();
    if (legacy == null and dxgi == null) return error.UnsupportedFormat;

    const top = s.format.pitch(s.levelDimensions(0));
    var header: Header = .{
        .size = header_size,
        .flags = flags.caps | flags.height | flags.width | flags.pixel_format,
        .height = s.height,
        .width = s.width,
        .pitch_or_linear_size = 0,
        .depth = if (s.dimension == .texture3d) s.depth else 0,
        .mip_map_count = if (s.levels > 1) s.levels else 0,
        .reserved1 = @splat(0),
        .pixel_format = legacy orelse .{ .size = @sizeOf(PixelFormat), .flags = pf_flags.four_cc, .four_cc = fourCC("DX10"), .rgb_bit_count = 0, .r_mask = 0, .g_mask = 0, .b_mask = 0, .a_mask = 0 },
        .caps = caps.texture,
        .caps2 = 0,
        .caps3 = 0,
        .caps4 = 0,
        .reserved2 = 0,
    };
    if (s.format.isCompressed()) {
        header.flags |= flags.linear_size;
        header.pitch_or_linear_size = std.math.cast(u32, top.row * top.rows) orelse 0;
    } else {
        header.flags |= flags.pitch;
        header.pitch_or_linear_size = std.math.cast(u32, top.row) orelse 0;
    }
    if (s.levels > 1) {
        header.flags |= flags.mip_map_count;
        header.caps |= caps.complex | caps.mip_map;
    }
    if (s.cube) {
        header.caps |= caps.complex;
        header.caps2 |= caps2.cube_map | caps2.all_faces;
    }
    if (s.dimension == .texture3d) {
        header.flags |= flags.depth;
        header.caps |= caps.complex;
        header.caps2 |= caps2.volume;
    }

    try writer.writeAll(magic);
    try writeStruct(writer, Header, header);
    if (legacy == null) {
        try writeStruct(writer, HeaderDx10, .{
            .format = @backingInt(dxgi.?),
            .resource_dimension = switch (s.dimension) {
                .texture1d => 2,
                .texture2d => 3,
                .texture3d => 4,
            },
            .misc_flag = if (s.cube) misc_texture_cube else 0,
            .array_size = s.layers,
            .misc_flags2 = @backingInt(s.alpha),
        });
    }
    // Every level of each item, item after item
    for (0..s.items()) |item| for (0..s.levels) |level| {
        try writer.writeAll(texture.surface(item, @intCast(level)) catch unreachable);
    };
}

fn writeStruct(writer: *std.Io.Writer, comptime T: type, value: T) !void {
    var v = value;
    if (@import("builtin").cpu.arch.endian() == .big) std.mem.byteSwapAllFields(T, &v);
    try writer.writeAll(std.mem.asBytes(&v));
}

/// The legacy pixel format for `s`, or null if only the DX10 header can say it all.
fn legacyPixelFormat(s: Shape) ?PixelFormat {
    // Arrays, 1D, sRGB and most alpha modes need the DX10 header
    if (s.layers != 1 or s.dimension == .texture1d) return null;
    const premultiplied = s.alpha == .premultiplied;
    if (s.alpha != .unknown and !premultiplied) return null;
    const cc = struct {
        fn of(code: u32) PixelFormat {
            return .{ .size = @sizeOf(PixelFormat), .flags = pf_flags.four_cc, .four_cc = code, .rgb_bit_count = 0, .r_mask = 0, .g_mask = 0, .b_mask = 0, .a_mask = 0 };
        }
    };
    if (premultiplied) return switch (s.format) {
        .bc2_unorm => cc.of(fourCC("DXT2")),
        .bc3_unorm => cc.of(fourCC("DXT4")),
        else => null,
    };
    return switch (s.format) {
        .bc1_rgba_unorm, .bc1_rgb_unorm => cc.of(fourCC("DXT1")),
        .bc2_unorm => cc.of(fourCC("DXT3")),
        .bc3_unorm => cc.of(fourCC("DXT5")),
        .bc4_unorm => cc.of(fourCC("ATI1")),
        .bc4_snorm => cc.of(fourCC("BC4S")),
        .bc5_unorm => cc.of(fourCC("ATI2")),
        .bc5_snorm => cc.of(fourCC("BC5S")),
        .r16g16b16a16_unorm => cc.of(36),
        .r16g16b16a16_sfloat => cc.of(113),
        .r32g32b32a32_sfloat => cc.of(116),
        .r16_sfloat => cc.of(111),
        .r16g16_sfloat => cc.of(112),
        .r32_sfloat => cc.of(114),
        .r32g32_sfloat => cc.of(115),
        // Bump maps and 10:10:10:2 aren't written legacy, as readers disagree on them
        .r8g8b8a8_unorm, .b8g8r8a8_unorm, .b8g8r8x8_unorm, .b8g8r8_unorm, .r8g8b8_unorm, .r5g6b5_unorm, .a1r5g5b5_unorm, .a4r4g4b4_unorm, .r8_unorm, .r16_unorm, .a8_unorm => for (known_masks) |k| {
            if (k.format != s.format) continue;
            const has_alpha = k.masks[3] != 0;
            const flag = if (k.flag == pf_flags.rgb and has_alpha) k.flag | pf_flags.alpha_pixels else k.flag;
            break .{ .size = @sizeOf(PixelFormat), .flags = flag, .four_cc = 0, .rgb_bit_count = k.bits, .r_mask = k.masks[0], .g_mask = k.masks[1], .b_mask = k.masks[2], .a_mask = k.masks[3] };
        } else null,
        else => null,
    };
}

const testing = std.testing;

/// Writes `s` with each byte of its data set to its index, and parses it back.
fn roundTrip(s: Shape, options: WriteOptions, file: *std.Io.Writer.Allocating) !Texture {
    const data = try testing.allocator.alloc(u8, s.dataSize());
    defer testing.allocator.free(data);
    for (data, 0..) |*b, i| b.* = @truncate(i);
    try write(&file.writer, try Texture.view(s, .item_major, data), options);
    const t = try parse(file.written(), .{});
    try testing.expectEqualSlices(u8, data, t.data);
    try testing.expectEqualDeep(s, t.shape);
    return t;
}

test "a BC1 texture with mips writes a legacy header, and its mips are found again" {
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    const s: Shape = .{ .format = .bc1_rgba_unorm, .width = 10, .height = 6, .levels = 4 };
    const t = try roundTrip(s, .{}, &file);
    try testing.expectEqual(4 + 124, file.written().len - t.data.len);
    // 3x2 blocks, then 2x1, then 1x1 twice
    try testing.expectEqual(48 + 16 + 8 + 8, t.data.len);
    try testing.expectEqual(16, (try t.surface(0, 1)).len);
    try testing.expectEqual(48, (try t.surface(0, 1))[0]);
    try testing.expectError(error.OutOfRange, t.surface(0, 4));
}

test "sRGB, arrays and alpha modes need the DX10 header" {
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    const s: Shape = .{ .format = .bc7_srgb, .width = 8, .height = 8, .layers = 3, .alpha = .straight };
    const t = try roundTrip(s, .{}, &file);
    try testing.expectEqual(4 + 124 + 20, file.written().len - t.data.len);
    try testing.expectEqual(64, (try t.surface(2, 0)).len);
    try testing.expectEqual(128, (try t.surface(2, 0))[0]);
}

test "cubes and volumes lay out their faces and slices" {
    {
        var file: std.Io.Writer.Allocating = .init(testing.allocator);
        defer file.deinit();
        const s: Shape = .{ .format = .r8g8b8a8_unorm, .width = 4, .height = 4, .levels = 3, .cube = true };
        const t = try roundTrip(s, .{}, &file);
        // Each face is 64 + 16 + 4 bytes
        try testing.expectEqual(84 * 6, t.data.len);
        try testing.expectEqual(@as(u8, @truncate(84 * 5 + 64)), (try t.surface(5, 1))[0]);
    }
    {
        var file: std.Io.Writer.Allocating = .init(testing.allocator);
        defer file.deinit();
        const s: Shape = .{ .format = .r16g16b16a16_sfloat, .width = 4, .height = 2, .depth = 4, .levels = 2, .dimension = .texture3d };
        const t = try roundTrip(s, .{ .header = .dx10 }, &file);
        // 4x2x4 texels then 2x1x2, 8 bytes each
        try testing.expectEqual(32 * 8 + 4 * 8, t.data.len);
        try testing.expectEqual(32, (try t.surface(0, 1)).len);
    }
}

test "level major textures are written item by item" {
    const s: Shape = .{ .format = .r8_unorm, .width = 2, .height = 1, .levels = 2, .layers = 2 };
    // Level 0 of both layers, then level 1 of both
    const by_level = [_]u8{ 0, 1, 10, 11, 2, 12 };
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    try write(&file.writer, try Texture.view(s, .level_major, &by_level), .{});
    try testing.expectEqualSlices(u8, &.{ 0, 1, 2, 10, 11, 12 }, (try parse(file.written(), .{})).data);
}

test "legacy headers read what older tools wrote" {
    var bytes: [4 + 124 + 16]u8 = @splat(0);
    @memcpy(bytes[0..4], magic);
    var h: Header = std.mem.zeroes(Header);
    h.size = header_size;
    h.flags = flags.caps | flags.height | flags.width | flags.pixel_format;
    h.width = 2;
    h.height = 2;
    h.caps = caps.texture;
    // A8R8G8B8, which is BGRA in memory
    h.pixel_format = .{ .size = 32, .flags = pf_flags.rgb | pf_flags.alpha_pixels, .four_cc = 0, .rgb_bit_count = 32, .r_mask = 0xff0000, .g_mask = 0xff00, .b_mask = 0xff, .a_mask = 0xff000000 };
    @memcpy(bytes[4..][0..124], std.mem.asBytes(&h));
    try testing.expectEqual(Format.b8g8r8a8_unorm, (try parse(&bytes, .{})).shape.format);

    // Without the alpha flag its mask is ignored
    h.pixel_format.flags = pf_flags.rgb;
    h.pixel_format.a_mask = 0;
    @memcpy(bytes[4..][0..124], std.mem.asBytes(&h));
    try testing.expectEqual(Format.b8g8r8x8_unorm, (try parse(&bytes, .{})).shape.format);

    // DXT2 is BC2 with premultiplied alpha, and 2x2 is one block
    h.pixel_format = .{ .size = 32, .flags = pf_flags.four_cc, .four_cc = fourCC("DXT2"), .rgb_bit_count = 0, .r_mask = 0, .g_mask = 0, .b_mask = 0, .a_mask = 0 };
    @memcpy(bytes[4..][0..124], std.mem.asBytes(&h));
    const t = try parse(&bytes, .{});
    try testing.expectEqual(Format.bc2_unorm, t.shape.format);
    try testing.expectEqual(tex.AlphaMode.premultiplied, t.shape.alpha);

    // 24 bit RGB, which DXGI has nothing for
    h.pixel_format = .{ .size = 32, .flags = pf_flags.rgb, .four_cc = 0, .rgb_bit_count = 24, .r_mask = 0xff0000, .g_mask = 0xff00, .b_mask = 0xff, .a_mask = 0 };
    @memcpy(bytes[4..][0..124], std.mem.asBytes(&h));
    try testing.expectEqual(Format.b8g8r8_unorm, (try parse(&bytes, .{})).shape.format);

    h.pixel_format.rgb_bit_count = 12;
    @memcpy(bytes[4..][0..124], std.mem.asBytes(&h));
    try testing.expectError(error.UnsupportedFormat, parse(&bytes, .{}));
}

test "legacy formats write the masks they're read by" {
    inline for (.{ Format.b8g8r8_unorm, Format.a1r5g5b5_unorm, Format.r8_unorm, Format.r8g8b8a8_unorm, Format.a8_unorm }) |f| {
        var file: std.Io.Writer.Allocating = .init(testing.allocator);
        defer file.deinit();
        const t = try roundTrip(.{ .format = f, .width = 2, .height = 2 }, .{}, &file);
        try testing.expectEqual(4 + 124, file.written().len - t.data.len);
    }
    // A format DXGI hasn't, that the legacy header can't say either
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    const block: [8]u8 = @splat(0);
    try testing.expectError(error.UnsupportedFormat, write(&file.writer, try Texture.view(.{ .format = .etc2_r8g8b8_unorm, .width = 4, .height = 4 }, .item_major, &block), .{}));
}

test "files that aren't whole or aren't DDS are refused" {
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    _ = try roundTrip(.{ .format = .bc3_unorm, .width = 8, .height = 8 }, .{}, &file);
    const bytes = file.written();
    try testing.expectError(error.InvalidImage, parse(bytes[0 .. bytes.len - 1], .{}));
    try testing.expectError(error.InvalidImage, parse(bytes[0..100], .{}));
    var wrong = try testing.allocator.dupe(u8, bytes);
    defer testing.allocator.free(wrong);
    wrong[0] = 'X';
    try testing.expectError(error.InvalidImage, parse(wrong, .{}));
}

test "a decoded DDS matches decoding the raw blocks" {
    const texzel = @import("../texzel.zig");
    const read = @import("../testing.zig").readResource;
    const blocks = try read("ziggy.bc7");
    defer testing.allocator.free(blocks);
    const s: Shape = .{ .format = .bc7_unorm, .width = 512, .height = 512 };

    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    try write(&file.writer, try Texture.view(s, .item_major, blocks), .{});
    const t = try parse(file.written(), .{});
    const image = try texzel.decodeSurface(testing.allocator, texzel.pixel_formats.RGBA8U, t.shape.format, t.shape.levelDimensions(0), try t.surface(0, 0), .{});
    defer image.deinit();
    const direct = try texzel.decode(testing.allocator, .bc7, texzel.pixel_formats.RGBA8U, s.levelDimensions(0), blocks, .{});
    defer direct.deinit();
    try testing.expectEqualSlices(u8, direct.asBuffer(), image.asBuffer());
}

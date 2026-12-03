//! DDS headers, where each mip and slice is, and `decodeSurface` for any DXGI surface.

const std = @import("std");

const Codecs = @import("../codecs.zig").Codecs;
const Dimensions = @import("../core/Dimensions.zig");
const RawImageData = @import("../core/raw_image_data.zig").RawImageData;
const block_helpers = @import("../block/helpers.zig");
const conversion = @import("../core/conversion.zig");
const texels = @import("../pixel_formats.zig");

pub const Error = error{
    /// Not a DDS file, or its header doesn't make sense
    InvalidHeader,
    /// A format DDS can hold that this can't size, like a planar video format
    UnsupportedFormat,
    /// The data is shorter than the header says
    TruncatedData,
};

/// `DXGI_FORMAT`. Unnamed values are kept, so a file with one still parses, but can't be sized.
pub const Format = enum(u32) {
    unknown = 0,
    r32g32b32a32_typeless = 1,
    r32g32b32a32_float = 2,
    r32g32b32a32_uint = 3,
    r32g32b32a32_sint = 4,
    r32g32b32_typeless = 5,
    r32g32b32_float = 6,
    r32g32b32_uint = 7,
    r32g32b32_sint = 8,
    r16g16b16a16_typeless = 9,
    r16g16b16a16_float = 10,
    r16g16b16a16_unorm = 11,
    r16g16b16a16_uint = 12,
    r16g16b16a16_snorm = 13,
    r16g16b16a16_sint = 14,
    r32g32_typeless = 15,
    r32g32_float = 16,
    r32g32_uint = 17,
    r32g32_sint = 18,
    r32g8x24_typeless = 19,
    d32_float_s8x24_uint = 20,
    r32_float_x8x24_typeless = 21,
    x32_typeless_g8x24_uint = 22,
    r10g10b10a2_typeless = 23,
    r10g10b10a2_unorm = 24,
    r10g10b10a2_uint = 25,
    r11g11b10_float = 26,
    r8g8b8a8_typeless = 27,
    r8g8b8a8_unorm = 28,
    r8g8b8a8_unorm_srgb = 29,
    r8g8b8a8_uint = 30,
    r8g8b8a8_snorm = 31,
    r8g8b8a8_sint = 32,
    r16g16_typeless = 33,
    r16g16_float = 34,
    r16g16_unorm = 35,
    r16g16_uint = 36,
    r16g16_snorm = 37,
    r16g16_sint = 38,
    r32_typeless = 39,
    d32_float = 40,
    r32_float = 41,
    r32_uint = 42,
    r32_sint = 43,
    r24g8_typeless = 44,
    d24_unorm_s8_uint = 45,
    r24_unorm_x8_typeless = 46,
    x24_typeless_g8_uint = 47,
    r8g8_typeless = 48,
    r8g8_unorm = 49,
    r8g8_uint = 50,
    r8g8_snorm = 51,
    r8g8_sint = 52,
    r16_typeless = 53,
    r16_float = 54,
    d16_unorm = 55,
    r16_unorm = 56,
    r16_uint = 57,
    r16_snorm = 58,
    r16_sint = 59,
    r8_typeless = 60,
    r8_unorm = 61,
    r8_uint = 62,
    r8_snorm = 63,
    r8_sint = 64,
    a8_unorm = 65,
    r1_unorm = 66,
    r9g9b9e5_sharedexp = 67,
    r8g8_b8g8_unorm = 68,
    g8r8_g8b8_unorm = 69,
    bc1_typeless = 70,
    bc1_unorm = 71,
    bc1_unorm_srgb = 72,
    bc2_typeless = 73,
    bc2_unorm = 74,
    bc2_unorm_srgb = 75,
    bc3_typeless = 76,
    bc3_unorm = 77,
    bc3_unorm_srgb = 78,
    bc4_typeless = 79,
    bc4_unorm = 80,
    bc4_snorm = 81,
    bc5_typeless = 82,
    bc5_unorm = 83,
    bc5_snorm = 84,
    b5g6r5_unorm = 85,
    b5g5r5a1_unorm = 86,
    b8g8r8a8_unorm = 87,
    b8g8r8x8_unorm = 88,
    r10g10b10_xr_bias_a2_unorm = 89,
    b8g8r8a8_typeless = 90,
    b8g8r8a8_unorm_srgb = 91,
    b8g8r8x8_typeless = 92,
    b8g8r8x8_unorm_srgb = 93,
    bc6h_typeless = 94,
    bc6h_uf16 = 95,
    bc6h_sf16 = 96,
    bc7_typeless = 97,
    bc7_unorm = 98,
    bc7_unorm_srgb = 99,
    ayuv = 100,
    y410 = 101,
    y416 = 102,
    nv12 = 103,
    p010 = 104,
    p016 = 105,
    @"420_opaque" = 106,
    yuy2 = 107,
    y210 = 108,
    y216 = 109,
    nv11 = 110,
    ai44 = 111,
    ia44 = 112,
    p8 = 113,
    a8p8 = 114,
    b4g4r4a4_unorm = 115,
    _,

    /// How a format's texels are laid out in memory, for sizing.
    pub const Layout = union(enum) {
        /// Whole bytes per texel
        texels: u8,
        /// Blocks of `width` by `height` texels, `bytes` each, like 4x4 BC blocks or 2x1 packed 4:2:2
        blocks: struct { width: u8, height: u8, bytes: u8 },
    };

    /// Null for ones this can't size: unknown, 1 bit and planar formats.
    pub fn layout(format: Format) ?Layout {
        const n = @backingInt(format);
        return switch (n) {
            1...4 => .{ .texels = 16 },
            5...8 => .{ .texels = 12 },
            9...22, 102 => .{ .texels = 8 },
            23...47, 67, 87...93, 100, 101 => .{ .texels = 4 },
            48...59, 85, 86, 114, 115 => .{ .texels = 2 },
            60...65, 111...113 => .{ .texels = 1 },
            68, 69, 107 => .{ .blocks = .{ .width = 2, .height = 1, .bytes = 4 } },
            108, 109 => .{ .blocks = .{ .width = 2, .height = 1, .bytes = 8 } },
            70...72, 79...81 => .{ .blocks = .{ .width = 4, .height = 4, .bytes = 8 } },
            73...78, 82...84, 94...99 => .{ .blocks = .{ .width = 4, .height = 4, .bytes = 16 } },
            else => null,
        };
    }

    pub fn isCompressed(format: Format) bool {
        const l = format.layout() orelse return false;
        return l == .blocks and l.blocks.width == 4;
    }

    pub fn isSrgb(format: Format) bool {
        return switch (format) {
            .r8g8b8a8_unorm_srgb, .bc1_unorm_srgb, .bc2_unorm_srgb, .bc3_unorm_srgb, .b8g8r8a8_unorm_srgb, .b8g8r8x8_unorm_srgb, .bc7_unorm_srgb => true,
            else => false,
        };
    }

    /// The codec for a block compressed format, or null. Typeless counts as unorm.
    pub fn codec(format: Format) ?Codecs {
        return switch (format) {
            .bc1_typeless, .bc1_unorm, .bc1_unorm_srgb => .bc1,
            .bc2_typeless, .bc2_unorm, .bc2_unorm_srgb => .bc2,
            .bc3_typeless, .bc3_unorm, .bc3_unorm_srgb => .bc3,
            .bc4_typeless, .bc4_unorm => .bc4,
            .bc4_snorm => .bc4_snorm,
            .bc5_typeless, .bc5_unorm => .bc5,
            .bc5_snorm => .bc5_snorm,
            .bc6h_typeless, .bc6h_uf16, .bc6h_sf16 => .bc6,
            .bc7_typeless, .bc7_unorm, .bc7_unorm_srgb => .bc7,
            else => null,
        };
    }

    /// For `.is_signed` in `codec`'s BC6 encode and decode options.
    pub fn isSignedBc6(format: Format) bool {
        return format == .bc6h_sf16;
    }

    /// Bytes in a row of blocks or texels, and how many rows, for `dimensions`.
    pub fn pitch(format: Format, dimensions: Dimensions) Error!struct { row: usize, rows: usize } {
        const w: usize = @max(dimensions.width, 1);
        const h: usize = @max(dimensions.height, 1);
        return switch (format.layout() orelse return error.UnsupportedFormat) {
            .texels => |bytes| .{ .row = w * bytes, .rows = h },
            .blocks => |b| .{ .row = (w + b.width - 1) / b.width * b.bytes, .rows = (h + b.height - 1) / b.height },
        };
    }

    /// Bytes in one 2D image of `dimensions`.
    pub fn imageSize(format: Format, dimensions: Dimensions) Error!usize {
        const p = try format.pitch(dimensions);
        return p.row * p.rows;
    }
};

pub const Dimension = enum { texture1d, texture2d, texture3d };

/// What the alpha channel means, from the DX10 header. Legacy files only say premultiplied.
pub const AlphaMode = enum(u3) {
    unknown = 0,
    straight = 1,
    premultiplied = 2,
    opaque_ = 3,
    /// Alpha holds something else, like a mask
    custom = 4,
    _,
};

/// A texture's shape and format, read from a header or given to `write`.
pub const Description = struct {
    format: Format,
    width: u32,
    height: u32 = 1,
    /// More than 1 only for 3D textures
    depth: u32 = 1,
    /// At least 1
    mip_count: u32 = 1,
    /// Textures in the array, or cubes in a cube array. At least 1
    array_size: u32 = 1,
    dimension: Dimension = .texture2d,
    /// Each array item is six faces: +X, -X, +Y, -Y, +Z, -Z
    cube: bool = false,
    alpha_mode: AlphaMode = .unknown,

    /// 2D images in the data, counting each cube face.
    pub fn itemCount(self: Description) usize {
        return @as(usize, self.array_size) * @as(usize, if (self.cube) 6 else 1);
    }

    pub fn mipDimensions(self: Description, mip: u32) Dimensions {
        return .{ .width = @max(self.width >> @intCast(@min(mip, 31)), 1), .height = @max(self.height >> @intCast(@min(mip, 31)), 1) };
    }

    pub fn mipDepth(self: Description, mip: u32) u32 {
        return @max(self.depth >> @intCast(@min(mip, 31)), 1);
    }

    /// Bytes in one mip of one item, all its depth slices.
    pub fn mipSize(self: Description, mip: u32) Error!usize {
        return try self.format.imageSize(self.mipDimensions(mip)) * self.mipDepth(mip);
    }

    /// Bytes in every mip of one item.
    pub fn itemSize(self: Description) Error!usize {
        var total: usize = 0;
        for (0..self.mip_count) |mip| total += try self.mipSize(@intCast(mip));
        return total;
    }

    /// Bytes of data after the header.
    pub fn dataSize(self: Description) Error!usize {
        return try self.itemSize() * self.itemCount();
    }

    fn check(self: Description) Error!void {
        if (self.width == 0 or self.height == 0 or self.depth == 0 or self.mip_count == 0 or self.array_size == 0) return error.InvalidHeader;
        if (self.mip_count > 32) return error.InvalidHeader;
        if (self.dimension == .texture3d and (self.array_size != 1 or self.cube)) return error.InvalidHeader;
        if (self.dimension != .texture3d and self.depth != 1) return error.InvalidHeader;
        if (self.dimension == .texture1d and (self.height != 1 or self.cube)) return error.InvalidHeader;
        if (self.cube and self.width != self.height) return error.InvalidHeader;
    }
};

/// A parsed file. `data` points into the bytes it was parsed from.
pub const Texture = struct {
    description: Description,
    /// Every item's mips, item after item, each mip's depth slices after one another
    data: []const u8,

    /// One mip of one item: array index times six, plus the face for cubes. All depth slices for 3D.
    pub fn surface(self: Texture, item: usize, mip: u32) Error![]const u8 {
        const d = self.description;
        if (item >= d.itemCount() or mip >= d.mip_count) return error.InvalidHeader;
        var at = try d.itemSize() * item;
        for (0..mip) |m| at += try d.mipSize(@intCast(m));
        const len = try d.mipSize(mip);
        return self.data[at..][0..len];
    }
};

pub const DecodeError = Error || error{OutOfMemory};

/// One surface of `format`, rows of texels or blocks `pitch` bytes apart, as `Target`. Call `deinit` on it.
pub fn decodeSurface(
    allocator: std.mem.Allocator,
    comptime Target: type,
    format: Format,
    dimensions: Dimensions,
    pitch: usize,
    bytes: []const u8,
) DecodeError!*RawImageData(Target) {
    const p = try format.pitch(dimensions);
    if (pitch < p.row) return error.InvalidHeader;
    if (bytes.len < pitch * (p.rows - 1) + p.row) return error.TruncatedData;
    if (format.codec()) |codec| return decodeBlocks(allocator, Target, codec, format, dimensions, p.row, pitch, bytes);
    inline for (plain_formats) |entry| {
        if (std.mem.indexOfScalar(Format, entry[0], format) != null) {
            const Texel = entry[1];
            const image = try RawImageData(Target).init(allocator, dimensions);
            for (0..dimensions.height) |y| {
                const row = bytes[y * pitch ..];
                for (image.data[y * dimensions.width ..][0..dimensions.width], 0..) |*out, x| {
                    const texel = std.mem.bytesToValue(Texel, row[x * @sizeOf(Texel) ..][0..@sizeOf(Texel)]);
                    out.* = conversion.convertTexel(texel, Target);
                }
            }
            return image;
        }
    }
    return error.UnsupportedFormat;
}

fn decodeBlocks(
    allocator: std.mem.Allocator,
    comptime Target: type,
    codec: Codecs,
    format: Format,
    dimensions: Dimensions,
    row: usize,
    pitch: usize,
    bytes: []const u8,
) DecodeError!*RawImageData(Target) {
    // Block decoding wants rows back to back
    const rows = (try format.pitch(dimensions)).rows;
    var packed_rows: []u8 = &.{};
    defer allocator.free(packed_rows);
    const blocks = if (pitch == row) bytes else blk: {
        packed_rows = try allocator.alloc(u8, row * rows);
        for (0..rows) |y| @memcpy(packed_rows[y * row ..][0..row], bytes[y * pitch ..][0..row]);
        break :blk packed_rows;
    };
    return switch (codec) {
        inline .bc1, .bc2, .bc3, .bc4, .bc4_snorm, .bc5, .bc5_snorm, .bc7 => |c| decodeWith(allocator, c, Target, dimensions, blocks, .{}),
        .bc6 => decodeWith(allocator, .bc6, Target, dimensions, blocks, .{ .is_signed = format.isSignedBc6() }),
        else => error.UnsupportedFormat,
    };
}

fn decodeWith(allocator: std.mem.Allocator, comptime codec: Codecs, comptime Target: type, dimensions: Dimensions, blocks: []const u8, options: codec.blockType().DecodeOptions) DecodeError!*RawImageData(Target) {
    return block_helpers.decodeImage(allocator, codec.blockType(), Target, dimensions, blocks, options) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.TruncatedData,
    };
}

/// Uncompressed formats `decodeSurface` reads, and their texels. Typeless counts as unorm.
const plain_formats = .{
    .{ &[_]Format{ .r32g32b32a32_typeless, .r32g32b32a32_float }, extern struct { r: f32, g: f32, b: f32, a: f32 } },
    .{ &[_]Format{ .r32g32b32_typeless, .r32g32b32_float }, extern struct { r: f32, g: f32, b: f32 } },
    .{ &[_]Format{ .r16g16b16a16_typeless, .r16g16b16a16_float }, texels.RGBA16F },
    .{ &[_]Format{.r16g16b16a16_unorm}, texels.RGBA16U },
    .{ &[_]Format{.r16g16b16a16_snorm}, extern struct { r: i16, g: i16, b: i16, a: i16 } },
    .{ &[_]Format{ .r32g32_typeless, .r32g32_float }, extern struct { r: f32, g: f32 } },
    .{ &[_]Format{ .r10g10b10a2_typeless, .r10g10b10a2_unorm }, texels.A2B10G10R10U },
    .{ &[_]Format{.r11g11b10_float}, texels.B10G11R11F },
    .{ &[_]Format{ .r8g8b8a8_typeless, .r8g8b8a8_unorm, .r8g8b8a8_unorm_srgb }, texels.RGBA8U },
    .{ &[_]Format{.r8g8b8a8_snorm}, extern struct { r: i8, g: i8, b: i8, a: i8 } },
    .{ &[_]Format{ .r16g16_typeless, .r16g16_float }, extern struct { r: f16, g: f16 } },
    .{ &[_]Format{.r16g16_unorm}, texels.RG16U },
    .{ &[_]Format{.r16g16_snorm}, texels.RG16S },
    .{ &[_]Format{ .r32_typeless, .r32_float }, extern struct { r: f32 } },
    .{ &[_]Format{ .r8g8_typeless, .r8g8_unorm }, texels.RG8U },
    .{ &[_]Format{.r8g8_snorm}, texels.RG8S },
    .{ &[_]Format{ .r16_typeless, .r16_float }, extern struct { r: f16 } },
    .{ &[_]Format{.r16_unorm}, texels.R16U },
    .{ &[_]Format{.r16_snorm}, texels.R16S },
    .{ &[_]Format{ .r8_typeless, .r8_unorm }, texels.R8U },
    .{ &[_]Format{.r8_snorm}, texels.R8S },
    .{ &[_]Format{.a8_unorm}, extern struct { a: u8 } },
    .{ &[_]Format{.r9g9b9e5_sharedexp}, texels.E5B9G9R9F },
    .{ &[_]Format{.b5g6r5_unorm}, texels.R5G6B5U },
    .{ &[_]Format{.b5g5r5a1_unorm}, texels.A1R5G5B5U },
    .{ &[_]Format{ .b8g8r8a8_typeless, .b8g8r8a8_unorm, .b8g8r8a8_unorm_srgb }, texels.BGRA8U },
    // Alpha comes out as the target's default
    .{ &[_]Format{ .b8g8r8x8_typeless, .b8g8r8x8_unorm, .b8g8r8x8_unorm_srgb }, extern struct { b: u8, g: u8, r: u8, x: u8 } },
    .{ &[_]Format{.b4g4r4a4_unorm}, texels.A4R4G4B4U },
};

const magic = "DDS ";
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

/// Reads its header. The returned texture's `data` points into `bytes`.
pub fn parse(bytes: []const u8) Error!Texture {
    if (bytes.len < magic.len + header_size or !std.mem.eql(u8, bytes[0..magic.len], magic)) return error.InvalidHeader;
    const header = readStruct(Header, bytes[magic.len..]);
    if (header.size != header_size or header.pixel_format.size != @sizeOf(PixelFormat)) return error.InvalidHeader;
    var at: usize = magic.len + header_size;

    var d: Description = .{
        .format = .unknown,
        .width = header.width,
        .height = header.height,
        .mip_count = if (header.flags & flags.mip_map_count != 0) @max(header.mip_map_count, 1) else 1,
    };
    const pf = header.pixel_format;
    if (pf.flags & pf_flags.four_cc != 0 and pf.four_cc == fourCC("DX10")) {
        if (bytes.len < at + header_dx10_size) return error.InvalidHeader;
        const dx10 = readStruct(HeaderDx10, bytes[at..]);
        at += header_dx10_size;
        d.format = @fromBackingInt(@intCast(dx10.format));
        d.array_size = dx10.array_size;
        d.alpha_mode = @fromBackingInt(@intCast(@as(u3, @truncate(dx10.misc_flags2))));
        switch (dx10.resource_dimension) {
            2 => {
                d.dimension = .texture1d;
                d.height = 1;
            },
            3 => d.cube = dx10.misc_flag & misc_texture_cube != 0,
            4 => {
                d.dimension = .texture3d;
                d.depth = header.depth;
            },
            else => return error.InvalidHeader,
        }
    } else {
        d.format, const premultiplied = legacyFormat(pf) orelse return error.UnsupportedFormat;
        if (premultiplied) d.alpha_mode = .premultiplied;
        if (header.caps2 & caps2.volume != 0) {
            d.dimension = .texture3d;
            d.depth = header.depth;
        } else if (header.caps2 & caps2.cube_map != 0) {
            // Cubes missing faces can't be laid out like the rest
            if (header.caps2 & caps2.all_faces != caps2.all_faces) return error.UnsupportedFormat;
            d.cube = true;
        }
    }
    try d.check();
    const size = try d.dataSize();
    if (bytes.len - at < size) return error.TruncatedData;
    return .{ .description = d, .data = bytes[at..][0..size] };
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
            fourCC("DXT1") => .bc1_unorm,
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
            111 => .r16_float,
            112 => .r16g16_float,
            113 => .r16g16b16a16_float,
            114 => .r32_float,
            115 => .r32g32_float,
            116 => .r32g32b32a32_float,
            else => return null,
        };
        return .{ f, false };
    }
    const masks = [4]u32{ pf.r_mask, pf.g_mask, pf.b_mask, pf.a_mask };
    const Known = struct { flag: u32, bits: u32, masks: [4]u32, format: Format };
    const known = [_]Known{
        .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0xff, 0xff00, 0xff0000, 0xff000000 }, .format = .r8g8b8a8_unorm },
        .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0xff, 0xff00, 0xff0000, 0 }, .format = .r8g8b8a8_unorm },
        .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0xff0000, 0xff00, 0xff, 0xff000000 }, .format = .b8g8r8a8_unorm },
        .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0xff0000, 0xff00, 0xff, 0 }, .format = .b8g8r8x8_unorm },
        .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0x3ff, 0xffc00, 0x3ff00000, 0xc0000000 }, .format = .r10g10b10a2_unorm },
        // D3DX wrote 10:10:10:2 with red and blue swapped, so either is taken for it
        .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0x3ff00000, 0xffc00, 0x3ff, 0xc0000000 }, .format = .r10g10b10a2_unorm },
        .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0xffff, 0xffff0000, 0, 0 }, .format = .r16g16_unorm },
        .{ .flag = pf_flags.rgb, .bits = 32, .masks = .{ 0xffffffff, 0, 0, 0 }, .format = .r32_float },
        .{ .flag = pf_flags.rgb, .bits = 16, .masks = .{ 0xf800, 0x7e0, 0x1f, 0 }, .format = .b5g6r5_unorm },
        .{ .flag = pf_flags.rgb, .bits = 16, .masks = .{ 0x7c00, 0x3e0, 0x1f, 0x8000 }, .format = .b5g5r5a1_unorm },
        .{ .flag = pf_flags.rgb, .bits = 16, .masks = .{ 0x7c00, 0x3e0, 0x1f, 0 }, .format = .b5g5r5a1_unorm },
        .{ .flag = pf_flags.rgb, .bits = 16, .masks = .{ 0xf00, 0xf0, 0xf, 0xf000 }, .format = .b4g4r4a4_unorm },
        .{ .flag = pf_flags.rgb, .bits = 16, .masks = .{ 0xf00, 0xf0, 0xf, 0 }, .format = .b4g4r4a4_unorm },
        .{ .flag = pf_flags.luminance, .bits = 8, .masks = .{ 0xff, 0, 0, 0 }, .format = .r8_unorm },
        .{ .flag = pf_flags.luminance, .bits = 16, .masks = .{ 0xffff, 0, 0, 0 }, .format = .r16_unorm },
        .{ .flag = pf_flags.luminance, .bits = 16, .masks = .{ 0xff, 0, 0, 0xff00 }, .format = .r8g8_unorm },
        .{ .flag = pf_flags.alpha, .bits = 8, .masks = .{ 0, 0, 0, 0xff }, .format = .a8_unorm },
        .{ .flag = pf_flags.bump_dudv, .bits = 16, .masks = .{ 0xff, 0xff00, 0, 0 }, .format = .r8g8_snorm },
        .{ .flag = pf_flags.bump_dudv, .bits = 32, .masks = .{ 0xff, 0xff00, 0xff0000, 0xff000000 }, .format = .r8g8b8a8_snorm },
        .{ .flag = pf_flags.bump_dudv, .bits = 32, .masks = .{ 0xffff, 0xffff0000, 0, 0 }, .format = .r16g16_snorm },
    };
    for (known) |k| {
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

pub const WriteOptions = struct {
    /// Legacy headers where the texture fits one, as older tools only read those
    header: enum { auto, dx10 } = .auto,
};

/// Writes a DDS file of `description` with `data`, which must be `description.dataSize()` bytes.
pub fn write(writer: *std.Io.Writer, description: Description, data: []const u8, options: WriteOptions) !void {
    const d = description;
    try d.check();
    if (data.len != try d.dataSize()) return error.InvalidHeader;
    const legacy = if (options.header == .auto) legacyPixelFormat(d) else null;

    const top = try d.format.pitch(d.mipDimensions(0));
    var header: Header = .{
        .size = header_size,
        .flags = flags.caps | flags.height | flags.width | flags.pixel_format,
        .height = d.height,
        .width = d.width,
        .pitch_or_linear_size = 0,
        .depth = if (d.dimension == .texture3d) d.depth else 0,
        .mip_map_count = if (d.mip_count > 1) d.mip_count else 0,
        .reserved1 = @splat(0),
        .pixel_format = legacy orelse .{ .size = @sizeOf(PixelFormat), .flags = pf_flags.four_cc, .four_cc = fourCC("DX10"), .rgb_bit_count = 0, .r_mask = 0, .g_mask = 0, .b_mask = 0, .a_mask = 0 },
        .caps = caps.texture,
        .caps2 = 0,
        .caps3 = 0,
        .caps4 = 0,
        .reserved2 = 0,
    };
    if (d.format.isCompressed()) {
        header.flags |= flags.linear_size;
        header.pitch_or_linear_size = std.math.cast(u32, top.row * top.rows) orelse 0;
    } else {
        header.flags |= flags.pitch;
        header.pitch_or_linear_size = std.math.cast(u32, top.row) orelse 0;
    }
    if (d.mip_count > 1) {
        header.flags |= flags.mip_map_count;
        header.caps |= caps.complex | caps.mip_map;
    }
    if (d.cube) {
        header.caps |= caps.complex;
        header.caps2 |= caps2.cube_map | caps2.all_faces;
    }
    if (d.dimension == .texture3d) {
        header.flags |= flags.depth;
        header.caps |= caps.complex;
        header.caps2 |= caps2.volume;
    }

    try writer.writeAll(magic);
    try writeStruct(writer, Header, header);
    if (legacy == null) {
        try writeStruct(writer, HeaderDx10, .{
            .format = @backingInt(d.format),
            .resource_dimension = switch (d.dimension) {
                .texture1d => 2,
                .texture2d => 3,
                .texture3d => 4,
            },
            .misc_flag = if (d.cube) misc_texture_cube else 0,
            .array_size = d.array_size,
            .misc_flags2 = @backingInt(d.alpha_mode),
        });
    }
    try writer.writeAll(data);
}

fn writeStruct(writer: *std.Io.Writer, comptime T: type, value: T) !void {
    var v = value;
    if (@import("builtin").cpu.arch.endian() == .big) std.mem.byteSwapAllFields(T, &v);
    try writer.writeAll(std.mem.asBytes(&v));
}

/// The legacy pixel format for `d`, or null if only the DX10 header can say it all.
fn legacyPixelFormat(d: Description) ?PixelFormat {
    // Arrays, 1D, sRGB and most alpha modes need the DX10 header
    if (d.array_size != 1 or d.dimension == .texture1d) return null;
    const premultiplied = d.alpha_mode == .premultiplied;
    if (d.alpha_mode != .unknown and !premultiplied) return null;
    const cc = struct {
        fn of(code: u32) PixelFormat {
            return .{ .size = @sizeOf(PixelFormat), .flags = pf_flags.four_cc, .four_cc = code, .rgb_bit_count = 0, .r_mask = 0, .g_mask = 0, .b_mask = 0, .a_mask = 0 };
        }
        fn masks(flag: u32, bits: u32, m: [4]u32) PixelFormat {
            return .{ .size = @sizeOf(PixelFormat), .flags = flag | @as(u32, if (m[3] != 0) pf_flags.alpha_pixels else 0), .four_cc = 0, .rgb_bit_count = bits, .r_mask = m[0], .g_mask = m[1], .b_mask = m[2], .a_mask = m[3] };
        }
    };
    if (premultiplied) return switch (d.format) {
        .bc2_unorm => cc.of(fourCC("DXT2")),
        .bc3_unorm => cc.of(fourCC("DXT4")),
        else => null,
    };
    return switch (d.format) {
        .bc1_unorm => cc.of(fourCC("DXT1")),
        .bc2_unorm => cc.of(fourCC("DXT3")),
        .bc3_unorm => cc.of(fourCC("DXT5")),
        .bc4_unorm => cc.of(fourCC("ATI1")),
        .bc4_snorm => cc.of(fourCC("BC4S")),
        .bc5_unorm => cc.of(fourCC("ATI2")),
        .bc5_snorm => cc.of(fourCC("BC5S")),
        .r16g16b16a16_unorm => cc.of(36),
        .r16g16b16a16_float => cc.of(113),
        .r32g32b32a32_float => cc.of(116),
        .r16_float => cc.of(111),
        .r16g16_float => cc.of(112),
        .r32_float => cc.of(114),
        .r32g32_float => cc.of(115),
        .r8g8b8a8_unorm => cc.masks(pf_flags.rgb, 32, .{ 0xff, 0xff00, 0xff0000, 0xff000000 }),
        .b8g8r8a8_unorm => cc.masks(pf_flags.rgb, 32, .{ 0xff0000, 0xff00, 0xff, 0xff000000 }),
        .b8g8r8x8_unorm => cc.masks(pf_flags.rgb, 32, .{ 0xff0000, 0xff00, 0xff, 0 }),
        .b5g6r5_unorm => cc.masks(pf_flags.rgb, 16, .{ 0xf800, 0x7e0, 0x1f, 0 }),
        .b5g5r5a1_unorm => cc.masks(pf_flags.rgb, 16, .{ 0x7c00, 0x3e0, 0x1f, 0x8000 }),
        .b4g4r4a4_unorm => cc.masks(pf_flags.rgb, 16, .{ 0xf00, 0xf0, 0xf, 0xf000 }),
        .r8_unorm => cc.masks(pf_flags.luminance, 8, .{ 0xff, 0, 0, 0 }),
        .r16_unorm => cc.masks(pf_flags.luminance, 16, .{ 0xffff, 0, 0, 0 }),
        .a8_unorm => .{ .size = @sizeOf(PixelFormat), .flags = pf_flags.alpha, .four_cc = 0, .rgb_bit_count = 8, .r_mask = 0, .g_mask = 0, .b_mask = 0, .a_mask = 0xff },
        else => null,
    };
}

const testing = std.testing;

/// Writes `d` with each byte of its data set to its index, and parses it back.
fn roundTrip(d: Description, options: WriteOptions, file: *std.Io.Writer.Allocating) !Texture {
    const data = try testing.allocator.alloc(u8, try d.dataSize());
    defer testing.allocator.free(data);
    for (data, 0..) |*b, i| b.* = @truncate(i);
    try write(&file.writer, d, data, options);
    const t = try parse(file.written());
    try testing.expectEqualSlices(u8, data, t.data);
    return t;
}

test "a BC1 texture with mips writes a legacy header, and its mips are found again" {
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    const d: Description = .{ .format = .bc1_unorm, .width = 10, .height = 6, .mip_count = 4 };
    const t = try roundTrip(d, .{}, &file);
    try testing.expectEqual(4 + 124, file.written().len - t.data.len);
    try testing.expectEqualDeep(d, t.description);
    // 3x2 blocks, then 2x1, then 1x1 twice
    try testing.expectEqual(48 + 16 + 8 + 8, t.data.len);
    try testing.expectEqual(16, (try t.surface(0, 1)).len);
    try testing.expectEqual(48, (try t.surface(0, 1))[0]);
    try testing.expectEqual(Dimensions{ .width = 2, .height = 1 }, d.mipDimensions(2));
    try testing.expectEqual(Codecs.bc1, t.description.format.codec().?);
    try testing.expectError(error.InvalidHeader, t.surface(0, 4));
}

test "sRGB, arrays and alpha modes need the DX10 header" {
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    const d: Description = .{ .format = .bc7_unorm_srgb, .width = 8, .height = 8, .array_size = 3, .alpha_mode = .straight };
    const t = try roundTrip(d, .{}, &file);
    try testing.expectEqual(4 + 124 + 20, file.written().len - t.data.len);
    try testing.expectEqualDeep(d, t.description);
    try testing.expectEqual(64, (try t.surface(2, 0)).len);
    try testing.expectEqual(128, (try t.surface(2, 0))[0]);
}

test "cubes and volumes lay out their faces and slices" {
    {
        var file: std.Io.Writer.Allocating = .init(testing.allocator);
        defer file.deinit();
        const d: Description = .{ .format = .r8g8b8a8_unorm, .width = 4, .height = 4, .mip_count = 3, .cube = true };
        const t = try roundTrip(d, .{}, &file);
        try testing.expectEqualDeep(d, t.description);
        // Each face is 64 + 16 + 4 bytes
        try testing.expectEqual(84 * 6, t.data.len);
        try testing.expectEqual(@as(u8, @truncate(84 * 5 + 64)), (try t.surface(5, 1))[0]);
    }
    {
        var file: std.Io.Writer.Allocating = .init(testing.allocator);
        defer file.deinit();
        const d: Description = .{ .format = .r16g16b16a16_float, .width = 4, .height = 2, .depth = 4, .mip_count = 2, .dimension = .texture3d };
        const t = try roundTrip(d, .{ .header = .dx10 }, &file);
        try testing.expectEqualDeep(d, t.description);
        // 4x2x4 texels then 2x1x2, 8 bytes each
        try testing.expectEqual(32 * 8 + 4 * 8, t.data.len);
        try testing.expectEqual(32, (try t.surface(0, 1)).len);
    }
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
    try testing.expectEqual(Format.b8g8r8a8_unorm, (try parse(&bytes)).description.format);

    // Without the alpha flag its mask is ignored
    h.pixel_format.flags = pf_flags.rgb;
    h.pixel_format.a_mask = 0;
    @memcpy(bytes[4..][0..124], std.mem.asBytes(&h));
    try testing.expectEqual(Format.b8g8r8x8_unorm, (try parse(&bytes)).description.format);

    // DXT2 is BC2 with premultiplied alpha, and 2x2 is one block
    h.pixel_format = .{ .size = 32, .flags = pf_flags.four_cc, .four_cc = fourCC("DXT2"), .rgb_bit_count = 0, .r_mask = 0, .g_mask = 0, .b_mask = 0, .a_mask = 0 };
    @memcpy(bytes[4..][0..124], std.mem.asBytes(&h));
    const t = try parse(&bytes);
    try testing.expectEqual(Format.bc2_unorm, t.description.format);
    try testing.expectEqual(AlphaMode.premultiplied, t.description.alpha_mode);

    // 24 bit RGB has no DXGI format
    h.pixel_format = .{ .size = 32, .flags = pf_flags.rgb, .four_cc = 0, .rgb_bit_count = 24, .r_mask = 0xff0000, .g_mask = 0xff00, .b_mask = 0xff, .a_mask = 0 };
    @memcpy(bytes[4..][0..124], std.mem.asBytes(&h));
    try testing.expectError(error.UnsupportedFormat, parse(&bytes));
}

test "files that aren't whole or aren't DDS are refused" {
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    _ = try roundTrip(.{ .format = .bc3_unorm, .width = 8, .height = 8 }, .{}, &file);
    const bytes = file.written();
    try testing.expectError(error.TruncatedData, parse(bytes[0 .. bytes.len - 1]));
    try testing.expectError(error.InvalidHeader, parse(bytes[0..100]));
    var wrong = try testing.allocator.dupe(u8, bytes);
    defer testing.allocator.free(wrong);
    wrong[0] = 'X';
    try testing.expectError(error.InvalidHeader, parse(wrong));
    // Data that doesn't match the description isn't written
    try testing.expectError(error.InvalidHeader, write(&file.writer, .{ .format = .bc3_unorm, .width = 8, .height = 8 }, &.{1}, .{}));
}

test "a decoded DDS matches decoding the raw blocks" {
    const texzel = @import("../texzel.zig");
    const read = @import("../testing.zig").readResource;
    const blocks = try read("ziggy.bc7");
    defer testing.allocator.free(blocks);
    const d: Description = .{ .format = .bc7_unorm, .width = 512, .height = 512 };

    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    try write(&file.writer, d, blocks[0..try d.dataSize()], .{});
    const t = try parse(file.written());
    const image = try texzel.decode(testing.allocator, .bc7, texzel.pixel_formats.RGBA8U, t.description.mipDimensions(0), try t.surface(0, 0), .{});
    defer image.deinit();
    const direct = try texzel.decode(testing.allocator, .bc7, texzel.pixel_formats.RGBA8U, d.mipDimensions(0), blocks, .{});
    defer direct.deinit();
    try testing.expectEqualSlices(u8, direct.asBuffer(), image.asBuffer());
}

test "surfaces decode from any pitch" {
    const gpa = std.testing.allocator;
    // Two BGRX texels a row, rows 12 bytes apart
    const bgrx = [_]u8{ 10, 20, 30, 0, 40, 50, 60, 0, 99, 99, 99, 99, 1, 2, 3, 0, 4, 5, 6, 0 };
    const image = try decodeSurface(gpa, texels.RGBA8U, .b8g8r8x8_unorm, .{ .width = 2, .height = 2 }, 12, &bgrx);
    defer image.deinit();
    try std.testing.expectEqualSlices(texels.RGBA8U, &.{ .{ .r = 30, .g = 20, .b = 10, .a = 255 }, .{ .r = 60, .g = 50, .b = 40, .a = 255 }, .{ .r = 3, .g = 2, .b = 1, .a = 255 }, .{ .r = 6, .g = 5, .b = 4, .a = 255 } }, image.data);

    // A red BC1 block, its row padded to 16 bytes
    const bc1 = [_]u8{ 0x00, 0xF8, 0x00, 0xF8, 0, 0, 0, 0 } ++ @as([8]u8, @splat(0xEE));
    const red = try decodeSurface(gpa, texels.RGBA16F, .bc1_unorm, .{ .width = 3, .height = 3 }, 16, &bc1);
    defer red.deinit();
    for (red.data) |t| try std.testing.expectEqual(texels.RGBA16F{ .r = 1, .g = 0, .b = 0, .a = 1 }, t);

    const halves = [_]f16{ 0.5, -2 };
    const r16f = try decodeSurface(gpa, texels.RGBA16F, .r16_float, .{ .width = 2, .height = 1 }, 4, std.mem.sliceAsBytes(&halves));
    defer r16f.deinit();
    try std.testing.expectEqual(texels.RGBA16F{ .r = -2, .g = 0, .b = 0, .a = 1 }, r16f.data[1]);

    try std.testing.expectError(error.TruncatedData, decodeSurface(gpa, texels.RGBA8U, .r8g8b8a8_unorm, .{ .width = 2, .height = 3 }, 8, &bgrx));
    try std.testing.expectError(error.UnsupportedFormat, decodeSurface(gpa, texels.RGBA8U, .r32g8x24_typeless, .{ .width = 1, .height = 1 }, 8, &bgrx));
}

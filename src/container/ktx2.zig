//! KTX2 files: mips, arrays, cubes and 3D, in any format texzel decodes, with `decodeSurface` for them.
//! Reads zstd and zlib supercompressed levels; writes plain or zlib. Not Basis Universal.

const std = @import("std");
const flate = std.compress.flate;
const zstd = std.compress.zstd;

const Codecs = @import("../codecs.zig").Codecs;
const Dimensions = @import("../core/Dimensions.zig");
const RawImageData = @import("../core/raw_image_data.zig").RawImageData;
const block_helpers = @import("../block/helpers.zig");
const conversion = @import("../core/conversion.zig");
const texels = @import("../pixel_formats.zig");
const dds = @import("dds.zig");

pub const Error = error{
    /// Not a KTX2 file, or its header doesn't make sense
    InvalidHeader,
    /// A format or supercompression this doesn't read, like Basis Universal
    UnsupportedFormat,
    /// The data is shorter than the header says, or won't decompress
    TruncatedData,
};

pub const ParseError = Error || error{OutOfMemory};
pub const DecodeError = Error || error{OutOfMemory};

/// `VkFormat`, the ones texzel can size and decode. Others are kept, but can't be sized.
pub const Format = enum(u32) {
    undefined = 0,
    r4g4b4a4_unorm_pack16 = 2,
    b4g4r4a4_unorm_pack16 = 3,
    r5g6b5_unorm_pack16 = 4,
    b5g6r5_unorm_pack16 = 5,
    r5g5b5a1_unorm_pack16 = 6,
    b5g5r5a1_unorm_pack16 = 7,
    a1r5g5b5_unorm_pack16 = 8,
    r8_unorm = 9,
    r8_snorm = 10,
    r8_srgb = 15,
    r8g8_unorm = 16,
    r8g8_snorm = 17,
    r8g8_srgb = 22,
    r8g8b8_unorm = 23,
    r8g8b8_snorm = 24,
    r8g8b8_srgb = 29,
    b8g8r8_unorm = 30,
    b8g8r8_srgb = 36,
    r8g8b8a8_unorm = 37,
    r8g8b8a8_snorm = 38,
    r8g8b8a8_srgb = 43,
    b8g8r8a8_unorm = 44,
    b8g8r8a8_srgb = 50,
    a2b10g10r10_unorm_pack32 = 64,
    r16_unorm = 70,
    r16_snorm = 71,
    r16_sfloat = 76,
    r16g16_unorm = 77,
    r16g16_snorm = 78,
    r16g16_sfloat = 83,
    r16g16b16_sfloat = 90,
    r16g16b16a16_unorm = 91,
    r16g16b16a16_snorm = 92,
    r16g16b16a16_sfloat = 97,
    r32_sfloat = 100,
    r32g32_sfloat = 103,
    r32g32b32_sfloat = 106,
    r32g32b32a32_sfloat = 109,
    b10g11r11_ufloat_pack32 = 122,
    e5b9g9r9_ufloat_pack32 = 123,
    bc1_rgb_unorm_block = 131,
    bc1_rgb_srgb_block = 132,
    bc1_rgba_unorm_block = 133,
    bc1_rgba_srgb_block = 134,
    bc2_unorm_block = 135,
    bc2_srgb_block = 136,
    bc3_unorm_block = 137,
    bc3_srgb_block = 138,
    bc4_unorm_block = 139,
    bc4_snorm_block = 140,
    bc5_unorm_block = 141,
    bc5_snorm_block = 142,
    bc6h_ufloat_block = 143,
    bc6h_sfloat_block = 144,
    bc7_unorm_block = 145,
    bc7_srgb_block = 146,
    etc2_r8g8b8_unorm_block = 147,
    etc2_r8g8b8_srgb_block = 148,
    etc2_r8g8b8a1_unorm_block = 149,
    etc2_r8g8b8a1_srgb_block = 150,
    etc2_r8g8b8a8_unorm_block = 151,
    etc2_r8g8b8a8_srgb_block = 152,
    eac_r11_unorm_block = 153,
    eac_r11_snorm_block = 154,
    eac_r11g11_unorm_block = 155,
    eac_r11g11_snorm_block = 156,
    astc_4x4_unorm_block = 157,
    astc_4x4_srgb_block = 158,
    astc_5x4_unorm_block = 159,
    astc_5x4_srgb_block = 160,
    astc_5x5_unorm_block = 161,
    astc_5x5_srgb_block = 162,
    astc_6x5_unorm_block = 163,
    astc_6x5_srgb_block = 164,
    astc_6x6_unorm_block = 165,
    astc_6x6_srgb_block = 166,
    astc_8x5_unorm_block = 167,
    astc_8x5_srgb_block = 168,
    astc_8x6_unorm_block = 169,
    astc_8x6_srgb_block = 170,
    astc_8x8_unorm_block = 171,
    astc_8x8_srgb_block = 172,
    astc_10x5_unorm_block = 173,
    astc_10x5_srgb_block = 174,
    astc_10x6_unorm_block = 175,
    astc_10x6_srgb_block = 176,
    astc_10x8_unorm_block = 177,
    astc_10x8_srgb_block = 178,
    astc_10x10_unorm_block = 179,
    astc_10x10_srgb_block = 180,
    astc_12x10_unorm_block = 181,
    astc_12x10_srgb_block = 182,
    astc_12x12_unorm_block = 183,
    astc_12x12_srgb_block = 184,
    astc_4x4_sfloat_block = 1000066000,
    astc_5x4_sfloat_block = 1000066001,
    astc_5x5_sfloat_block = 1000066002,
    astc_6x5_sfloat_block = 1000066003,
    astc_6x6_sfloat_block = 1000066004,
    astc_8x5_sfloat_block = 1000066005,
    astc_8x6_sfloat_block = 1000066006,
    astc_8x8_sfloat_block = 1000066007,
    astc_10x5_sfloat_block = 1000066008,
    astc_10x6_sfloat_block = 1000066009,
    astc_10x8_sfloat_block = 1000066010,
    astc_10x10_sfloat_block = 1000066011,
    astc_12x10_sfloat_block = 1000066012,
    astc_12x12_sfloat_block = 1000066013,
    a4r4g4b4_unorm_pack16 = 1000340000,
    _,

    fn info(format: Format) ?Info {
        for (infos) |i| if (i.format == format) return i;
        return null;
    }

    /// Texels per block and bytes per block; 1 by 1 for uncompressed formats.
    pub fn block(format: Format) ?struct { width: u8, height: u8, bytes: u8 } {
        const i = format.info() orelse return null;
        return switch (i.layout) {
            .unpacked => |u| .{ .width = 1, .height = 1, .bytes = u.channels * u.bytes },
            .packed_ => |p| blk: {
                var bits: u8 = 0;
                for (p.bits) |b| bits += b;
                break :blk .{ .width = 1, .height = 1, .bytes = bits / 8 };
            },
            .shared_exponent => .{ .width = 1, .height = 1, .bytes = 4 },
            .compressed => |c| .{ .width = c.width, .height = c.height, .bytes = c.scheme.bytes() },
        };
    }

    pub fn isCompressed(format: Format) bool {
        const i = format.info() orelse return false;
        return i.layout == .compressed;
    }

    pub fn isSrgb(format: Format) bool {
        const i = format.info() orelse return false;
        return i.suffix == .srgb;
    }

    /// The codec for a block compressed format, or null.
    pub fn codec(format: Format) ?Codecs {
        const i = format.info() orelse return null;
        return i.codec;
    }

    /// For `.is_signed` in `codec`'s BC6 encode and decode options.
    pub fn isSignedBc6(format: Format) bool {
        return format == .bc6h_sfloat_block;
    }

    /// The DXGI format with the same bytes, or null.
    pub fn toDxgi(format: Format) ?dds.Format {
        const i = format.info() orelse return null;
        return if (i.dxgi == .unknown) null else i.dxgi;
    }

    /// The format with the same bytes as a DXGI one, or null. Typeless counts as unorm, and BC1 has alpha.
    pub fn fromDxgi(dxgi: dds.Format) ?Format {
        const plain: dds.Format = switch (dxgi) {
            .bc1_typeless, .bc1_unorm => return .bc1_rgba_unorm_block,
            .bc1_unorm_srgb => return .bc1_rgba_srgb_block,
            .r8g8b8a8_typeless => .r8g8b8a8_unorm,
            .b8g8r8a8_typeless => .b8g8r8a8_unorm,
            .bc2_typeless => .bc2_unorm,
            .bc3_typeless => .bc3_unorm,
            .bc4_typeless => .bc4_unorm,
            .bc5_typeless => .bc5_unorm,
            .bc6h_typeless => .bc6h_uf16,
            .bc7_typeless => .bc7_unorm,
            else => dxgi,
        };
        if (plain == .unknown) return null;
        for (infos) |i| if (i.dxgi == plain) return i.format;
        return null;
    }

    /// Bytes in a row of blocks or texels, and how many rows, for `dimensions`.
    pub fn pitch(format: Format, dimensions: Dimensions) Error!struct { row: usize, rows: usize } {
        const b = format.block() orelse return error.UnsupportedFormat;
        const w: usize = @max(dimensions.width, 1);
        const h: usize = @max(dimensions.height, 1);
        return .{ .row = (w + b.width - 1) / b.width * b.bytes, .rows = (h + b.height - 1) / b.height };
    }

    /// Bytes in one 2D image of `dimensions`.
    pub fn imageSize(format: Format, dimensions: Dimensions) Error!usize {
        const p = try format.pitch(dimensions);
        return p.row * p.rows;
    }

    /// The header's typeSize: bytes per channel, per packed texel, or 1 for blocks.
    fn typeSize(format: Format) u32 {
        const i = format.info().?;
        return switch (i.layout) {
            .unpacked => |u| u.bytes,
            .packed_, .shared_exponent => format.block().?.bytes,
            .compressed => 1,
        };
    }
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
    /// Layers, or cubes in a cube array. At least 1
    array_size: u32 = 1,
    dimension: dds.Dimension = .texture2d,
    /// Each layer is six faces: +X, -X, +Y, -Y, +Z, -Z
    cube: bool = false,
    premultiplied: bool = false,

    /// 2D images in a level, counting each cube face but not depth slices.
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

    /// Bytes in one mip of every item.
    pub fn levelSize(self: Description, mip: u32) Error!usize {
        return try self.mipSize(mip) * self.itemCount();
    }

    /// Bytes in every level.
    pub fn dataSize(self: Description) Error!usize {
        var total: usize = 0;
        for (0..self.mip_count) |mip| total += try self.levelSize(@intCast(mip));
        return total;
    }

    fn check(self: Description) Error!void {
        if (self.width == 0 or self.height == 0 or self.depth == 0 or self.mip_count == 0 or self.array_size == 0) return error.InvalidHeader;
        if (self.dimension == .texture3d and self.cube) return error.InvalidHeader;
        if (self.dimension != .texture3d and self.depth != 1) return error.InvalidHeader;
        if (self.dimension == .texture1d and (self.height != 1 or self.cube)) return error.InvalidHeader;
        if (self.cube and self.width != self.height) return error.InvalidHeader;
        // Down to 1 by 1 by 1 at most
        const largest = @max(self.width, self.height, self.depth);
        if (self.mip_count > 32 - @clz(largest)) return error.InvalidHeader;
    }
};

const max_levels = 32;

/// A parsed file. Call `deinit` on it.
pub const Texture = struct {
    description: Description,
    /// Each mip, largest first: every item's depth slices, item after item. Into the parsed bytes, or
    /// into `decompressed` if the file was supercompressed.
    levels: [max_levels][]const u8,
    decompressed: ?[]u8 = null,

    pub fn deinit(self: *Texture, allocator: std.mem.Allocator) void {
        if (self.decompressed) |d| allocator.free(d);
        self.decompressed = null;
    }

    /// One mip of one item: layer times six, plus the face for cubes. All depth slices for 3D.
    pub fn surface(self: Texture, item: usize, mip: u32) Error![]const u8 {
        const d = self.description;
        if (item >= d.itemCount() or mip >= d.mip_count) return error.InvalidHeader;
        const len = try d.mipSize(mip);
        return self.levels[mip][item * len ..][0..len];
    }
};

/// One 2D image of `format`, rows back to back, as `Target`. Call `deinit` on it.
pub fn decodeSurface(
    allocator: std.mem.Allocator,
    comptime Target: type,
    format: Format,
    dimensions: Dimensions,
    bytes: []const u8,
) DecodeError!*RawImageData(Target) {
    const i = format.info() orelse return error.UnsupportedFormat;
    const p = try format.pitch(dimensions);
    if (bytes.len < p.row * p.rows) return error.TruncatedData;
    if (i.dxgi != .unknown) {
        const image = try dds.decodeSurface(allocator, Target, i.dxgi, dimensions, p.row, bytes);
        // DXGI's BC1 always has alpha
        if (format == .bc1_rgb_unorm_block or format == .bc1_rgb_srgb_block) makeOpaque(Target, image);
        return image;
    }
    if (i.codec) |c| return decodeBlocks(allocator, Target, c, i.suffix == .srgb, dimensions, bytes);
    inline for (plain_formats) |entry| {
        if (std.mem.findScalar(Format, entry[0], format) != null) {
            const Texel = entry[1];
            const image = try RawImageData(Target).init(allocator, dimensions);
            for (image.data, 0..) |*out, n| out.* = conversion.convertTexel(std.mem.bytesToValue(Texel, bytes[n * @sizeOf(Texel) ..][0..@sizeOf(Texel)]), Target);
            return image;
        }
    }
    return error.UnsupportedFormat;
}

fn decodeBlocks(allocator: std.mem.Allocator, comptime Target: type, c: Codecs, srgb: bool, dimensions: Dimensions, bytes: []const u8) DecodeError!*RawImageData(Target) {
    switch (c) {
        inline else => |codec| {
            const Block = codec.blockType();
            var options: Block.DecodeOptions = .{};
            if (@hasField(Block.DecodeOptions, "srgb")) options.srgb = srgb;
            return block_helpers.decodeImage(allocator, Block, Target, dimensions, bytes, options) catch |err| switch (err) {
                error.OutOfMemory => error.OutOfMemory,
                else => error.TruncatedData,
            };
        },
    }
}

fn makeOpaque(comptime Target: type, image: *RawImageData(Target)) void {
    if (!@hasField(Target, "a")) return;
    const a = conversion.convertTexel(texels.RGBA32F{ .a = 1 }, Target).a;
    for (image.data) |*t| t.a = a;
}

/// Uncompressed formats with no DXGI twin, and their texels.
const plain_formats = .{
    .{ &[_]Format{.r8_srgb}, texels.R8U },
    .{ &[_]Format{.r8g8_srgb}, texels.RG8U },
    .{ &[_]Format{ .r8g8b8_unorm, .r8g8b8_srgb }, texels.RGB8U },
    .{ &[_]Format{.r8g8b8_snorm}, extern struct { r: i8, g: i8, b: i8 } },
    .{ &[_]Format{ .b8g8r8_unorm, .b8g8r8_srgb }, texels.BGR8U },
    .{ &[_]Format{.r16g16b16_sfloat}, texels.RGB16F },
    .{ &[_]Format{.r4g4b4a4_unorm_pack16}, texels.R4G4B4A4U },
    .{ &[_]Format{.b4g4r4a4_unorm_pack16}, bitpack struct(u16) { a: u4 = 15, r: u4 = 0, g: u4 = 0, b: u4 = 0 } },
    .{ &[_]Format{.b5g6r5_unorm_pack16}, bitpack struct(u16) { r: u5 = 0, g: u6 = 0, b: u5 = 0 } },
    .{ &[_]Format{.r5g5b5a1_unorm_pack16}, texels.R5G5B5A1U },
    .{ &[_]Format{.b5g5r5a1_unorm_pack16}, bitpack struct(u16) { a: u1 = 1, r: u5 = 0, g: u5 = 0, b: u5 = 0 } },
};

/// How each format's described: its layout for the data format descriptor, as KTX-Software's
/// dfdutils writes them, and what decodes it.
const Info = struct {
    format: Format,
    layout: Layout,
    suffix: Suffix,
    dxgi: dds.Format = .unknown,
    codec: ?Codecs = null,
};

const Suffix = enum { unorm, snorm, srgb, sfloat, ufloat };

const Layout = union(enum) {
    /// Whole bytes per channel, red first or blue first
    unpacked: struct { channels: u8, bytes: u8, bgr: bool },
    /// Channels from bit 0 up: 0 red, 1 green, 2 blue, 3 alpha
    packed_: struct { bits: []const u8, channels: []const u8 },
    /// E5B9G9R9, which has its own descriptor
    shared_exponent,
    compressed: struct { scheme: Scheme, width: u8, height: u8 },
};

/// Block compression schemes, as dfdutils describes them.
const Scheme = enum {
    bc1_rgb,
    bc1_rgba,
    bc2,
    bc3,
    bc4,
    bc5,
    bc6h,
    bc7,
    etc2_rgb,
    etc2_rgba1,
    etc2_rgba,
    eac_r11,
    eac_rg11,
    astc,

    fn model(self: Scheme) u8 {
        return switch (self) {
            .bc1_rgb, .bc1_rgba => 128,
            .bc2 => 129,
            .bc3 => 130,
            .bc4 => 131,
            .bc5 => 132,
            .bc6h => 133,
            .bc7 => 134,
            .etc2_rgb, .etc2_rgba1, .etc2_rgba, .eac_r11, .eac_rg11 => 161,
            .astc => 162,
        };
    }

    fn bytes(self: Scheme) u8 {
        return switch (self) {
            .bc1_rgb, .bc1_rgba, .bc4, .etc2_rgb, .etc2_rgba1, .eac_r11 => 8,
            else => 16,
        };
    }

    /// Each sample's channel, bit offset and length.
    fn samples(self: Scheme) []const [3]u8 {
        return switch (self) {
            .bc1_rgb, .bc4 => &.{.{ 0, 0, 64 }},
            .bc1_rgba => &.{.{ 1, 0, 64 }},
            .bc2, .bc3 => &.{ .{ 15, 0, 64 }, .{ 0, 64, 64 } },
            .bc5, .eac_rg11 => &.{ .{ 0, 0, 64 }, .{ 1, 64, 64 } },
            .bc6h, .bc7, .astc => &.{.{ 0, 0, 128 }},
            .etc2_rgb => &.{.{ 2, 0, 64 }},
            .etc2_rgba1 => &.{ .{ 2, 0, 64 }, .{ 15, 0, 64 } },
            .etc2_rgba => &.{ .{ 15, 0, 64 }, .{ 2, 64, 64 } },
            .eac_r11 => &.{.{ 0, 0, 64 }},
        };
    }
};

const infos = blk: {
    const S = struct {
        fn un(format: Format, channels: u8, bytes: u8, bgr: bool, suffix: Suffix, dxgi: dds.Format) Info {
            return .{ .format = format, .layout = .{ .unpacked = .{ .channels = channels, .bytes = bytes, .bgr = bgr } }, .suffix = suffix, .dxgi = dxgi };
        }
        fn pk(format: Format, bits: []const u8, channels: []const u8, suffix: Suffix, dxgi: dds.Format) Info {
            return .{ .format = format, .layout = .{ .packed_ = .{ .bits = bits, .channels = channels } }, .suffix = suffix, .dxgi = dxgi };
        }
        fn cm(format: Format, scheme: Scheme, suffix: Suffix, dxgi: dds.Format, codec: Codecs) Info {
            return .{ .format = format, .layout = .{ .compressed = .{ .scheme = scheme, .width = 4, .height = 4 } }, .suffix = suffix, .dxgi = dxgi, .codec = codec };
        }
    };
    const un = S.un;
    const pk = S.pk;
    const cm = S.cm;
    var list = [_]Info{
        pk(.r4g4b4a4_unorm_pack16, &.{ 4, 4, 4, 4 }, &.{ 3, 2, 1, 0 }, .unorm, .unknown),
        pk(.b4g4r4a4_unorm_pack16, &.{ 4, 4, 4, 4 }, &.{ 3, 0, 1, 2 }, .unorm, .unknown),
        pk(.r5g6b5_unorm_pack16, &.{ 5, 6, 5 }, &.{ 2, 1, 0 }, .unorm, .b5g6r5_unorm),
        pk(.b5g6r5_unorm_pack16, &.{ 5, 6, 5 }, &.{ 0, 1, 2 }, .unorm, .unknown),
        pk(.r5g5b5a1_unorm_pack16, &.{ 1, 5, 5, 5 }, &.{ 3, 2, 1, 0 }, .unorm, .unknown),
        pk(.b5g5r5a1_unorm_pack16, &.{ 1, 5, 5, 5 }, &.{ 3, 0, 1, 2 }, .unorm, .unknown),
        pk(.a1r5g5b5_unorm_pack16, &.{ 5, 5, 5, 1 }, &.{ 2, 1, 0, 3 }, .unorm, .b5g5r5a1_unorm),
        pk(.a4r4g4b4_unorm_pack16, &.{ 4, 4, 4, 4 }, &.{ 2, 1, 0, 3 }, .unorm, .b4g4r4a4_unorm),
        un(.r8_unorm, 1, 1, false, .unorm, .r8_unorm),
        un(.r8_snorm, 1, 1, false, .snorm, .r8_snorm),
        un(.r8_srgb, 1, 1, false, .srgb, .unknown),
        un(.r8g8_unorm, 2, 1, false, .unorm, .r8g8_unorm),
        un(.r8g8_snorm, 2, 1, false, .snorm, .r8g8_snorm),
        un(.r8g8_srgb, 2, 1, false, .srgb, .unknown),
        un(.r8g8b8_unorm, 3, 1, false, .unorm, .unknown),
        un(.r8g8b8_snorm, 3, 1, false, .snorm, .unknown),
        un(.r8g8b8_srgb, 3, 1, false, .srgb, .unknown),
        un(.b8g8r8_unorm, 3, 1, true, .unorm, .unknown),
        un(.b8g8r8_srgb, 3, 1, true, .srgb, .unknown),
        un(.r8g8b8a8_unorm, 4, 1, false, .unorm, .r8g8b8a8_unorm),
        un(.r8g8b8a8_snorm, 4, 1, false, .snorm, .r8g8b8a8_snorm),
        un(.r8g8b8a8_srgb, 4, 1, false, .srgb, .r8g8b8a8_unorm_srgb),
        un(.b8g8r8a8_unorm, 4, 1, true, .unorm, .b8g8r8a8_unorm),
        un(.b8g8r8a8_srgb, 4, 1, true, .srgb, .b8g8r8a8_unorm_srgb),
        pk(.a2b10g10r10_unorm_pack32, &.{ 10, 10, 10, 2 }, &.{ 0, 1, 2, 3 }, .unorm, .r10g10b10a2_unorm),
        un(.r16_unorm, 1, 2, false, .unorm, .r16_unorm),
        un(.r16_snorm, 1, 2, false, .snorm, .r16_snorm),
        un(.r16_sfloat, 1, 2, false, .sfloat, .r16_float),
        un(.r16g16_unorm, 2, 2, false, .unorm, .r16g16_unorm),
        un(.r16g16_snorm, 2, 2, false, .snorm, .r16g16_snorm),
        un(.r16g16_sfloat, 2, 2, false, .sfloat, .r16g16_float),
        un(.r16g16b16_sfloat, 3, 2, false, .sfloat, .unknown),
        un(.r16g16b16a16_unorm, 4, 2, false, .unorm, .r16g16b16a16_unorm),
        un(.r16g16b16a16_snorm, 4, 2, false, .snorm, .r16g16b16a16_snorm),
        un(.r16g16b16a16_sfloat, 4, 2, false, .sfloat, .r16g16b16a16_float),
        un(.r32_sfloat, 1, 4, false, .sfloat, .r32_float),
        un(.r32g32_sfloat, 2, 4, false, .sfloat, .r32g32_float),
        un(.r32g32b32_sfloat, 3, 4, false, .sfloat, .r32g32b32_float),
        un(.r32g32b32a32_sfloat, 4, 4, false, .sfloat, .r32g32b32a32_float),
        pk(.b10g11r11_ufloat_pack32, &.{ 11, 11, 10 }, &.{ 0, 1, 2 }, .ufloat, .r11g11b10_float),
        .{ .format = .e5b9g9r9_ufloat_pack32, .layout = .shared_exponent, .suffix = .ufloat, .dxgi = .r9g9b9e5_sharedexp },
        cm(.bc1_rgb_unorm_block, .bc1_rgb, .unorm, .bc1_unorm, .bc1),
        cm(.bc1_rgb_srgb_block, .bc1_rgb, .srgb, .bc1_unorm_srgb, .bc1),
        cm(.bc1_rgba_unorm_block, .bc1_rgba, .unorm, .bc1_unorm, .bc1),
        cm(.bc1_rgba_srgb_block, .bc1_rgba, .srgb, .bc1_unorm_srgb, .bc1),
        cm(.bc2_unorm_block, .bc2, .unorm, .bc2_unorm, .bc2),
        cm(.bc2_srgb_block, .bc2, .srgb, .bc2_unorm_srgb, .bc2),
        cm(.bc3_unorm_block, .bc3, .unorm, .bc3_unorm, .bc3),
        cm(.bc3_srgb_block, .bc3, .srgb, .bc3_unorm_srgb, .bc3),
        cm(.bc4_unorm_block, .bc4, .unorm, .bc4_unorm, .bc4),
        cm(.bc4_snorm_block, .bc4, .snorm, .bc4_snorm, .bc4_snorm),
        cm(.bc5_unorm_block, .bc5, .unorm, .bc5_unorm, .bc5),
        cm(.bc5_snorm_block, .bc5, .snorm, .bc5_snorm, .bc5_snorm),
        cm(.bc6h_ufloat_block, .bc6h, .ufloat, .bc6h_uf16, .bc6),
        cm(.bc6h_sfloat_block, .bc6h, .sfloat, .bc6h_sf16, .bc6),
        cm(.bc7_unorm_block, .bc7, .unorm, .bc7_unorm, .bc7),
        cm(.bc7_srgb_block, .bc7, .srgb, .bc7_unorm_srgb, .bc7),
        cm(.etc2_r8g8b8_unorm_block, .etc2_rgb, .unorm, .unknown, .etc2_rgb),
        cm(.etc2_r8g8b8_srgb_block, .etc2_rgb, .srgb, .unknown, .etc2_rgb),
        cm(.etc2_r8g8b8a1_unorm_block, .etc2_rgba1, .unorm, .unknown, .etc2_rgba1),
        cm(.etc2_r8g8b8a1_srgb_block, .etc2_rgba1, .srgb, .unknown, .etc2_rgba1),
        cm(.etc2_r8g8b8a8_unorm_block, .etc2_rgba, .unorm, .unknown, .etc2_rgba),
        cm(.etc2_r8g8b8a8_srgb_block, .etc2_rgba, .srgb, .unknown, .etc2_rgba),
        cm(.eac_r11_unorm_block, .eac_r11, .unorm, .unknown, .eac_r11),
        cm(.eac_r11_snorm_block, .eac_r11, .snorm, .unknown, .eac_r11_snorm),
        cm(.eac_r11g11_unorm_block, .eac_rg11, .unorm, .unknown, .eac_rg11),
        cm(.eac_r11g11_snorm_block, .eac_rg11, .snorm, .unknown, .eac_rg11_snorm),
    } ++ @as([14 * 3]Info, undefined);

    // ASTC in Vulkan's order of sizes, each LDR, sRGB and HDR
    const sizes = [_][2]u8{ .{ 4, 4 }, .{ 5, 4 }, .{ 5, 5 }, .{ 6, 5 }, .{ 6, 6 }, .{ 8, 5 }, .{ 8, 6 }, .{ 8, 8 }, .{ 10, 5 }, .{ 10, 6 }, .{ 10, 8 }, .{ 10, 10 }, .{ 12, 10 }, .{ 12, 12 } };
    const first = list.len - sizes.len * 3;
    for (sizes, 0..) |size, n| {
        const name = std.fmt.comptimePrint("{d}x{d}", .{ size[0], size[1] });
        const layout: Layout = .{ .compressed = .{ .scheme = .astc, .width = size[0], .height = size[1] } };
        list[first + n * 3] = .{ .format = @field(Format, "astc_" ++ name ++ "_unorm_block"), .layout = layout, .suffix = .unorm, .codec = @field(Codecs, "astc_" ++ name) };
        list[first + n * 3 + 1] = .{ .format = @field(Format, "astc_" ++ name ++ "_srgb_block"), .layout = layout, .suffix = .srgb, .codec = @field(Codecs, "astc_" ++ name) };
        list[first + n * 3 + 2] = .{ .format = @field(Format, "astc_" ++ name ++ "_sfloat_block"), .layout = layout, .suffix = .sfloat, .codec = @field(Codecs, "astc_hdr_" ++ name) };
    }
    const done = list;
    break :blk done;
};

/// What every KTX2 file starts with: «KTX 20», then line ending checks.
pub const identifier = [12]u8{ 0xAB, 'K', 'T', 'X', ' ', '2', '0', 0xBB, '\r', '\n', 0x1A, '\n' };
/// The identifier, header and index, before the level index.
const header_size = 80;

const Supercompression = enum(u32) {
    none = 0,
    basis_lz = 1,
    zstd = 2,
    zlib = 3,
    _,
};

/// Reads the header and the level index, decompressing levels that need it. Call `deinit` on the result.
pub fn parse(allocator: std.mem.Allocator, bytes: []const u8) ParseError!Texture {
    if (bytes.len < header_size or !std.mem.eql(u8, bytes[0..12], &identifier)) return error.InvalidHeader;
    const format: Format = @fromBackingInt(int(u32, bytes, 12));
    const width = int(u32, bytes, 20);
    const height = int(u32, bytes, 24);
    const depth = int(u32, bytes, 28);
    const layers = int(u32, bytes, 32);
    const faces = int(u32, bytes, 36);
    const levels = int(u32, bytes, 40);
    const scheme: Supercompression = @fromBackingInt(int(u32, bytes, 44));
    const dfd_at = int(u32, bytes, 48);
    const dfd_len = int(u32, bytes, 52);

    if (format.info() == null) return error.UnsupportedFormat;
    switch (scheme) {
        .none, .zstd, .zlib => {},
        .basis_lz => return error.UnsupportedFormat,
        _ => return error.InvalidHeader,
    }
    if (faces != 1 and faces != 6) return error.InvalidHeader;
    if (height == 0 and depth != 0) return error.InvalidHeader;
    var d: Description = .{
        .format = format,
        .width = width,
        .height = @max(height, 1),
        .depth = @max(depth, 1),
        // 0 asks for mips to be made at load, but only the top's stored
        .mip_count = @max(levels, 1),
        .array_size = @max(layers, 1),
        .dimension = if (height == 0) .texture1d else if (depth != 0) .texture3d else .texture2d,
        .cube = faces == 6,
    };
    try d.check();
    // The flags byte of the descriptor's model word
    if (dfd_len >= 16 and dfd_at <= bytes.len and bytes.len - dfd_at >= 16) d.premultiplied = bytes[dfd_at + 15] & 1 != 0;

    if ((bytes.len - header_size) / 24 < d.mip_count) return error.TruncatedData;
    var texture: Texture = .{ .description = d, .levels = @splat(&.{}) };
    if (scheme != .none) texture.decompressed = try allocator.alloc(u8, try d.dataSize());
    errdefer texture.deinit(allocator);
    var out_at: usize = 0;
    for (0..d.mip_count) |mip| {
        const entry = header_size + mip * 24;
        const offset = int(u64, bytes, entry);
        const len = int(u64, bytes, entry + 8);
        const size = try d.levelSize(@intCast(mip));
        if (offset > bytes.len or len > bytes.len - offset) return error.TruncatedData;
        const stored = bytes[@intCast(offset)..][0..@intCast(len)];
        if (texture.decompressed) |all| {
            if (int(u64, bytes, entry + 16) != size) return error.InvalidHeader;
            const out = all[out_at..][0..size];
            out_at += size;
            try decompress(allocator, scheme, stored, out);
            texture.levels[mip] = out;
        } else {
            if (len != size) return error.InvalidHeader;
            texture.levels[mip] = stored;
        }
    }
    return texture;
}

fn int(comptime T: type, bytes: []const u8, at: usize) T {
    return std.mem.readInt(T, bytes[at..][0..@sizeOf(T)], .little);
}

/// Exactly `out.len` bytes from `data`.
fn decompress(allocator: std.mem.Allocator, scheme: Supercompression, data: []const u8, out: []u8) ParseError!void {
    var in: std.Io.Reader = .fixed(data);
    if (scheme == .zlib) {
        const window = try allocator.alloc(u8, flate.max_window_len);
        defer allocator.free(window);
        var decompressor: flate.Decompress = .init(&in, .zlib, window);
        decompressor.reader.readSliceAll(out) catch return error.TruncatedData;
        return;
    }
    // A frame's window is at most its size, and the level's
    const window_len: u32 = @intCast(@max(zstd.default_window_len, @min(out.len, 1 << 30)));
    const buffer = try allocator.alloc(u8, window_len + zstd.block_size_max);
    defer allocator.free(buffer);
    var decompressor: zstd.Decompress = .init(&in, buffer, .{ .window_len = window_len });
    decompressor.reader.readSliceAll(out) catch return error.TruncatedData;
}

pub const WriteOptions = struct {
    /// zlib on each level. zstd isn't offered, as Zig has no zstd compressor.
    supercompression: enum { none, zlib } = .none,
};

pub const WriteError = Error || std.Io.Writer.Error || error{OutOfMemory};

/// Writes a KTX2 file of `description` with `data`: every level largest first, as `Texture.levels`
/// has them, `description.dataSize()` bytes in all.
pub fn write(allocator: std.mem.Allocator, writer: *std.Io.Writer, description: Description, data: []const u8, options: WriteOptions) WriteError!void {
    const d = description;
    try d.check();
    const i = d.format.info() orelse return error.UnsupportedFormat;
    if (data.len != try d.dataSize()) return error.InvalidHeader;

    var raw: [max_levels][]const u8 = undefined;
    var at: usize = 0;
    for (raw[0..d.mip_count], 0..) |*level, mip| {
        level.* = data[at..][0..try d.levelSize(@intCast(mip))];
        at += level.len;
    }
    var zipped: [max_levels][]u8 = @splat(&.{});
    defer for (zipped[0..d.mip_count]) |z| allocator.free(z);
    if (options.supercompression == .zlib) {
        const window = try allocator.alloc(u8, flate.max_window_len);
        defer allocator.free(window);
        const compressor = try allocator.create(flate.Compress);
        defer allocator.destroy(compressor);
        for (zipped[0..d.mip_count], raw[0..d.mip_count]) |*z, level| {
            var out: std.Io.Writer.Allocating = try .initCapacity(allocator, level.len / 2 + 64);
            defer out.deinit();
            compressor.* = try .init(&out.writer, window, .zlib, .default);
            try compressor.writer.writeAll(level);
            try compressor.finish();
            z.* = try out.toOwnedSlice();
        }
    }
    var stored = raw;
    if (options.supercompression == .zlib) for (stored[0..d.mip_count], zipped[0..d.mip_count]) |*s, z| {
        s.* = z;
    };

    // The descriptor and the writer's name follow the level index, then levels smallest first
    const dfd_at = header_size + 24 * d.mip_count;
    const dfd_len = dfdSize(i);
    const kvd_at = dfd_at + dfd_len;
    const kvd_len = std.mem.alignForward(u32, 4 + writer_key.len, 4);
    const block_bytes = d.format.block().?.bytes;
    // lcm(block size, 4) apart unless supercompressed
    const alignment: usize = if (options.supercompression == .none) block_bytes * 4 / std.math.gcd(block_bytes, 4) else 1;
    var offsets: [max_levels]usize = undefined;
    var end: usize = kvd_at + kvd_len;
    var mip = d.mip_count;
    while (mip > 0) {
        mip -= 1;
        end = std.mem.alignForwardAnyAlign(usize, end, alignment);
        offsets[mip] = end;
        end += stored[mip].len;
    }

    try writer.writeAll(&identifier);
    const header = [_]u32{
        @backingInt(d.format),
        d.format.typeSize(),
        d.width,
        if (d.dimension == .texture1d) 0 else d.height,
        if (d.dimension == .texture3d) d.depth else 0,
        if (d.array_size > 1) d.array_size else 0,
        if (d.cube) 6 else 1,
        d.mip_count,
        if (options.supercompression == .zlib) @backingInt(Supercompression.zlib) else 0,
        dfd_at,
        dfd_len,
        kvd_at,
        kvd_len,
    };
    for (header) |v| try writer.writeInt(u32, v, .little);
    // No supercompression global data
    try writer.writeInt(u64, 0, .little);
    try writer.writeInt(u64, 0, .little);
    for (0..d.mip_count) |m| {
        try writer.writeInt(u64, offsets[m], .little);
        try writer.writeInt(u64, stored[m].len, .little);
        try writer.writeInt(u64, raw[m].len, .little);
    }
    try writeDfd(writer, i, d.premultiplied);
    try writer.writeInt(u32, writer_key.len, .little);
    try writer.writeAll(writer_key);
    try writer.splatByteAll(0, kvd_len - 4 - writer_key.len);

    var written: usize = kvd_at + kvd_len;
    mip = d.mip_count;
    while (mip > 0) {
        mip -= 1;
        try writer.splatByteAll(0, offsets[mip] - written);
        try writer.writeAll(stored[mip]);
        written = offsets[mip] + stored[mip].len;
    }
}

const writer_key = "KTXwriter\x00texzel\x00";

fn sampleCount(i: Info) u32 {
    return switch (i.layout) {
        .unpacked => |u| u.channels,
        .packed_ => |p| @intCast(p.bits.len),
        .shared_exponent => 6,
        .compressed => |c| @intCast(c.scheme.samples().len),
    };
}

/// The descriptor's size, with its leading total.
fn dfdSize(i: Info) u32 {
    return 4 + 24 + 16 * sampleCount(i);
}

/// The data format descriptor for `i`: one basic block, as dfdutils' createDFD* make them.
fn writeDfd(w: *std.Io.Writer, i: Info, premultiplied: bool) std.Io.Writer.Error!void {
    const n = sampleCount(i);
    try w.writeInt(u32, dfdSize(i), .little);
    // Khronos, basic format; then version 2 and the block's size
    try w.writeInt(u32, 0, .little);
    try w.writeInt(u32, 2 | ((24 + 16 * n) << 16), .little);
    const model: u32 = if (i.layout == .compressed) i.layout.compressed.scheme.model() else 1;
    const transfer: u32 = if (i.suffix == .srgb) 2 else 1;
    // BT.709 primaries
    try w.writeInt(u32, model | (1 << 8) | (transfer << 16) | (@as(u32, @intFromBool(premultiplied)) << 24), .little);
    const dimensions: u32 = if (i.layout == .compressed) (i.layout.compressed.width - 1) | (@as(u32, i.layout.compressed.height - 1) << 8) else 0;
    try w.writeInt(u32, dimensions, .little);
    try w.writeInt(u32, i.format.block().?.bytes, .little);
    try w.writeInt(u32, 0, .little);

    switch (i.layout) {
        .unpacked => |u| for (0..u.channels) |c| {
            const channel: u8 = if (u.bgr and c != 1 and c != 3) @intCast(c ^ 2) else @intCast(c);
            const bits = 8 * @as(u32, u.bytes);
            try sample(w, flagged(channel, i.suffix), bits, @intCast(bits * c), limits(bits, i.suffix));
        },
        .packed_ => |p| {
            var offset: u32 = 0;
            for (p.bits, p.channels) |bits, channel| {
                try sample(w, flagged(channel, i.suffix), bits, offset, limits(bits, i.suffix));
                offset += bits;
            }
        },
        .shared_exponent => for (0..3) |c| {
            // Each mantissa, then the exponent it shares
            try sample(w, @intCast(c), 9, @intCast(9 * c), .{ 0, 8448 });
            try sample(w, @as(u32, @intCast(c)) | exponent, 5, 27, .{ 15, 31 });
        },
        .compressed => |c| for (c.scheme.samples()) |s| {
            const range: [2]u32 = switch (i.suffix) {
                .unorm, .srgb => .{ 0, 0xFFFFFFFF },
                .snorm => .{ 0x80000000, 0x7FFFFFFF },
                .sfloat => .{ @bitCast(@as(f32, -1)), @bitCast(@as(f32, 1)) },
                .ufloat => .{ 0, @bitCast(@as(f32, 1)) },
            };
            try sample(w, flaggedCompressed(s[0], i.suffix), s[2], s[1], range);
        },
    }
}

const linear: u32 = 0x10;
const exponent: u32 = 0x20;
const signed: u32 = 0x40;
const float: u32 = 0x80;

/// A channel with its qualifiers; 3 is alpha, which is 15.
fn flagged(channel: u8, suffix: Suffix) u32 {
    return flaggedCompressed(if (channel == 3) 15 else channel, suffix);
}

fn flaggedCompressed(channel: u8, suffix: Suffix) u32 {
    return @as(u32, channel) | switch (suffix) {
        .unorm => 0,
        .snorm => signed,
        .sfloat => float | signed,
        .ufloat => float,
        // sRGB alpha stays linear
        .srgb => if (channel == 15) linear else 0,
    };
}

/// A channel's lowest and highest values, for uncompressed formats.
fn limits(bits: u32, suffix: Suffix) [2]u32 {
    return switch (suffix) {
        .unorm, .srgb => .{ 0, if (bits >= 32) 0xFFFFFFFF else (@as(u32, 1) << @intCast(bits)) - 1 },
        .snorm => blk: {
            const upper = (@as(u32, 1) << @intCast(bits - 1)) - 1;
            break :blk .{ ~upper +% 1, upper };
        },
        .sfloat => .{ @bitCast(@as(f32, -1)), @bitCast(@as(f32, 1)) },
        .ufloat => .{ 0, @bitCast(@as(f32, 1)) },
    };
}

fn sample(w: *std.Io.Writer, channel: u32, bits: u32, offset: u32, range: [2]u32) std.Io.Writer.Error!void {
    try w.writeInt(u32, offset | ((bits - 1) << 16) | (channel << 24), .little);
    // Sample position
    try w.writeInt(u32, 0, .little);
    try w.writeInt(u32, range[0], .little);
    try w.writeInt(u32, range[1], .little);
}

const testing = std.testing;

/// Writes `d` with each byte of its data set to its index, and parses it back.
fn roundTrip(d: Description, options: WriteOptions, file: *std.Io.Writer.Allocating) !Texture {
    const data = try testing.allocator.alloc(u8, try d.dataSize());
    defer testing.allocator.free(data);
    for (data, 0..) |*b, n| b.* = @truncate(n * 7);
    try write(testing.allocator, &file.writer, d, data, options);
    var t = try parse(testing.allocator, file.written());
    errdefer t.deinit(testing.allocator);
    var at: usize = 0;
    for (t.levels[0..d.mip_count]) |level| {
        try testing.expectEqualSlices(u8, data[at..][0..level.len], level);
        at += level.len;
    }
    try testing.expectEqual(data.len, at);
    return t;
}

test "mips are stored smallest first, each aligned, and found again" {
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    // 3 byte texels, so levels sit 12 bytes apart
    const d: Description = .{ .format = .r8g8b8_unorm, .width = 5, .height = 3, .mip_count = 3 };
    var t = try roundTrip(d, .{}, &file);
    defer t.deinit(testing.allocator);
    try testing.expectEqualDeep(d, t.description);
    const bytes = file.written();
    var previous: u64 = std.math.maxInt(u64);
    for (0..3) |mip| {
        const offset = int(u64, bytes, header_size + mip * 24);
        try testing.expectEqual(0, offset % 12);
        try testing.expect(offset < previous);
        previous = offset;
    }
    // typeSize is a channel's bytes
    try testing.expectEqual(1, int(u32, bytes, 16));
    try testing.expectEqual(Dimensions{ .width = 1, .height = 1 }, d.mipDimensions(2));
}

test "cubes, arrays, volumes and 1D lay out their parts" {
    {
        var file: std.Io.Writer.Allocating = .init(testing.allocator);
        defer file.deinit();
        const d: Description = .{ .format = .bc7_srgb_block, .width = 8, .height = 8, .mip_count = 2, .array_size = 2, .cube = true, .premultiplied = true };
        var t = try roundTrip(d, .{}, &file);
        defer t.deinit(testing.allocator);
        try testing.expectEqualDeep(d, t.description);
        // 12 faces of 4 blocks, then of 1
        try testing.expectEqual(12 * 64, t.levels[0].len);
        try testing.expectEqual(12 * 16, t.levels[1].len);
        try testing.expectEqual(16, (try t.surface(11, 1)).len);
        try testing.expectEqual(t.levels[1][11 * 16 ..].ptr, (try t.surface(11, 1)).ptr);
        try testing.expectError(error.InvalidHeader, t.surface(12, 0));
    }
    {
        var file: std.Io.Writer.Allocating = .init(testing.allocator);
        defer file.deinit();
        const d: Description = .{ .format = .r16g16b16a16_sfloat, .width = 4, .height = 2, .depth = 4, .mip_count = 3, .dimension = .texture3d };
        var t = try roundTrip(d, .{}, &file);
        defer t.deinit(testing.allocator);
        try testing.expectEqualDeep(d, t.description);
        try testing.expectEqual(4 * 2 * 4 * 8, t.levels[0].len);
        try testing.expectEqual(2 * 1 * 2 * 8, t.levels[1].len);
    }
    {
        var file: std.Io.Writer.Allocating = .init(testing.allocator);
        defer file.deinit();
        const d: Description = .{ .format = .r8_unorm, .width = 16, .mip_count = 5, .dimension = .texture1d };
        var t = try roundTrip(d, .{}, &file);
        defer t.deinit(testing.allocator);
        try testing.expectEqualDeep(d, t.description);
        // Height 0 marks 1D
        try testing.expectEqual(0, int(u32, file.written(), 24));
    }
}

test "zlib levels read back" {
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    const d: Description = .{ .format = .astc_6x6_srgb_block, .width = 40, .height = 30, .mip_count = 6 };
    var t = try roundTrip(d, .{ .supercompression = .zlib }, &file);
    defer t.deinit(testing.allocator);
    try testing.expectEqualDeep(d, t.description);
    try testing.expect(t.decompressed != null);
    try testing.expectEqual(3, int(u32, file.written(), 44));
}

test "zstd levels read back" {
    // A 16 by 16 RGBA8 level as `roundTrip` fills it, compressed by python-zstandard
    const frame = try @import("../testing.zig").readResource("files/level_16x16_rgba8.zst");
    defer testing.allocator.free(frame);
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    var plain = try roundTrip(.{ .format = .r8g8b8a8_unorm, .width = 16, .height = 16 }, .{}, &file);
    defer plain.deinit(testing.allocator);
    // Swap the one level for the frame
    const offset: usize = @intCast(int(u64, file.written(), header_size));
    const bytes = try std.mem.concat(testing.allocator, u8, &.{ file.written()[0..offset], frame });
    defer testing.allocator.free(bytes);
    std.mem.writeInt(u32, bytes[44..48], 2, .little);
    std.mem.writeInt(u64, bytes[header_size + 8 ..][0..8], frame.len, .little);
    var t = try parse(testing.allocator, bytes);
    defer t.deinit(testing.allocator);
    try testing.expectEqualSlices(u8, plain.levels[0], t.levels[0]);
}

test "descriptors match dfdutils" {
    const cases = [_]struct { Format, []const u32 }{
        .{ .r8g8b8a8_srgb, &.{ 92, 0, 2 | (88 << 16), 1 | (1 << 8) | (2 << 16), 0, 4, 0, 0x00070000, 0, 0, 255, 0x01070008, 0, 0, 255, 0x02070010, 0, 0, 255, 0x1F070018, 0, 0, 255 } },
        .{ .b8g8r8_unorm, &.{ 76, 0, 2 | (72 << 16), 1 | (1 << 8) | (1 << 16), 0, 3, 0, 0x02070000, 0, 0, 255, 0x01070008, 0, 0, 255, 0x00070010, 0, 0, 255 } },
        .{ .r16g16_sfloat, &.{ 60, 0, 2 | (56 << 16), 1 | (1 << 8) | (1 << 16), 0, 4, 0, 0xC00F0000, 0, 0xBF800000, 0x3F800000, 0xC10F0010, 0, 0xBF800000, 0x3F800000 } },
        .{ .r8_snorm, &.{ 44, 0, 2 | (40 << 16), 1 | (1 << 8) | (1 << 16), 0, 1, 0, 0x40070000, 0, 0xFFFFFF81, 127 } },
        .{ .r5g6b5_unorm_pack16, &.{ 76, 0, 2 | (72 << 16), 1 | (1 << 8) | (1 << 16), 0, 2, 0, 0x02040000, 0, 0, 31, 0x01050005, 0, 0, 63, 0x0004000B, 0, 0, 31 } },
        .{ .e5b9g9r9_ufloat_pack32, &.{ 124, 0, 2 | (120 << 16), 1 | (1 << 8) | (1 << 16), 0, 4, 0, 0x00080000, 0, 0, 8448, 0x2004001B, 0, 15, 31, 0x01080009, 0, 0, 8448, 0x2104001B, 0, 15, 31, 0x02080012, 0, 0, 8448, 0x2204001B, 0, 15, 31 } },
        .{ .bc3_srgb_block, &.{ 60, 0, 2 | (56 << 16), 130 | (1 << 8) | (2 << 16), 0x0303, 16, 0, 0x1F3F0000, 0, 0, 0xFFFFFFFF, 0x003F0040, 0, 0, 0xFFFFFFFF } },
        .{ .eac_r11_snorm_block, &.{ 44, 0, 2 | (40 << 16), 161 | (1 << 8) | (1 << 16), 0x0303, 8, 0, 0x403F0000, 0, 0x80000000, 0x7FFFFFFF } },
        .{ .astc_10x6_sfloat_block, &.{ 44, 0, 2 | (40 << 16), 162 | (1 << 8) | (1 << 16), 0x0509, 16, 0, 0xC07F0000, 0, 0xBF800000, 0x3F800000 } },
    };
    for (cases) |case| {
        var out: std.Io.Writer.Allocating = .init(testing.allocator);
        defer out.deinit();
        try writeDfd(&out.writer, case[0].info().?, false);
        try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(case[1]), out.written());
    }
}

test "every format has one entry, and the DXGI ones go both ways" {
    for (infos, 0..) |a, n| for (infos[n + 1 ..]) |b| try testing.expect(a.format != b.format);
    for (infos) |i| {
        try testing.expect(i.format.block() != null);
        if (i.dxgi != .unknown) try testing.expectEqual(i.dxgi, Format.fromDxgi(i.dxgi).?.toDxgi().?);
        if (i.layout == .compressed) try testing.expect(i.codec != null);
    }
    try testing.expectEqual(Format.bc1_rgba_unorm_block, Format.fromDxgi(.bc1_typeless).?);
    try testing.expectEqual(null, Format.fromDxgi(.yuy2));
}

test "surfaces decode like their blocks do" {
    const texzel = @import("../texzel.zig");
    const read = @import("../testing.zig").readResource;
    const dims: Dimensions = .{ .width = 512, .height = 512 };
    inline for (.{ .{ "ziggy.astc6x5", Format.astc_6x5_unorm_block, Codecs.astc_6x5 }, .{ "ziggy.bc7", Format.bc7_unorm_block, Codecs.bc7 } }) |case| {
        const blocks = try read(case[0]);
        defer testing.allocator.free(blocks);
        const image = try decodeSurface(testing.allocator, texels.RGBA8U, case[1], dims, blocks);
        defer image.deinit();
        const direct = try texzel.decode(testing.allocator, case[2], texels.RGBA8U, dims, blocks, .{});
        defer direct.deinit();
        try testing.expectEqualSlices(u8, direct.asBuffer(), image.asBuffer());
    }

    // BC1 without alpha: its transparent black is plain black
    const block = [_]u8{ 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF };
    const rgb = try decodeSurface(testing.allocator, texels.RGBA8U, .bc1_rgb_unorm_block, .{ .width = 4, .height = 4 }, &block);
    defer rgb.deinit();
    try testing.expectEqual(texels.RGBA8U{ .r = 0, .g = 0, .b = 0, .a = 255 }, rgb.data[0]);

    // B5G6R5 has blue on top, and B8G8R8 is in memory order
    const b5g6r5 = try decodeSurface(testing.allocator, texels.RGBA8U, .b5g6r5_unorm_pack16, .{ .width = 2, .height = 1 }, &.{ 0x1F, 0x00, 0x00, 0xF8 });
    defer b5g6r5.deinit();
    try testing.expectEqualSlices(texels.RGBA8U, &.{ .{ .r = 255 }, .{ .b = 255 } }, b5g6r5.data);
    const bgr = try decodeSurface(testing.allocator, texels.RGBA8U, .b8g8r8_srgb, .{ .width = 1, .height = 1 }, &.{ 1, 2, 3 });
    defer bgr.deinit();
    try testing.expectEqual(texels.RGBA8U{ .r = 3, .g = 2, .b = 1 }, bgr.data[0]);

    try testing.expectError(error.TruncatedData, decodeSurface(testing.allocator, texels.RGBA8U, .r8g8b8_unorm, .{ .width = 2, .height = 1 }, &.{ 1, 2, 3 }));
}

test "files that aren't whole, aren't KTX2 or hold Basis are refused" {
    var file: std.Io.Writer.Allocating = .init(testing.allocator);
    defer file.deinit();
    var t = try roundTrip(.{ .format = .bc1_rgb_unorm_block, .width = 8, .height = 8, .mip_count = 2 }, .{}, &file);
    t.deinit(testing.allocator);
    const bytes = file.written();
    // The data's last, so any cut short of it is noticed
    for (0..bytes.len) |len| {
        if (parse(testing.allocator, bytes[0..len])) |cut| {
            var c = cut;
            c.deinit(testing.allocator);
            return error.TestUnexpectedResult;
        } else |_| {}
    }
    const wrong = try testing.allocator.dupe(u8, bytes);
    defer testing.allocator.free(wrong);
    wrong[1] = 'X';
    try testing.expectError(error.InvalidHeader, parse(testing.allocator, wrong));
    wrong[1] = 'K';
    std.mem.writeInt(u32, wrong[44..48], 1, .little);
    try testing.expectError(error.UnsupportedFormat, parse(testing.allocator, wrong));
    std.mem.writeInt(u32, wrong[44..48], 0, .little);
    std.mem.writeInt(u32, wrong[12..16], 0, .little);
    try testing.expectError(error.UnsupportedFormat, parse(testing.allocator, wrong));
    // More mips than the size allows
    try testing.expectError(error.InvalidHeader, write(testing.allocator, &file.writer, .{ .format = .r8_unorm, .width = 4, .height = 4, .mip_count = 4 }, &.{}, .{}));
}

test "every format decodes" {
    const zeros: [16 * 16]u8 = @splat(0);
    for (infos) |i| {
        const image = try decodeSurface(testing.allocator, texels.RGBA32F, i.format, .{ .width = 4, .height = 4 }, &zeros);
        image.deinit();
    }
}

//! Texture formats: size, texel layout, codec, and Vulkan and DXGI numbers.

const std = @import("std");

const Codecs = @import("../codecs.zig").Codecs;
const Dimensions = @import("Dimensions.zig");
const dxgi = @import("dxgi.zig");
const pf = @import("../pixel_formats.zig");

/// What a channel's bits mean.
pub const Numeric = enum { unorm, snorm, uint, sint, srgb, sfloat, ufloat };

/// How a format's texels are laid out in memory.
pub const Layout = union(enum) {
    /// Whole bytes per channel. Channels in memory order: `r`, `g`, `b`, `a`, or `x` for padding
    unpacked: struct { channels: []const u8, bytes: u8 },
    /// Channels from bit 0 up, and each one's bits
    packed_: struct { channels: []const u8, bits: []const u8 },
    /// E5B9G9R9
    shared_exponent,
    /// Blocks of texels: compressed ones, 4:2:2 pairs, or texels this only sizes, like depth
    blocks: struct { width: u8, height: u8, bytes: u8 },
};

pub const Info = struct {
    layout: Layout,
    numeric: Numeric,
    /// `VkFormat`, 0 for none
    vulkan: u32 = 0,
    dxgi: dxgi.Format = .unknown,
    /// For block compressed formats
    codec: ?Codecs = null,
};

/// Texels and bytes per block, 1 by 1 for uncompressed formats.
pub const Block = struct { width: u8, height: u8, bytes: u8 };

/// Named like Vulkan's: packed ones top bits first, block ones without `_block`.
/// Numbers are stable, as the C API and files use them: new formats go at the end with the next one.
/// 0 is kept for no format.
pub const Format = enum(u8) {
    r8_unorm = 1,
    r8_snorm = 2,
    r8_uint = 3,
    r8_sint = 4,
    r8_srgb = 5,
    r8g8_unorm = 6,
    r8g8_snorm = 7,
    r8g8_uint = 8,
    r8g8_sint = 9,
    r8g8_srgb = 10,
    r8g8b8_unorm = 11,
    r8g8b8_snorm = 12,
    r8g8b8_srgb = 13,
    b8g8r8_unorm = 14,
    b8g8r8_srgb = 15,
    r8g8b8a8_unorm = 16,
    r8g8b8a8_snorm = 17,
    r8g8b8a8_uint = 18,
    r8g8b8a8_sint = 19,
    r8g8b8a8_srgb = 20,
    b8g8r8a8_unorm = 21,
    b8g8r8a8_srgb = 22,
    b8g8r8x8_unorm = 23,
    b8g8r8x8_srgb = 24,
    a8_unorm = 25,
    r16_unorm = 26,
    r16_snorm = 27,
    r16_uint = 28,
    r16_sint = 29,
    r16_sfloat = 30,
    r16g16_unorm = 31,
    r16g16_snorm = 32,
    r16g16_uint = 33,
    r16g16_sint = 34,
    r16g16_sfloat = 35,
    r16g16b16_sfloat = 36,
    r16g16b16a16_unorm = 37,
    r16g16b16a16_snorm = 38,
    r16g16b16a16_uint = 39,
    r16g16b16a16_sint = 40,
    r16g16b16a16_sfloat = 41,
    r32_uint = 42,
    r32_sint = 43,
    r32_sfloat = 44,
    r32g32_uint = 45,
    r32g32_sint = 46,
    r32g32_sfloat = 47,
    r32g32b32_uint = 48,
    r32g32b32_sint = 49,
    r32g32b32_sfloat = 50,
    r32g32b32a32_uint = 51,
    r32g32b32a32_sint = 52,
    r32g32b32a32_sfloat = 53,
    r4g4b4a4_unorm = 54,
    b4g4r4a4_unorm = 55,
    a4r4g4b4_unorm = 56,
    r5g6b5_unorm = 57,
    b5g6r5_unorm = 58,
    r5g5b5a1_unorm = 59,
    b5g5r5a1_unorm = 60,
    a1r5g5b5_unorm = 61,
    a2b10g10r10_unorm = 62,
    a2b10g10r10_uint = 63,
    b10g11r11_ufloat = 64,
    e5b9g9r9_ufloat = 65,
    d16_unorm = 66,
    d32_sfloat = 67,
    d24_unorm_s8_uint = 68,
    d32_sfloat_s8_uint = 69,
    r10g10b10_xr_bias_a2_unorm = 70,
    r8g8_b8g8_unorm = 71,
    g8r8_g8b8_unorm = 72,
    yuy2 = 73,
    y210 = 74,
    y216 = 75,
    ayuv = 76,
    y410 = 77,
    y416 = 78,
    ai44 = 79,
    ia44 = 80,
    p8 = 81,
    a8p8 = 82,
    // BC1 with alpha first, as DXGI's BC1 has it
    bc1_rgba_unorm = 83,
    bc1_rgba_srgb = 84,
    bc1_rgb_unorm = 85,
    bc1_rgb_srgb = 86,
    bc2_unorm = 87,
    bc2_srgb = 88,
    bc3_unorm = 89,
    bc3_srgb = 90,
    bc4_unorm = 91,
    bc4_snorm = 92,
    bc5_unorm = 93,
    bc5_snorm = 94,
    bc6h_ufloat = 95,
    bc6h_sfloat = 96,
    bc7_unorm = 97,
    bc7_srgb = 98,
    etc2_r8g8b8_unorm = 99,
    etc2_r8g8b8_srgb = 100,
    etc2_r8g8b8a1_unorm = 101,
    etc2_r8g8b8a1_srgb = 102,
    etc2_r8g8b8a8_unorm = 103,
    etc2_r8g8b8a8_srgb = 104,
    eac_r11_unorm = 105,
    eac_r11_snorm = 106,
    eac_r11g11_unorm = 107,
    eac_r11g11_snorm = 108,
    astc_4x4_unorm = 109,
    astc_4x4_srgb = 110,
    astc_4x4_sfloat = 111,
    astc_5x4_unorm = 112,
    astc_5x4_srgb = 113,
    astc_5x4_sfloat = 114,
    astc_5x5_unorm = 115,
    astc_5x5_srgb = 116,
    astc_5x5_sfloat = 117,
    astc_6x5_unorm = 118,
    astc_6x5_srgb = 119,
    astc_6x5_sfloat = 120,
    astc_6x6_unorm = 121,
    astc_6x6_srgb = 122,
    astc_6x6_sfloat = 123,
    astc_8x5_unorm = 124,
    astc_8x5_srgb = 125,
    astc_8x5_sfloat = 126,
    astc_8x6_unorm = 127,
    astc_8x6_srgb = 128,
    astc_8x6_sfloat = 129,
    astc_8x8_unorm = 130,
    astc_8x8_srgb = 131,
    astc_8x8_sfloat = 132,
    astc_10x5_unorm = 133,
    astc_10x5_srgb = 134,
    astc_10x5_sfloat = 135,
    astc_10x6_unorm = 136,
    astc_10x6_srgb = 137,
    astc_10x6_sfloat = 138,
    astc_10x8_unorm = 139,
    astc_10x8_srgb = 140,
    astc_10x8_sfloat = 141,
    astc_10x10_unorm = 142,
    astc_10x10_srgb = 143,
    astc_10x10_sfloat = 144,
    astc_12x10_unorm = 145,
    astc_12x10_srgb = 146,
    astc_12x10_sfloat = 147,
    astc_12x12_unorm = 148,
    astc_12x12_srgb = 149,
    astc_12x12_sfloat = 150,

    pub fn info(format: Format) Info {
        return switch (format) {
            .r8_unorm => un("r", 1, .unorm, 9, .r8_unorm),
            .r8_snorm => un("r", 1, .snorm, 10, .r8_snorm),
            .r8_uint => un("r", 1, .uint, 13, .r8_uint),
            .r8_sint => un("r", 1, .sint, 14, .r8_sint),
            .r8_srgb => un("r", 1, .srgb, 15, .unknown),
            .r8g8_unorm => un("rg", 1, .unorm, 16, .r8g8_unorm),
            .r8g8_snorm => un("rg", 1, .snorm, 17, .r8g8_snorm),
            .r8g8_uint => un("rg", 1, .uint, 20, .r8g8_uint),
            .r8g8_sint => un("rg", 1, .sint, 21, .r8g8_sint),
            .r8g8_srgb => un("rg", 1, .srgb, 22, .unknown),
            .r8g8b8_unorm => un("rgb", 1, .unorm, 23, .unknown),
            .r8g8b8_snorm => un("rgb", 1, .snorm, 24, .unknown),
            .r8g8b8_srgb => un("rgb", 1, .srgb, 29, .unknown),
            .b8g8r8_unorm => un("bgr", 1, .unorm, 30, .unknown),
            .b8g8r8_srgb => un("bgr", 1, .srgb, 36, .unknown),
            .r8g8b8a8_unorm => un("rgba", 1, .unorm, 37, .r8g8b8a8_unorm),
            .r8g8b8a8_snorm => un("rgba", 1, .snorm, 38, .r8g8b8a8_snorm),
            .r8g8b8a8_uint => un("rgba", 1, .uint, 41, .r8g8b8a8_uint),
            .r8g8b8a8_sint => un("rgba", 1, .sint, 42, .r8g8b8a8_sint),
            .r8g8b8a8_srgb => un("rgba", 1, .srgb, 43, .r8g8b8a8_unorm_srgb),
            .b8g8r8a8_unorm => un("bgra", 1, .unorm, 44, .b8g8r8a8_unorm),
            .b8g8r8a8_srgb => un("bgra", 1, .srgb, 50, .b8g8r8a8_unorm_srgb),
            .b8g8r8x8_unorm => un("bgrx", 1, .unorm, 0, .b8g8r8x8_unorm),
            .b8g8r8x8_srgb => un("bgrx", 1, .srgb, 0, .b8g8r8x8_unorm_srgb),
            .a8_unorm => un("a", 1, .unorm, 1000470001, .a8_unorm),
            .r16_unorm => un("r", 2, .unorm, 70, .r16_unorm),
            .r16_snorm => un("r", 2, .snorm, 71, .r16_snorm),
            .r16_uint => un("r", 2, .uint, 74, .r16_uint),
            .r16_sint => un("r", 2, .sint, 75, .r16_sint),
            .r16_sfloat => un("r", 2, .sfloat, 76, .r16_float),
            .r16g16_unorm => un("rg", 2, .unorm, 77, .r16g16_unorm),
            .r16g16_snorm => un("rg", 2, .snorm, 78, .r16g16_snorm),
            .r16g16_uint => un("rg", 2, .uint, 81, .r16g16_uint),
            .r16g16_sint => un("rg", 2, .sint, 82, .r16g16_sint),
            .r16g16_sfloat => un("rg", 2, .sfloat, 83, .r16g16_float),
            .r16g16b16_sfloat => un("rgb", 2, .sfloat, 90, .unknown),
            .r16g16b16a16_unorm => un("rgba", 2, .unorm, 91, .r16g16b16a16_unorm),
            .r16g16b16a16_snorm => un("rgba", 2, .snorm, 92, .r16g16b16a16_snorm),
            .r16g16b16a16_uint => un("rgba", 2, .uint, 95, .r16g16b16a16_uint),
            .r16g16b16a16_sint => un("rgba", 2, .sint, 96, .r16g16b16a16_sint),
            .r16g16b16a16_sfloat => un("rgba", 2, .sfloat, 97, .r16g16b16a16_float),
            .r32_uint => un("r", 4, .uint, 98, .r32_uint),
            .r32_sint => un("r", 4, .sint, 99, .r32_sint),
            .r32_sfloat => un("r", 4, .sfloat, 100, .r32_float),
            .r32g32_uint => un("rg", 4, .uint, 101, .r32g32_uint),
            .r32g32_sint => un("rg", 4, .sint, 102, .r32g32_sint),
            .r32g32_sfloat => un("rg", 4, .sfloat, 103, .r32g32_float),
            .r32g32b32_uint => un("rgb", 4, .uint, 104, .r32g32b32_uint),
            .r32g32b32_sint => un("rgb", 4, .sint, 105, .r32g32b32_sint),
            .r32g32b32_sfloat => un("rgb", 4, .sfloat, 106, .r32g32b32_float),
            .r32g32b32a32_uint => un("rgba", 4, .uint, 107, .r32g32b32a32_uint),
            .r32g32b32a32_sint => un("rgba", 4, .sint, 108, .r32g32b32a32_sint),
            .r32g32b32a32_sfloat => un("rgba", 4, .sfloat, 109, .r32g32b32a32_float),
            .r4g4b4a4_unorm => pk("abgr", &.{ 4, 4, 4, 4 }, .unorm, 2, .unknown),
            .b4g4r4a4_unorm => pk("argb", &.{ 4, 4, 4, 4 }, .unorm, 3, .unknown),
            .a4r4g4b4_unorm => pk("bgra", &.{ 4, 4, 4, 4 }, .unorm, 1000340000, .b4g4r4a4_unorm),
            .r5g6b5_unorm => pk("bgr", &.{ 5, 6, 5 }, .unorm, 4, .b5g6r5_unorm),
            .b5g6r5_unorm => pk("rgb", &.{ 5, 6, 5 }, .unorm, 5, .unknown),
            .r5g5b5a1_unorm => pk("abgr", &.{ 1, 5, 5, 5 }, .unorm, 6, .unknown),
            .b5g5r5a1_unorm => pk("argb", &.{ 1, 5, 5, 5 }, .unorm, 7, .unknown),
            .a1r5g5b5_unorm => pk("bgra", &.{ 5, 5, 5, 1 }, .unorm, 8, .b5g5r5a1_unorm),
            .a2b10g10r10_unorm => pk("rgba", &.{ 10, 10, 10, 2 }, .unorm, 64, .r10g10b10a2_unorm),
            .a2b10g10r10_uint => pk("rgba", &.{ 10, 10, 10, 2 }, .uint, 68, .r10g10b10a2_uint),
            .b10g11r11_ufloat => pk("rgb", &.{ 11, 11, 10 }, .ufloat, 122, .r11g11b10_float),
            .e5b9g9r9_ufloat => .{ .layout = .shared_exponent, .numeric = .ufloat, .vulkan = 123, .dxgi = .r9g9b9e5_sharedexp },
            // Depth with stencil has no Vulkan layout to copy, so neither has a number here
            .d16_unorm => other(1, 2, .unorm, 124, .d16_unorm),
            .d32_sfloat => other(1, 4, .sfloat, 126, .d32_float),
            .d24_unorm_s8_uint => other(1, 4, .unorm, 0, .d24_unorm_s8_uint),
            .d32_sfloat_s8_uint => other(1, 8, .sfloat, 0, .d32_float_s8x24_uint),
            .r10g10b10_xr_bias_a2_unorm => other(1, 4, .unorm, 0, .r10g10b10_xr_bias_a2_unorm),
            .r8g8_b8g8_unorm => other(2, 4, .unorm, 0, .r8g8_b8g8_unorm),
            .g8r8_g8b8_unorm => other(2, 4, .unorm, 0, .g8r8_g8b8_unorm),
            .yuy2 => other(2, 4, .unorm, 0, .yuy2),
            .y210 => other(2, 8, .unorm, 0, .y210),
            .y216 => other(2, 8, .unorm, 0, .y216),
            .ayuv => other(1, 4, .unorm, 0, .ayuv),
            .y410 => other(1, 4, .unorm, 0, .y410),
            .y416 => other(1, 8, .unorm, 0, .y416),
            .ai44 => other(1, 1, .unorm, 0, .ai44),
            .ia44 => other(1, 1, .unorm, 0, .ia44),
            .p8 => other(1, 1, .unorm, 0, .p8),
            .a8p8 => other(1, 2, .unorm, 0, .a8p8),
            .bc1_rgba_unorm => bc(8, .unorm, 133, .bc1_unorm, .bc1),
            .bc1_rgba_srgb => bc(8, .srgb, 134, .bc1_unorm_srgb, .bc1),
            .bc1_rgb_unorm => bc(8, .unorm, 131, .bc1_unorm, .bc1),
            .bc1_rgb_srgb => bc(8, .srgb, 132, .bc1_unorm_srgb, .bc1),
            .bc2_unorm => bc(16, .unorm, 135, .bc2_unorm, .bc2),
            .bc2_srgb => bc(16, .srgb, 136, .bc2_unorm_srgb, .bc2),
            .bc3_unorm => bc(16, .unorm, 137, .bc3_unorm, .bc3),
            .bc3_srgb => bc(16, .srgb, 138, .bc3_unorm_srgb, .bc3),
            .bc4_unorm => bc(8, .unorm, 139, .bc4_unorm, .bc4),
            .bc4_snorm => bc(8, .snorm, 140, .bc4_snorm, .bc4_snorm),
            .bc5_unorm => bc(16, .unorm, 141, .bc5_unorm, .bc5),
            .bc5_snorm => bc(16, .snorm, 142, .bc5_snorm, .bc5_snorm),
            .bc6h_ufloat => bc(16, .ufloat, 143, .bc6h_uf16, .bc6),
            .bc6h_sfloat => bc(16, .sfloat, 144, .bc6h_sf16, .bc6),
            .bc7_unorm => bc(16, .unorm, 145, .bc7_unorm, .bc7),
            .bc7_srgb => bc(16, .srgb, 146, .bc7_unorm_srgb, .bc7),
            .etc2_r8g8b8_unorm => bc(8, .unorm, 147, .unknown, .etc2_rgb),
            .etc2_r8g8b8_srgb => bc(8, .srgb, 148, .unknown, .etc2_rgb),
            .etc2_r8g8b8a1_unorm => bc(8, .unorm, 149, .unknown, .etc2_rgba1),
            .etc2_r8g8b8a1_srgb => bc(8, .srgb, 150, .unknown, .etc2_rgba1),
            .etc2_r8g8b8a8_unorm => bc(16, .unorm, 151, .unknown, .etc2_rgba),
            .etc2_r8g8b8a8_srgb => bc(16, .srgb, 152, .unknown, .etc2_rgba),
            .eac_r11_unorm => bc(8, .unorm, 153, .unknown, .eac_r11),
            .eac_r11_snorm => bc(8, .snorm, 154, .unknown, .eac_r11_snorm),
            .eac_r11g11_unorm => bc(16, .unorm, 155, .unknown, .eac_rg11),
            .eac_r11g11_snorm => bc(16, .snorm, 156, .unknown, .eac_rg11_snorm),
            inline else => |f| comptime astc(f),
        };
    }

    pub fn block(format: Format) Block {
        return switch (format.info().layout) {
            .unpacked => |u| .{ .width = 1, .height = 1, .bytes = @intCast(u.channels.len * u.bytes) },
            .packed_ => |p| blk: {
                var bits: u8 = 0;
                for (p.bits) |b| bits += b;
                break :blk .{ .width = 1, .height = 1, .bytes = bits / 8 };
            },
            .shared_exponent => .{ .width = 1, .height = 1, .bytes = 4 },
            .blocks => |b| .{ .width = b.width, .height = b.height, .bytes = b.bytes },
        };
    }

    /// Block compressed, with a codec.
    pub fn isCompressed(format: Format) bool {
        return format.info().codec != null;
    }

    pub fn isSrgb(format: Format) bool {
        return format.info().numeric == .srgb;
    }

    /// The codec for a block compressed format, or null.
    pub fn codec(format: Format) ?Codecs {
        return format.info().codec;
    }

    /// The DXGI format with the same bytes, or null. BC1 without alpha is DXGI's BC1.
    pub fn toDxgi(format: Format) ?dxgi.Format {
        const d = format.info().dxgi;
        return if (d == .unknown) null else d;
    }

    /// The format matching a DXGI one, or null. Typeless is unorm or float, and BC1 has alpha.
    pub fn fromDxgi(d: dxgi.Format) ?Format {
        const plain: dxgi.Format = switch (d) {
            .r32g32b32a32_typeless => .r32g32b32a32_float,
            .r32g32b32_typeless => .r32g32b32_float,
            .r16g16b16a16_typeless => .r16g16b16a16_float,
            .r32g32_typeless => .r32g32_float,
            .r32g8x24_typeless, .r32_float_x8x24_typeless, .x32_typeless_g8x24_uint => .d32_float_s8x24_uint,
            .r10g10b10a2_typeless => .r10g10b10a2_unorm,
            .r8g8b8a8_typeless => .r8g8b8a8_unorm,
            .r16g16_typeless => .r16g16_float,
            .r32_typeless => .r32_float,
            .r24g8_typeless, .r24_unorm_x8_typeless, .x24_typeless_g8_uint => .d24_unorm_s8_uint,
            .r8g8_typeless => .r8g8_unorm,
            .r16_typeless => .r16_float,
            .r8_typeless => .r8_unorm,
            .bc1_typeless => .bc1_unorm,
            .bc2_typeless => .bc2_unorm,
            .bc3_typeless => .bc3_unorm,
            .bc4_typeless => .bc4_unorm,
            .bc5_typeless => .bc5_unorm,
            .b8g8r8a8_typeless => .b8g8r8a8_unorm,
            .b8g8r8x8_typeless => .b8g8r8x8_unorm,
            .bc6h_typeless => .bc6h_uf16,
            .bc7_typeless => .bc7_unorm,
            else => d,
        };
        if (plain == .unknown) return null;
        for (std.enums.values(Format)) |f| if (f.info().dxgi == plain) return f;
        return null;
    }

    /// `VkFormat`, or null.
    pub fn toVulkan(format: Format) ?u32 {
        const v = format.info().vulkan;
        return if (v == 0) null else v;
    }

    pub fn fromVulkan(v: u32) ?Format {
        if (v == 0) return null;
        for (std.enums.values(Format)) |f| if (f.info().vulkan == v) return f;
        return null;
    }

    /// Bytes in a row of blocks or texels, and how many rows in a depth slice, for `dimensions`.
    pub fn pitch(format: Format, dimensions: Dimensions) struct { row: usize, rows: usize } {
        const b = format.block();
        const w: usize = @max(dimensions.width, 1);
        const h: usize = @max(dimensions.height, 1);
        return .{ .row = (w + b.width - 1) / b.width * b.bytes, .rows = (h + b.height - 1) / b.height };
    }

    /// Bytes in an image of `dimensions`, every depth slice.
    pub fn imageSize(format: Format, dimensions: Dimensions) usize {
        const p = format.pitch(dimensions);
        return p.row * p.rows * @max(dimensions.depth, 1);
    }

    /// The texel struct of an uncompressed format, or null for formats that only size.
    pub fn Texel(comptime format: Format) ?type {
        return switch (format) {
            .r8_unorm, .r8_srgb => pf.R8U,
            .r8_snorm => pf.R8S,
            .r8g8_unorm, .r8g8_srgb => pf.RG8U,
            .r8g8_snorm => pf.RG8S,
            .r8g8b8_unorm, .r8g8b8_srgb => pf.RGB8U,
            .r8g8b8_snorm => pf.RGB8S,
            .b8g8r8_unorm, .b8g8r8_srgb => pf.BGR8U,
            .r8g8b8a8_unorm, .r8g8b8a8_srgb => pf.RGBA8U,
            .r8g8b8a8_snorm => pf.RGBA8S,
            .b8g8r8a8_unorm, .b8g8r8a8_srgb => pf.BGRA8U,
            // Alpha comes out as the target's default
            .b8g8r8x8_unorm, .b8g8r8x8_srgb => pf.BGRX8U,
            .a8_unorm => pf.A8U,
            .r16_unorm => pf.R16U,
            .r16_snorm => pf.R16S,
            .r16_sfloat => pf.R16F,
            .r16g16_unorm => pf.RG16U,
            .r16g16_snorm => pf.RG16S,
            .r16g16_sfloat => pf.RG16F,
            .r16g16b16_sfloat => pf.RGB16F,
            .r16g16b16a16_unorm => pf.RGBA16U,
            .r16g16b16a16_snorm => pf.RGBA16S,
            .r16g16b16a16_sfloat => pf.RGBA16F,
            .r32_sfloat => pf.R32F,
            .r32g32_sfloat => pf.RG32F,
            .r32g32b32_sfloat => pf.RGB32F,
            .r32g32b32a32_sfloat => pf.RGBA32F,
            .r4g4b4a4_unorm => pf.R4G4B4A4U,
            .b4g4r4a4_unorm => pf.B4G4R4A4U,
            .a4r4g4b4_unorm => pf.A4R4G4B4U,
            .r5g6b5_unorm => pf.R5G6B5U,
            .b5g6r5_unorm => pf.B5G6R5U,
            .r5g5b5a1_unorm => pf.R5G5B5A1U,
            .b5g5r5a1_unorm => pf.B5G5R5A1U,
            .a1r5g5b5_unorm => pf.A1R5G5B5U,
            .a2b10g10r10_unorm => pf.A2B10G10R10U,
            .b10g11r11_ufloat => pf.B10G11R11F,
            .e5b9g9r9_ufloat => pf.E5B9G9R9F,
            else => null,
        };
    }
};

fn un(channels: []const u8, bytes: u8, numeric: Numeric, vulkan: u32, d: dxgi.Format) Info {
    return .{ .layout = .{ .unpacked = .{ .channels = channels, .bytes = bytes } }, .numeric = numeric, .vulkan = vulkan, .dxgi = d };
}

fn pk(channels: []const u8, bits: []const u8, numeric: Numeric, vulkan: u32, d: dxgi.Format) Info {
    return .{ .layout = .{ .packed_ = .{ .channels = channels, .bits = bits } }, .numeric = numeric, .vulkan = vulkan, .dxgi = d };
}

fn other(width: u8, bytes: u8, numeric: Numeric, vulkan: u32, d: dxgi.Format) Info {
    return .{ .layout = .{ .blocks = .{ .width = width, .height = 1, .bytes = bytes } }, .numeric = numeric, .vulkan = vulkan, .dxgi = d };
}

fn bc(bytes: u8, numeric: Numeric, vulkan: u32, d: dxgi.Format, c: Codecs) Info {
    return .{ .layout = .{ .blocks = .{ .width = 4, .height = 4, .bytes = bytes } }, .numeric = numeric, .vulkan = vulkan, .dxgi = d, .codec = c };
}

/// ASTC sizes in Vulkan's order.
const astc_sizes = [_]struct { []const u8, u8, u8 }{
    .{ "4x4", 4, 4 },   .{ "5x4", 5, 4 },     .{ "5x5", 5, 5 },     .{ "6x5", 6, 5 },     .{ "6x6", 6, 6 },
    .{ "8x5", 8, 5 },   .{ "8x6", 8, 6 },     .{ "8x8", 8, 8 },     .{ "10x5", 10, 5 },   .{ "10x6", 10, 6 },
    .{ "10x8", 10, 8 }, .{ "10x10", 10, 10 }, .{ "12x10", 12, 10 }, .{ "12x12", 12, 12 },
};

/// An ASTC format's info, from its name.
fn astc(comptime format: Format) Info {
    @setEvalBranchQuota(20_000);
    const name = @tagName(format);
    for (astc_sizes, 0..) |size, n| {
        const dims, const width, const height = size;
        const numeric: Numeric = for ([_]Numeric{ .unorm, .srgb, .sfloat }) |s| {
            if (std.mem.eql(u8, name, "astc_" ++ dims ++ "_" ++ @tagName(s))) break s;
        } else continue;
        const layout: Layout = .{ .blocks = .{ .width = width, .height = height, .bytes = 16 } };
        return .{
            .layout = layout,
            .numeric = numeric,
            .vulkan = switch (numeric) {
                .unorm => 157 + 2 * n,
                .srgb => 158 + 2 * n,
                else => 1000066000 + n,
            },
            .codec = @field(Codecs, (if (numeric == .sfloat) "astc_hdr_" else "astc_") ++ dims),
        };
    }
    @compileError("no info for " ++ name);
}

const testing = std.testing;

test "every format sizes, its texel matches, and its numbers go both ways" {
    for (std.enums.values(Format)) |f| {
        const i = f.info();
        try testing.expect(f.block().bytes > 0);
        if (i.vulkan != 0) try testing.expectEqual(f, Format.fromVulkan(i.vulkan).?);
        // BC1 without alpha comes back with it
        if (i.dxgi != .unknown and f != .bc1_rgb_unorm and f != .bc1_rgb_srgb) try testing.expectEqual(f, Format.fromDxgi(i.dxgi).?);
    }
    inline for (comptime std.enums.values(Format)) |f| {
        if (comptime f.Texel()) |T| {
            try testing.expectEqual(f.block().bytes, @sizeOf(T));
            try expectTexelMatches(f, T);
        }
    }
    try testing.expectEqual(Format.bc1_rgba_unorm, Format.fromDxgi(.bc1_typeless).?);
    try testing.expectEqual(Format.r16_sfloat, Format.fromDxgi(.r16_typeless).?);
    try testing.expectEqual(null, Format.fromDxgi(.nv12));
    try testing.expectEqual(Format.astc_10x6_sfloat, Format.fromVulkan(1000066009).?);
    try testing.expectEqual(Format.astc_12x12_srgb, Format.fromVulkan(184).?);
}

/// `T`'s fields are the layout's channels, in its order, each as wide and of the kind its numbers say.
fn expectTexelMatches(comptime f: Format, comptime T: type) !void {
    // Packed floats convert through their own code
    if (@hasDecl(T, "Unpacked")) return;
    const i = comptime f.info();
    const names = @typeInfo(T).@"struct".field_names;
    const types = @typeInfo(T).@"struct".field_types;
    const channels: []const u8, const bits: [4]u8 = comptime switch (i.layout) {
        .unpacked => |u| .{ u.channels, @as([4]u8, @splat(u.bytes * 8)) },
        .packed_ => |p| blk: {
            var b: [4]u8 = @splat(0);
            for (p.bits, 0..) |x, k| b[k] = x;
            break :blk .{ p.channels, b };
        },
        else => unreachable,
    };
    try testing.expectEqual(channels.len, names.len);
    inline for (names, types, 0..) |name, F, n| {
        try testing.expectEqualStrings(channels[n .. n + 1], name);
        try testing.expectEqual(bits[n], @bitSizeOf(F));
        switch (i.numeric) {
            .sfloat, .ufloat => try testing.expect(@typeInfo(F) == .float),
            .snorm, .sint => try testing.expectEqual(.signed, @typeInfo(F).int.signedness),
            else => try testing.expectEqual(.unsigned, @typeInfo(F).int.signedness),
        }
    }
}

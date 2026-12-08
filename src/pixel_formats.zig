//! Common pixel layouts. Any struct of ints and floats works too.
//! Packed ones are named like Vulkan's, top bits first, and convert through `Unpacked`.

const small_float = @import("core/small_float.zig");

pub const R8U = extern struct {
    r: u8 = 0,
};

pub const RG8U = extern struct {
    r: u8 = 0,
    g: u8 = 0,
};

pub const RGB8U = extern struct {
    r: u8 = 0,
    g: u8 = 0,
    b: u8 = 0,
};

pub const BGR8U = extern struct {
    b: u8 = 0,
    g: u8 = 0,
    r: u8 = 0,
};

pub const RGBA8U = extern struct {
    r: u8 = 0,
    g: u8 = 0,
    b: u8 = 0,
    a: u8 = 255,
};

pub const BGRA8U = extern struct {
    b: u8 = 0,
    g: u8 = 0,
    r: u8 = 0,
    a: u8 = 255,
};

pub const R16U = extern struct {
    r: u16 = 0,
};

pub const RG16U = extern struct {
    r: u16 = 0,
    g: u16 = 0,
};

pub const RGBA16U = extern struct {
    r: u16 = 0,
    g: u16 = 0,
    b: u16 = 0,
    a: u16 = 65535,
};

/// Snorm, -127..127 for -1..1. -128 is -1 too.
pub const R8S = extern struct {
    r: i8 = 0,
};

/// Snorm, like `R8S`.
pub const RG8S = extern struct {
    r: i8 = 0,
    g: i8 = 0,
};

/// Snorm, -32767..32767 for -1..1.
pub const R16S = extern struct {
    r: i16 = 0,
};

/// Snorm, like `R16S`.
pub const RG16S = extern struct {
    r: i16 = 0,
    g: i16 = 0,
};

pub const RGB16F = extern struct {
    r: f16 = 0,
    g: f16 = 0,
    b: f16 = 0,
};

pub const RGBA16F = extern struct {
    r: f16 = 0,
    g: f16 = 0,
    b: f16 = 0,
    a: f16 = 1.0,
};

pub const RGBA32F = extern struct {
    r: f32 = 0,
    g: f32 = 0,
    b: f32 = 0,
    a: f32 = 1.0,
};

/// Alpha alone.
pub const A8U = extern struct {
    a: u8 = 255,
};

/// Blue first, with a byte that's ignored.
pub const BGRX8U = extern struct {
    b: u8 = 0,
    g: u8 = 0,
    r: u8 = 0,
    x: u8 = 255,
};

/// Snorm, like `R8S`.
pub const RGB8S = extern struct {
    r: i8 = 0,
    g: i8 = 0,
    b: i8 = 0,
};

/// Snorm, like `R8S`.
pub const RGBA8S = extern struct {
    r: i8 = 0,
    g: i8 = 0,
    b: i8 = 0,
    a: i8 = 127,
};

/// Snorm, like `R16S`.
pub const RGBA16S = extern struct {
    r: i16 = 0,
    g: i16 = 0,
    b: i16 = 0,
    a: i16 = 32767,
};

pub const R16F = extern struct {
    r: f16 = 0,
};

pub const RG16F = extern struct {
    r: f16 = 0,
    g: f16 = 0,
};

pub const R32F = extern struct {
    r: f32 = 0,
};

pub const RG32F = extern struct {
    r: f32 = 0,
    g: f32 = 0,
};

pub const RGB32F = extern struct {
    r: f32 = 0,
    g: f32 = 0,
    b: f32 = 0,
};

/// Red on top, blue at the bottom. `DXGI_FORMAT_B5G6R5_UNORM`.
pub const R5G6B5U = bitpack struct(u16) {
    b: u5 = 0,
    g: u6 = 0,
    r: u5 = 0,
};

/// Red on top, alpha at the bottom. `VK_FORMAT_R4G4B4A4_UNORM_PACK16`.
pub const R4G4B4A4U = bitpack struct(u16) {
    a: u4 = 15,
    b: u4 = 0,
    g: u4 = 0,
    r: u4 = 0,
};

/// Alpha on top, blue at the bottom. `DXGI_FORMAT_B4G4R4A4_UNORM`.
pub const A4R4G4B4U = bitpack struct(u16) {
    b: u4 = 0,
    g: u4 = 0,
    r: u4 = 0,
    a: u4 = 15,
};

/// Red on top, alpha at the bottom. `VK_FORMAT_R5G5B5A1_UNORM_PACK16`.
pub const R5G5B5A1U = bitpack struct(u16) {
    a: u1 = 1,
    b: u5 = 0,
    g: u5 = 0,
    r: u5 = 0,
};

/// Alpha on top, blue at the bottom. `DXGI_FORMAT_B5G5R5A1_UNORM`.
pub const A1R5G5B5U = bitpack struct(u16) {
    b: u5 = 0,
    g: u5 = 0,
    r: u5 = 0,
    a: u1 = 1,
};

/// Blue on top, red at the bottom. `VK_FORMAT_B5G6R5_UNORM_PACK16`.
pub const B5G6R5U = bitpack struct(u16) {
    r: u5 = 0,
    g: u6 = 0,
    b: u5 = 0,
};

/// Blue on top, alpha at the bottom. `VK_FORMAT_B4G4R4A4_UNORM_PACK16`.
pub const B4G4R4A4U = bitpack struct(u16) {
    a: u4 = 15,
    r: u4 = 0,
    g: u4 = 0,
    b: u4 = 0,
};

/// Blue on top, alpha at the bottom. `VK_FORMAT_B5G5R5A1_UNORM_PACK16`.
pub const B5G5R5A1U = bitpack struct(u16) {
    a: u1 = 1,
    r: u5 = 0,
    g: u5 = 0,
    b: u5 = 0,
};

/// Alpha on top, red at the bottom. `DXGI_FORMAT_R10G10B10A2_UNORM`.
pub const A2B10G10R10U = bitpack struct(u32) {
    r: u10 = 0,
    g: u10 = 0,
    b: u10 = 0,
    a: u2 = 3,
};

/// 11:11:10 unsigned floats, red at the bottom. `DXGI_FORMAT_R11G11B10_FLOAT`. Negatives pack as 0.
pub const B10G11R11F = extern struct {
    bits: u32 = 0,

    pub const Unpacked = struct { r: f32 = 0, g: f32 = 0, b: f32 = 0 };

    pub fn unpack(self: B10G11R11F) Unpacked {
        return .{
            .r = small_float.toF32(self.bits & 0x7FF, 6),
            .g = small_float.toF32((self.bits >> 11) & 0x7FF, 6),
            .b = small_float.toF32(self.bits >> 22, 5),
        };
    }

    pub fn pack(value: Unpacked) B10G11R11F {
        return .{ .bits = small_float.fromF32(value.r, 6) | (small_float.fromF32(value.g, 6) << 11) | (small_float.fromF32(value.b, 5) << 22) };
    }
};

/// 9 bit mantissas, shared exponent on top, red at the bottom. `DXGI_FORMAT_R9G9B9E5_SHAREDEXP`.
pub const E5B9G9R9F = extern struct {
    bits: u32 = 0,

    pub const Unpacked = struct { r: f32 = 0, g: f32 = 0, b: f32 = 0 };

    pub fn unpack(self: E5B9G9R9F) Unpacked {
        const rgb = small_float.fromRgb9e5(.{ self.bits & 0x1FF, (self.bits >> 9) & 0x1FF, (self.bits >> 18) & 0x1FF }, self.bits >> 27);
        return .{ .r = rgb[0], .g = rgb[1], .b = rgb[2] };
    }

    pub fn pack(value: Unpacked) E5B9G9R9F {
        const e = small_float.toRgb9e5(.{ value.r, value.g, value.b });
        return .{ .bits = e.mantissas[0] | (e.mantissas[1] << 9) | (e.mantissas[2] << 18) | (e.exponent << 27) };
    }
};

const std = @import("std");
const conversion = @import("core/conversion.zig");

test "packed format bit layouts" {
    const red: RGBA8U = .{ .r = 255, .g = 0, .b = 0, .a = 255 };
    const green: RGBA8U = .{ .r = 0, .g = 255, .b = 0, .a = 255 };
    const blue: RGBA8U = .{ .r = 0, .g = 0, .b = 255, .a = 0 };

    const cases = .{
        .{ R5G6B5U, [3]u32{ 0xF800, 0x07E0, 0x001F } },
        .{ R4G4B4A4U, [3]u32{ 0xF00F, 0x0F0F, 0x00F0 } },
        .{ A4R4G4B4U, [3]u32{ 0xFF00, 0xF0F0, 0x000F } },
        .{ R5G5B5A1U, [3]u32{ 0xF801, 0x07C1, 0x003E } },
        .{ A1R5G5B5U, [3]u32{ 0xFC00, 0x83E0, 0x001F } },
        .{ A2B10G10R10U, [3]u32{ 0xC00003FF, 0xC00FFC00, 0x3FF00000 } },
    };
    inline for (cases) |case| {
        const Format, const expected = case;
        const Bits = @Int(.unsigned, @bitSizeOf(Format));
        for ([_]RGBA8U{ red, green, blue }, expected) |texel, want| {
            try std.testing.expectEqual(want, @as(Bits, @bitCast(conversion.convertTexel(texel, Format))));
        }
    }
}

test "16 bit packed formats round trip through RGBA8U" {
    inline for (.{ R5G6B5U, R4G4B4A4U, A4R4G4B4U, R5G5B5A1U, A1R5G5B5U }) |Format| {
        for (0..1 << 16) |v| {
            const value: Format = @bitCast(@as(u16, @intCast(v)));
            const back = conversion.convertTexel(conversion.convertTexel(value, RGBA8U), Format);
            try std.testing.expectEqual(@as(u16, @intCast(v)), @as(u16, @bitCast(back)));
        }
    }
}

test "packed float formats" {
    const color: RGBA16F = .{ .r = 1.0, .g = 2.0, .b = 0.5, .a = 1.0 };

    // 1.0, 2.0 and 0.5 are exponents 15, 16 and 14 with empty mantissas
    const pk = conversion.convertTexel(color, B10G11R11F);
    try std.testing.expectEqual(@as(u32, (15 << 6) | ((16 << 6) << 11) | ((14 << 5) << 22)), pk.bits);
    try std.testing.expectEqual(RGBA16F{ .r = 1.0, .g = 2.0, .b = 0.5, .a = 1.0 }, conversion.convertTexel(pk, RGBA16F));

    // 2.0 is the largest, giving shared exponent 17 where each mantissa step is 1/128
    const shared = conversion.convertTexel(color, E5B9G9R9F);
    try std.testing.expectEqual(@as(u32, 128 | (256 << 9) | (64 << 18) | (17 << 27)), shared.bits);
    try std.testing.expectEqual(RGBA16F{ .r = 1.0, .g = 2.0, .b = 0.5, .a = 1.0 }, conversion.convertTexel(shared, RGBA16F));
}

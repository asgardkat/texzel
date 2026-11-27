const std = @import("std");

const eac = @import("eac.zig");
const etc = @import("etc_common.zig");

const RGBA8U = @import("../pixel_formats.zig").RGBA8U;
const testing = @import("../testing.zig");

/// ETC2 RGB. Adds the T, H and planar modes to ETC1.
pub const ETC2RGBBlock = extern struct {
    pub const TexelFormat = RGBA8U;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {};
    pub const DecodeOptions = struct {};

    bytes: [8]u8,

    pub fn decodeBlock(self: *const ETC2RGBBlock, _: DecodeOptions) [texel_count]TexelFormat {
        return etc.decode(std.mem.readInt(u64, &self.bytes, .big), .etc2);
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, _: EncodeOptions) ETC2RGBBlock {
        var block: ETC2RGBBlock = undefined;
        std.mem.writeInt(u64, &block.bytes, etc.encode(raw_texels, .etc2), .big);
        return block;
    }
};

/// ETC2 RGB with punchthrough alpha, each texel is either opaque or fully transparent.
///
/// Encoding treats alpha below 128 as transparent. Transparent texels decode as all zeros.
pub const ETC2RGBA1Block = extern struct {
    pub const TexelFormat = RGBA8U;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {};
    pub const DecodeOptions = struct {};

    bytes: [8]u8,

    pub fn decodeBlock(self: *const ETC2RGBA1Block, _: DecodeOptions) [texel_count]TexelFormat {
        return etc.decode(std.mem.readInt(u64, &self.bytes, .big), .etc2_punchthrough);
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, _: EncodeOptions) ETC2RGBA1Block {
        var block: ETC2RGBA1Block = undefined;
        std.mem.writeInt(u64, &block.bytes, etc.encode(raw_texels, .etc2_punchthrough), .big);
        return block;
    }
};

/// ETC2 RGBA8, an EAC alpha block followed by an ETC2 RGB block.
pub const ETC2RGBABlock = extern struct {
    pub const TexelFormat = RGBA8U;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {};
    pub const DecodeOptions = struct {};

    alpha: [8]u8,
    color: ETC2RGBBlock,

    pub fn decodeBlock(self: *const ETC2RGBABlock, _: DecodeOptions) [texel_count]TexelFormat {
        var texels = self.color.decodeBlock(.{});
        const alpha = eac.decode(std.mem.readInt(u64, &self.alpha, .big), .alpha8);
        for (&texels, alpha) |*texel, a| texel.a = @intCast(a);
        return texels;
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, _: EncodeOptions) ETC2RGBABlock {
        var alpha: [texel_count]i32 = undefined;
        for (&alpha, raw_texels) |*a, texel| a.* = texel.a;

        var block: ETC2RGBABlock = .{ .alpha = undefined, .color = .encodeBlock(raw_texels, .{}) };
        std.mem.writeInt(u64, &block.alpha, eac.encode(alpha, .alpha8), .big);
        return block;
    }
};

fn expectTexels(expected: []const [4]u8, texels: []const RGBA8U) !void {
    for (expected, texels) |e, t| try std.testing.expectEqual(RGBA8U{ .r = e[0], .g = e[1], .b = e[2], .a = e[3] }, t);
}

test "etc individual mode" {
    // Left 4 bit base (F, 8, 0) with table 0, right (0, 0, F) with table 7.
    // Texel (0, 0) uses selector 1 and (3, 3) selector 3, the rest selector 0.
    const bits: u64 = 0xF0800F1C_80008001;
    for ([_][16]RGBA8U{ etc.decode(bits, .etc1), etc.decode(bits, .etc2) }) |texels| {
        for (texels, 0..) |texel, i| {
            const x = i % 4;
            const expected: [4]u8 = if (i == 0)
                .{ 255, 144, 8, 255 }
            else if (i == 15)
                .{ 0, 0, 72, 255 }
            else if (x < 2)
                .{ 255, 138, 2, 255 }
            else
                .{ 47, 47, 255, 255 };
            try expectTexels(&.{expected}, &.{texel});
        }
    }
}

test "etc differential mode" {
    // Flipped, top base (16, 0, 31) table 1, bottom (15, 3, 27) table 2, every selector 2
    const bits: u64 = 0x8703FC2B_FFFF0000;
    try std.testing.expectEqual(etc.Mode.differential, etc.modeOf(bits, .etc2));
    for ([_][16]RGBA8U{ etc.decode(bits, .etc1), etc.decode(bits, .etc2) }) |texels| {
        for (texels, 0..) |texel, i| {
            const expected: [4]u8 = if (i < 8) .{ 127, 0, 250, 255 } else .{ 114, 15, 213, 255 };
            try expectTexels(&.{expected}, &.{texel});
        }
    }
}

test "etc2 t mode" {
    // Colors (A, 5, 0) and (3, C, F) at distance 32. Row y uses selector y.
    const bits: u64 = 0xF2503CFB_CCCCAAAA;
    try std.testing.expectEqual(etc.Mode.t, etc.modeOf(bits, .etc2));
    const rows = [4][4]u8{ .{ 170, 85, 0, 255 }, .{ 83, 236, 255, 255 }, .{ 51, 204, 255, 255 }, .{ 19, 172, 223, 255 } };
    for (etc.decode(bits, .etc2), 0..) |texel, i| try expectTexels(&.{rows[i / 4]}, &.{texel});
}

test "etc2 h mode" {
    // Colors (2, 9, C) and (8, 1, 6). The first is smaller, so the distance index is 0b110 and the distance 41.
    const bits: u64 = 0x94FA40B7_CCCCAAAA;
    try std.testing.expectEqual(etc.Mode.h, etc.modeOf(bits, .etc2));
    const rows = [4][4]u8{ .{ 75, 194, 245, 255 }, .{ 0, 112, 163, 255 }, .{ 177, 58, 143, 255 }, .{ 95, 0, 61, 255 } };
    for (etc.decode(bits, .etc2), 0..) |texel, i| try expectTexels(&.{rows[i / 4]}, &.{texel});
}

test "etc2 planar mode" {
    // Origin (20, 40, 10), horizontal (3F, 7F, 0) and vertical (0, 0, 3F)
    const bits: u64 = 0x4100147F_FE00003F;
    try std.testing.expectEqual(etc.Mode.planar, etc.modeOf(bits, .etc2));
    const texels = etc.decode(bits, .etc2);
    try expectTexels(&.{.{ 130, 129, 65, 255 }}, texels[0..1]);
    try expectTexels(&.{.{ 224, 224, 16, 255 }}, texels[3..4]);
    try expectTexels(&.{.{ 33, 32, 208, 255 }}, texels[12..13]);
    try expectTexels(&.{.{ 126, 127, 159, 255 }}, texels[15..16]);
}

test "etc2 punchthrough" {
    // The differential test block with row y using selector y. With the opaque bit clear selector 0 has
    // no modifier and selector 2 is transparent.
    const rows = [4][4]u8{ .{ 132, 0, 255, 255 }, .{ 149, 17, 255, 255 }, .{ 0, 0, 0, 0 }, .{ 94, 0, 193, 255 } };
    for (etc.decode(0x8703FC29_CCCCAAAA, .etc2_punchthrough), 0..) |texel, i| try expectTexels(&.{rows[i / 4]}, &.{texel});

    // With it set the block decodes like plain ETC2
    try std.testing.expectEqual(etc.decode(0x8703FC2B_CCCCAAAA, .etc2), etc.decode(0x8703FC2B_CCCCAAAA, .etc2_punchthrough));
}

test "etc2 encoder picks the extra modes" {
    // Two flat colors fit T or H mode exactly
    {
        var texels: [16]RGBA8U = undefined;
        for (&texels, 0..) |*t, i| t.* = if ((i * 7) % 3 == 0) .{ .r = 255, .g = 0, .b = 0 } else .{ .r = 0, .g = 0, .b = 255 };
        const encoded = etc.encodeWithError(texels, .etc2);
        try std.testing.expectEqual(@as(u32, 0), encoded.err);
        try std.testing.expectEqual(texels, etc.decode(encoded.bits, .etc2));
    }

    // A smooth gradient goes planar
    {
        var texels: [16]RGBA8U = undefined;
        for (&texels, 0..) |*t, i| {
            const x: u8 = @intCast(i % 4);
            const y: u8 = @intCast(i / 4);
            t.* = .{ .r = 40 + 30 * x, .g = 200 - 20 * y, .b = 60 + 10 * x + 15 * y };
        }
        const encoded = etc.encodeWithError(texels, .etc2);
        try std.testing.expectEqual(etc.Mode.planar, etc.modeOf(encoded.bits, .etc2));
    }
}

test "etc encoder error matches decode" {
    // Packing mistakes show up as the decoded block not matching what the encoder measured.
    // night uses every mode, ziggy and alpha_gradient cover transparency.
    try expectEncoderErrorMatches("night.rgba", 1024, .etc1, true);
    try expectEncoderErrorMatches("night.rgba", 1024, .etc2, true);
    try expectEncoderErrorMatches("night.rgba", 1024, .etc2_punchthrough, true);
    try expectEncoderErrorMatches("ziggy.rgba", 512, .etc2_punchthrough, false);
    try expectEncoderErrorMatches("alpha_gradient.rgba", 960, .etc2_punchthrough, false);
}

fn expectEncoderErrorMatches(name: []const u8, width: usize, comptime kind: etc.Kind, expect_every_mode: bool) !void {
    const gpa = std.testing.allocator;
    const data = try testing.readResource(name);
    defer gpa.free(data);
    const pixels = std.mem.bytesAsSlice(RGBA8U, data);
    const height = pixels.len / width;

    var mode_counts: [5]usize = @splat(0);

    var by: usize = 0;
    while (by + 4 <= height) : (by += 4) {
        var bx: usize = 0;
        while (bx + 4 <= width) : (bx += 4) {
            var texels: [16]RGBA8U = undefined;
            for (&texels, 0..) |*t, i| t.* = pixels[(by + i / 4) * width + bx + i % 4];

            const encoded = etc.encodeWithError(texels, kind);
            const decoded = etc.decode(encoded.bits, kind);
            mode_counts[@backingInt(etc.modeOf(encoded.bits, kind))] += 1;

            var err: u32 = 0;
            for (texels, decoded) |want, got| {
                const transparent = kind == .etc2_punchthrough and want.a < 128;
                try std.testing.expectEqual(@as(u8, if (transparent) 0 else 255), got.a);
                if (transparent) continue;
                for ([_]u8{ want.r, want.g, want.b }, [_]u8{ got.r, got.g, got.b }) |w, g| {
                    const d = @as(i32, w) - g;
                    err += @intCast(d * d);
                }
            }
            try std.testing.expectEqual(encoded.err, err);
        }
    }

    if (!expect_every_mode) return;
    for (mode_counts, 0..) |count, mode| {
        const exists = switch (kind) {
            .etc1 => mode <= @backingInt(etc.Mode.differential),
            .etc2 => true,
            .etc2_punchthrough => mode != @backingInt(etc.Mode.individual),
        };
        try std.testing.expectEqual(exists, count > 0);
    }
}

test "etc2 rgb decode" {
    try testing.expectDecodeHash(.etc2_rgb, RGBA8U, "ziggy.etc2", .{ .width = 512, .height = 512 }, .{}, 0x80089612);
    try testing.expectDecodeHash(.etc2_rgb, RGBA8U, "night.etc2", .{ .width = 1024, .height = 512 }, .{}, 0xBD6129EE);
}

test "etc2 rgb encode" {
    try testing.expectEncodeHash(.etc2_rgb, RGBA8U, "ziggy.rgba", .{ .width = 512, .height = 512 }, .{}, 0xF58E2678);
    try testing.expectEncodeHash(.etc2_rgb, RGBA8U, "night.rgba", .{ .width = 1024, .height = 512 }, .{}, 0xFE729BC3);
    try testing.expectRoundTripPsnr(.etc2_rgb, RGBA8U, "night.rgba", .{ .width = 1024, .height = 512 }, 40.5);
}

test "etc2 rgba1 decode" {
    try testing.expectDecodeHash(.etc2_rgba1, RGBA8U, "ziggy.etc2a1", .{ .width = 512, .height = 512 }, .{}, 0xF7F8EE0A);
}

test "etc2 rgba1 encode" {
    try testing.expectEncodeHash(.etc2_rgba1, RGBA8U, "ziggy.rgba", .{ .width = 512, .height = 512 }, .{}, 0x00AEEE76);
}

test "etc2 rgba decode" {
    try testing.expectDecodeHash(.etc2_rgba, RGBA8U, "ziggy.etc2a8", .{ .width = 512, .height = 512 }, .{}, 0x63F56E70);
    try testing.expectDecodeHash(.etc2_rgba, RGBA8U, "alpha_gradient.etc2a8", .{ .width = 960, .height = 480 }, .{}, 0x07C559A3);
}

test "etc2 rgba encode" {
    try testing.expectEncodeHash(.etc2_rgba, RGBA8U, "ziggy.rgba", .{ .width = 512, .height = 512 }, .{}, 0x0AE44247);
    try testing.expectEncodeHash(.etc2_rgba, RGBA8U, "alpha_gradient.rgba", .{ .width = 960, .height = 480 }, .{}, 0x79C4DC84);
    try testing.expectRoundTripPsnr(.etc2_rgba, RGBA8U, "alpha_gradient.rgba", .{ .width = 960, .height = 480 }, 49.0);
}

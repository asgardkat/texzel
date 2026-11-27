const conversion = @import("../core/conversion.zig");

const bc1 = @import("bc1.zig");
const bc4 = @import("bc4.zig");

const R8U = @import("../pixel_formats.zig").R8U;
const RGBA8U = @import("../pixel_formats.zig").RGBA8U;
const testing = @import("../testing.zig");

pub const BC3Block = extern struct {
    pub const TexelFormat = RGBA8U;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {};
    pub const DecodeOptions = struct {};

    bc4_block: bc4.BC4Block align(1),
    bc1_block: bc1.BC1Block align(1),

    pub fn decodeBlock(self: *const BC3Block, _: DecodeOptions) [texel_count]TexelFormat {
        var texels = self.bc1_block.decodeColors(true);
        const alpha_texels = self.bc4_block.decodeBlock(.{});

        inline for (0..texel_count) |i| {
            texels[i].a = conversion.scaleBitWidth(alpha_texels[i].r, @FieldType(TexelFormat, "a"));
        }

        return texels;
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, _: EncodeOptions) BC3Block {
        // Swizzle the alpha channel into the red channel for BC4 compression

        var alpha_in_red: [texel_count]R8U = undefined;
        inline for (0..texel_count) |i| {
            alpha_in_red[i] = conversion.convertTexelWithSwizzle(raw_texels[i], R8U, struct {
                r: []const u8 = "a",
            });
        }

        // Compress both blocks
        return .{
            .bc4_block = bc4.BC4Block.encodeBlock(alpha_in_red, .{}),
            .bc1_block = bc1.BC1Block.encodeBlock(raw_texels, .{ .allow_alpha = false }),
        };
    }
};

test "bc3 decode" {
    try testing.expectDecodeHash(.bc3, RGBA8U, "ziggy.bc3", .{ .width = 512, .height = 512 }, .{}, 0x873CCD9C);
    try testing.expectDecodeHash(.bc3, RGBA8U, "alpha_gradient.bc3", .{ .width = 960, .height = 480 }, .{}, 0x0E0A0543);
}

test "bc3 encode" {
    try testing.expectEncodeHash(.bc3, RGBA8U, "ziggy.rgba", .{ .width = 512, .height = 512 }, .{}, 0x12565F11);
    try testing.expectEncodeHash(.bc3, RGBA8U, "alpha_gradient.rgba", .{ .width = 960, .height = 480 }, .{}, 0x476402E0);
    try testing.expectRoundTripPsnr(.bc3, RGBA8U, "alpha_gradient.rgba", .{ .width = 960, .height = 480 }, 49.5);
}

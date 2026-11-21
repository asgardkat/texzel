const conversion = @import("../core/conversion.zig");

const bc1 = @import("bc1.zig");

const RGBA8U = @import("../pixel_formats.zig").RGBA8U;
const testing = @import("../testing.zig");

pub const BC2Block = extern struct {
    pub const TexelFormat = RGBA8U;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {};
    pub const DecodeOptions = struct {};

    alpha: u64 align(1),
    bc1_block: bc1.BC1Block align(1),

    pub fn decodeBlock(self: *const BC2Block, _: DecodeOptions) ![texel_count]TexelFormat {
        var texels = try self.bc1_block.decodeBlock(.{});

        var alpha_bits = self.alpha;
        inline for (0..texel_count) |i| {
            const alpha = @as(u4, @truncate(alpha_bits & 0b1111));
            texels[i].a = conversion.scaleBitWidth(alpha, @FieldType(TexelFormat, "a"));
            alpha_bits >>= 4;
        }

        return texels;
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, _: EncodeOptions) !BC2Block {
        var alpha_bits: u64 = 0;
        inline for (0..texel_count) |i| {
            const alpha4 = conversion.scaleBitWidth(raw_texels[i].a, u4);
            alpha_bits |= (@as(u64, alpha4) << (i * 4));
        }

        return .{
            .alpha = alpha_bits,
            .bc1_block = try bc1.BC1Block.encodeBlock(raw_texels, .{ .allow_alpha = false }),
        };
    }
};

test "bc2 decode" {
    try testing.expectDecodeHash(.bc2, RGBA8U, "ziggy.bc2", .{ .width = 512, .height = 512 }, .{}, 0xA06DA43E);
    try testing.expectDecodeHash(.bc2, RGBA8U, "alpha_gradient.bc2", .{ .width = 960, .height = 480 }, .{}, 0x2C5BF7B8);
}

test "bc2 encode" {
    try testing.expectEncodeHash(.bc2, RGBA8U, "ziggy.rgba", .{ .width = 512, .height = 512 }, .{}, 0x4643A07C);
}

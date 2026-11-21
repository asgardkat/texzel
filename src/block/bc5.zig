const conversion = @import("../core/conversion.zig");

const bc4 = @import("bc4.zig");

const R8U = @import("../pixel_formats.zig").R8U;
const RG8U = @import("../pixel_formats.zig").RG8U;
const testing = @import("../testing.zig");

pub const BC5Block = extern struct {
    pub const TexelFormat = RG8U;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {};
    pub const DecodeOptions = struct {};

    channel_0: bc4.BC4Block align(1),
    channel_1: bc4.BC4Block align(1),

    pub fn decodeBlock(self: *const BC5Block, _: DecodeOptions) ![texel_count]TexelFormat {
        const channel0_texels = try self.channel_0.decodeBlock(.{});
        const channel1_texels = try self.channel_1.decodeBlock(.{});

        var texels: [texel_count]TexelFormat = @splat(TexelFormat{});

        inline for (0..texel_count) |i| {
            texels[i].r = conversion.scaleBitWidth(channel0_texels[i].r, @FieldType(TexelFormat, "r"));
            texels[i].g = conversion.scaleBitWidth(channel1_texels[i].r, @FieldType(TexelFormat, "g"));
        }

        return texels;
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, _: EncodeOptions) !BC5Block {
        // Copy and swizzle as needed
        var red_in_red: [texel_count]R8U = undefined;
        var green_in_red: [texel_count]R8U = undefined;
        inline for (0..texel_count) |i| {
            red_in_red[i] = conversion.convertTexel(raw_texels[i], R8U);

            green_in_red[i] = conversion.convertTexelWithSwizzle(raw_texels[i], R8U, struct {
                r: []const u8 = "g",
            });
        }

        // Compress both blocks
        return .{
            .channel_0 = try bc4.BC4Block.encodeBlock(red_in_red, .{}),
            .channel_1 = try bc4.BC4Block.encodeBlock(green_in_red, .{}),
        };
    }
};

test "bc5 decode" {
    try testing.expectDecodeHash(.bc5, RG8U, "ziggy.bc5", .{ .width = 512, .height = 512 }, .{}, 0x991E7675);
}

test "bc5 encode" {
    try testing.expectEncodeHash(.bc5, RG8U, "ziggy.rg", .{ .width = 512, .height = 512 }, .{}, 0x24153D17);
}

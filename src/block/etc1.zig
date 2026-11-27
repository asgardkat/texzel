const std = @import("std");

const etc = @import("etc_common.zig");

const RGBA8U = @import("../pixel_formats.zig").RGBA8U;
const testing = @import("../testing.zig");

/// ETC1 RGB. Every ETC1 block is also a valid ETC2 RGB block.
pub const ETC1Block = extern struct {
    pub const TexelFormat = RGBA8U;

    pub const texel_width = 4;
    pub const texel_height = 4;
    pub const texel_count = texel_width * texel_height;

    pub const EncodeOptions = struct {};
    pub const DecodeOptions = struct {};

    bytes: [8]u8,

    pub fn decodeBlock(self: *const ETC1Block, _: DecodeOptions) [texel_count]TexelFormat {
        return etc.decode(std.mem.readInt(u64, &self.bytes, .big), .etc1);
    }

    pub fn encodeBlock(raw_texels: [texel_count]TexelFormat, _: EncodeOptions) ETC1Block {
        var block: ETC1Block = undefined;
        std.mem.writeInt(u64, &block.bytes, etc.encode(raw_texels, .etc1), .big);
        return block;
    }
};

test "etc1 decode" {
    try testing.expectDecodeHash(.etc1, RGBA8U, "ziggy.etc1", .{ .width = 512, .height = 512 }, .{}, 0x6E66B7E9);
    try testing.expectDecodeHash(.etc1, RGBA8U, "night.etc1", .{ .width = 1024, .height = 512 }, .{}, 0x6F27804A);
}

test "etc1 encode" {
    try testing.expectEncodeHash(.etc1, RGBA8U, "ziggy.rgba", .{ .width = 512, .height = 512 }, .{}, 0x5A673E73);
    try testing.expectEncodeHash(.etc1, RGBA8U, "night.rgba", .{ .width = 1024, .height = 512 }, .{}, 0x8E8B67F9);
    try testing.expectRoundTripPsnr(.etc1, RGBA8U, "night.rgba", .{ .width = 1024, .height = 512 }, 40.0);
}

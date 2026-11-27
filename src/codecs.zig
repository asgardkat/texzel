const block = @import("block.zig");

/// The available texture codecs.
pub const Codecs = enum {
    bc1,
    bc2,
    bc3,
    bc4,
    bc5,
    bc6,
    bc7,
    etc1,
    etc2_rgb,
    etc2_rgba1,
    etc2_rgba,
    eac_r11,
    eac_rg11,

    pub fn blockType(comptime codec: Codecs) type {
        return switch (codec) {
            .bc1 => block.bc1.BC1Block,
            .bc2 => block.bc2.BC2Block,
            .bc3 => block.bc3.BC3Block,
            .bc4 => block.bc4.BC4Block,
            .bc5 => block.bc5.BC5Block,
            .bc6 => block.bc6.BC6Block,
            .bc7 => block.bc7.BC7Block,
            .etc1 => block.etc1.ETC1Block,
            .etc2_rgb => block.etc2.ETC2RGBBlock,
            .etc2_rgba1 => block.etc2.ETC2RGBA1Block,
            .etc2_rgba => block.etc2.ETC2RGBABlock,
            .eac_r11 => block.eac.EACR11Block,
            .eac_rg11 => block.eac.EACRG11Block,
        };
    }
};

//! Reads little endian bit fields out of one 128 bit block, lowest bit first.

const std = @import("std");

const BitReader = @This();

bits: u128,

pub fn init(bytes: *const [16]u8) BitReader {
    return .{ .bits = std.mem.readInt(u128, bytes, .little) };
}

/// Reads the next `count` bits as a `T`. Reading past the end gives zeros.
pub inline fn read(self: *BitReader, comptime T: type, count: u8) T {
    const U = @Int(.unsigned, @bitSizeOf(T));
    const shift: u7 = @intCast(count);
    const mask = (@as(u128, 1) << shift) - 1;
    const value: U = @truncate(self.bits & mask);
    self.bits >>= shift;
    return @bitCast(value);
}

test read {
    var reader = init(&[_]u8{ 0b1011_0101, 0xFF } ++ @as([14]u8, @splat(0)));
    try std.testing.expectEqual(@as(u32, 0b101), reader.read(u32, 3));
    try std.testing.expectEqual(@as(u1, 0), reader.read(u1, 1));
    try std.testing.expectEqual(@as(u32, 0), reader.read(u32, 0));
    try std.testing.expectEqual(@as(u8, 0xFB), reader.read(u8, 8));
    try std.testing.expectEqual(@as(i4, -1), reader.read(i4, 4));
}

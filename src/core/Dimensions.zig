const Dimensions = @This();

width: u32,
height: u32,
/// Slices, for volumes
depth: u32 = 1,

/// Total number of pixels.
pub fn size(self: Dimensions) usize {
    return @as(usize, self.width) * self.height * self.depth;
}

/// One depth slice's size.
pub fn slice(self: Dimensions) Dimensions {
    return .{ .width = self.width, .height = self.height };
}

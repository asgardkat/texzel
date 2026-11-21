const Dimensions = @This();

width: u32,
height: u32,

/// Total number of pixels.
pub fn size(self: Dimensions) usize {
    return @as(usize, self.width) * self.height;
}

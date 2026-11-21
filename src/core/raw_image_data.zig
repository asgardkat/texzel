const std = @import("std");
const Allocator = std.mem.Allocator;

const conversion = @import("conversion.zig");
const Dimensions = @import("Dimensions.zig");

/// A heap allocated image with pixels stored row by row as `InPixelFormat`.
pub fn RawImageData(comptime InPixelFormat: type) type {
    return struct {
        pub const PixelFormat = InPixelFormat;
        const Self = @This();

        allocator: Allocator,
        dimensions: Dimensions,
        data: []PixelFormat,

        /// Creates an image with undefined pixel contents. Free it with `deinit`.
        pub fn init(allocator: Allocator, dimensions: Dimensions) !*Self {
            const image_data = try allocator.create(Self);
            errdefer allocator.destroy(image_data);

            image_data.* = .{
                .allocator = allocator,
                .dimensions = dimensions,
                .data = try allocator.alloc(PixelFormat, dimensions.size()),
            };

            return image_data;
        }

        /// Creates an image by copying pixels out of `buffer`. Free it with `deinit`.
        ///
        /// Returns `error.SourceTooSmall` if `buffer` holds fewer than `dimensions.size()` pixels.
        pub fn initFromBuffer(allocator: Allocator, dimensions: Dimensions, buffer: []const u8) !*Self {
            const bytes_needed = dimensions.size() * @sizeOf(PixelFormat);
            if (buffer.len < bytes_needed) return error.SourceTooSmall;

            const image_data = try init(allocator, dimensions);
            @memcpy(std.mem.sliceAsBytes(image_data.data), buffer[0..bytes_needed]);
            return image_data;
        }

        pub fn deinit(image_data: *Self) void {
            image_data.allocator.free(image_data.data);
            image_data.allocator.destroy(image_data);
        }

        /// The pixel data as raw bytes. Use `data` to index pixels.
        pub fn asBuffer(image_data: *const Self) []const u8 {
            return std.mem.sliceAsBytes(image_data.data);
        }

        /// Makes a copy of the image in a different pixel format. Free it with `deinit`.
        pub fn convertTo(image_data: *const Self, allocator: Allocator, comptime NewPixelFormat: type) !*RawImageData(NewPixelFormat) {
            return image_data.convertToWithSwizzle(allocator, NewPixelFormat, struct {});
        }

        /// Like `convertTo`, but with a swizzle. See `conversion.convertTexelWithSwizzle`.
        pub fn convertToWithSwizzle(
            image_data: *const Self,
            allocator: Allocator,
            comptime NewPixelFormat: type,
            comptime SwizzleType: type,
        ) !*RawImageData(NewPixelFormat) {
            const new_image_data = try RawImageData(NewPixelFormat).init(allocator, image_data.dimensions);
            errdefer new_image_data.deinit();

            // Same format with no swizzle is just a copy.
            if (PixelFormat == NewPixelFormat and @typeInfo(SwizzleType).@"struct".field_names.len == 0) {
                @memcpy(new_image_data.data, image_data.data);
            } else {
                try conversion.convertTexelsDynamicWithSwizzle(NewPixelFormat, image_data.data, new_image_data.data, SwizzleType);
            }

            return new_image_data;
        }
    };
}

test RawImageData {
    const pixel_formats = @import("../pixel_formats.zig");
    const testing = @import("../testing.zig");

    const gpa = std.testing.allocator;
    const dimensions: Dimensions = .{ .width = 512, .height = 512 };

    const data = try testing.readResource("ziggy.rgba");
    defer gpa.free(data);

    const image_data = try RawImageData(pixel_formats.RGBA8U).initFromBuffer(gpa, dimensions, data);
    defer image_data.deinit();

    // RGBA8U to BGRA8U
    {
        const expected = try testing.readResource("ziggy.bgra");
        defer gpa.free(expected);

        const converted = try image_data.convertTo(gpa, pixel_formats.BGRA8U);
        defer converted.deinit();

        try std.testing.expectEqualSlices(u8, expected, converted.asBuffer());
    }

    // RGBA8U to RGBA8U is a plain copy
    {
        const converted = try image_data.convertTo(gpa, pixel_formats.RGBA8U);
        defer converted.deinit();

        try std.testing.expectEqualSlices(u8, data, converted.asBuffer());
    }
}

test "convertToWithSwizzle applies the swizzle when the format doesn't change" {
    const RGBA8U = @import("../pixel_formats.zig").RGBA8U;
    const gpa = std.testing.allocator;

    const image_data = try RawImageData(RGBA8U).init(gpa, .{ .width = 1, .height = 1 });
    defer image_data.deinit();
    image_data.data[0] = .{ .r = 1, .g = 2, .b = 3, .a = 4 };

    const swapped = try image_data.convertToWithSwizzle(gpa, RGBA8U, struct { r: []const u8 = "b", b: []const u8 = "r" });
    defer swapped.deinit();

    try std.testing.expectEqual(RGBA8U{ .r = 3, .g = 2, .b = 1, .a = 4 }, swapped.data[0]);
}

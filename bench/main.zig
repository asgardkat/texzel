//! Times texzel against bcdec. Run with `zig build bench -Doptimize=ReleaseFast`.
//!
//! Decodes check texzel's output against bcdec's. Encodes are decoded by bcdec
//! and scored against the source, so the quality number doesn't trust texzel's own decoder.

const std = @import("std");
const texzel = @import("texzel");
const bcdec = @import("bcdec");

const Codecs = texzel.Codecs;
const Dimensions = texzel.core.Dimensions;
const R8U = texzel.pixel_formats.R8U;
const RG8U = texzel.pixel_formats.RG8U;
const RGBA8U = texzel.pixel_formats.RGBA8U;
const RGBA16F = texzel.pixel_formats.RGBA16F;

const ziggy: Dimensions = .{ .width = 512, .height = 512 };
const zero: Dimensions = .{ .width = 500, .height = 501 };
const gradient: Dimensions = .{ .width = 960, .height = 480 };
const night: Dimensions = .{ .width = 1024, .height = 512 };

pub fn main(init: std.process.Init) !void {
    var buf: [4096]u8 = undefined;
    var stdout: std.Io.File.Writer = .init(.stdout(), init.io, &buf);
    const b: Bench = .{ .gpa = init.gpa, .io = init.io, .out = &stdout.interface };

    try b.out.print("{s:<36}{s:>10}{s:>10}{s:>9}  {s}\n", .{ "decode", "texzel", "bcdec", "ratio", "output vs bcdec" });
    try b.decode(.bc1, RGBA8U, "ziggy.bc1", ziggy, 1000, .{});
    try b.decode(.bc1, RGBA8U, "zero.bc1", zero, 1000, .{});
    try b.decode(.bc1, RGBA8U, "ziggy.bc1a", ziggy, 1000, .{});
    try b.decode(.bc2, RGBA8U, "ziggy.bc2", ziggy, 1000, .{});
    try b.decode(.bc2, RGBA8U, "alpha_gradient.bc2", gradient, 1000, .{});
    try b.decode(.bc3, RGBA8U, "ziggy.bc3", ziggy, 1000, .{});
    try b.decode(.bc3, RGBA8U, "alpha_gradient.bc3", gradient, 1000, .{});
    try b.decode(.bc4, R8U, "ziggy.bc4", ziggy, 1000, .{});
    try b.decode(.bc5, RG8U, "ziggy.bc5", ziggy, 1000, .{});
    try b.decode(.bc6, RGBA16F, "night.bc6u", night, 100, .{ .is_signed = false });
    try b.decode(.bc6, RGBA16F, "night.bc6s", night, 100, .{ .is_signed = true });
    try b.decode(.bc7, RGBA8U, "ziggy.bc7", ziggy, 100, .{});
    try b.decode(.bc7, RGBA8U, "alpha_gradient.bc7", gradient, 100, .{});

    try b.out.print("\n{s:<36}{s:>10}  {s}\n", .{ "encode", "texzel", "quality, decoded by bcdec" });
    try b.encode(.bc1, RGBA8U, "ziggy.rgba", ziggy, 1000, "");
    try b.encode(.bc1, RGBA8U, "night.rgba", night, 100, "");
    try b.encode(.bc2, RGBA8U, "ziggy.rgba", ziggy, 1000, "");
    try b.encode(.bc2, RGBA8U, "alpha_gradient.rgba", gradient, 100, "");
    try b.encode(.bc2, RGBA8U, "night.rgba", night, 100, "");
    try b.encode(.bc3, RGBA8U, "ziggy.rgba", ziggy, 1000, "");
    try b.encode(.bc3, RGBA8U, "alpha_gradient.rgba", gradient, 100, "");
    try b.encode(.bc3, RGBA8U, "night.rgba", night, 100, "");
    try b.encode(.bc4, R8U, "ziggy.r", ziggy, 1000, "");
    try b.encode(.bc5, RG8U, "ziggy.rg", ziggy, 1000, "");
    try b.encode(.bc6, RGBA16F, "night.rgba16f", night, 1, "fast");
    try b.encode(.bc6, RGBA16F, "night.rgba16f", night, 1, "basic");
    try b.encode(.bc6, RGBA16F, "night.rgba16f", night, 1, "slow");
    try b.encode(.bc7, RGBA8U, "night.rgba", night, 1, "opaque_fast");
    try b.encode(.bc7, RGBA8U, "night.rgba", night, 1, "opaque_basic");
    try b.encode(.bc7, RGBA8U, "night.rgba", night, 1, "opaque_slow");
    try b.encode(.bc7, RGBA8U, "ziggy.rgba", ziggy, 1, "alpha_fast");
    try b.encode(.bc7, RGBA8U, "ziggy.rgba", ziggy, 1, "alpha_basic");
    try b.encode(.bc7, RGBA8U, "ziggy.rgba", ziggy, 1, "alpha_slow");
    try b.encode(.bc7, RGBA8U, "alpha_gradient.rgba", gradient, 1, "alpha_fast");
    try b.encode(.bc7, RGBA8U, "alpha_gradient.rgba", gradient, 1, "alpha_basic");
    try b.encode(.bc7, RGBA8U, "alpha_gradient.rgba", gradient, 1, "alpha_slow");
}

const Bench = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    out: *std.Io.Writer,

    fn decode(
        b: Bench,
        comptime codec: Codecs,
        comptime PixelFormat: type,
        name: []const u8,
        dimensions: Dimensions,
        repeat: usize,
        options: codec.blockType().DecodeOptions,
    ) !void {
        const data = try b.readResource(name);
        defer b.gpa.free(data);

        const signed = if (codec == .bc6) options.is_signed else false;

        // Both sides allocate their output every run, so that cost is even
        var start = std.Io.Timestamp.now(b.io, .awake);
        for (0..repeat) |_| (try texzel.decode(b.gpa, codec, PixelFormat, dimensions, data, options)).deinit();
        const ours = start.untilNow(b.io, .awake);

        start = std.Io.Timestamp.now(b.io, .awake);
        for (0..repeat) |_| b.gpa.free((try decodeWithBcdec(b.gpa, codec, data, dimensions, signed)).pixels);
        const theirs = start.untilNow(b.io, .awake);

        const image = try texzel.decode(b.gpa, codec, PixelFormat, dimensions, data, options);
        defer image.deinit();
        const reference = try decodeWithBcdec(b.gpa, codec, data, dimensions, signed);
        defer b.gpa.free(reference.pixels);
        const diff = compare(codec, image.asBuffer(), @sizeOf(PixelFormat), reference, dimensions);

        var label_buf: [64]u8 = undefined;
        const label = try std.fmt.bufPrint(&label_buf, "{s} {s} x{d}", .{ @tagName(codec), name, repeat });
        try b.out.print("{s:<36}{d:>8}ms{d:>8}ms{d:>8.2}x  ", .{ label, millis(ours), millis(theirs), ratio(ours, theirs) });
        if (diff.differ == 0) {
            try b.out.writeAll("identical\n");
        } else {
            try b.out.print("{d} of {d} values differ, max by {d}\n", .{ diff.differ, diff.count, diff.max });
        }
        try b.out.flush();
    }

    /// `preset` names one of the codec's option presets, or "" for the default options.
    fn encode(
        b: Bench,
        comptime codec: Codecs,
        comptime PixelFormat: type,
        name: []const u8,
        dimensions: Dimensions,
        repeat: usize,
        comptime preset: []const u8,
    ) !void {
        const data = try b.readResource(name);
        defer b.gpa.free(data);

        const image = try texzel.rawImageFromBuffer(b.gpa, PixelFormat, dimensions, data);
        defer image.deinit();

        const Options = codec.blockType().EncodeOptions;
        const options: Options = if (preset.len == 0) .{} else @field(Options, preset);

        const start = std.Io.Timestamp.now(b.io, .awake);
        for (0..repeat) |_| b.gpa.free(try texzel.encode(b.gpa, codec, PixelFormat, image, options));
        const ours = start.untilNow(b.io, .awake);

        const compressed = try texzel.encode(b.gpa, codec, PixelFormat, image, options);
        defer b.gpa.free(compressed);
        const decoded = try decodeWithBcdec(b.gpa, codec, compressed, dimensions, false);
        defer b.gpa.free(decoded.pixels);
        const diff = compare(codec, image.asBuffer(), @sizeOf(PixelFormat), decoded, dimensions);

        var label_buf: [64]u8 = undefined;
        const label = if (preset.len == 0)
            try std.fmt.bufPrint(&label_buf, "{s} {s} x{d}", .{ @tagName(codec), name, repeat })
        else
            try std.fmt.bufPrint(&label_buf, "{s} {s} {s} x{d}", .{ @tagName(codec), preset, name, repeat });
        try b.out.print("{s:<36}{d:>8}ms  ", .{ label, millis(ours) });

        const mse = diff.sum_sq / @as(f64, @floatFromInt(diff.count));
        if (Reference(codec).half) {
            // HDR values have no fixed peak, so PSNR doesn't mean much here
            try b.out.print("RMSE {d:.5}\n", .{@sqrt(mse)});
        } else if (mse == 0) {
            try b.out.writeAll("lossless\n");
        } else {
            try b.out.print("{d:.2} dB PSNR\n", .{10 * std.math.log10(255 * 255 / mse)});
        }
        try b.out.flush();
    }

    fn readResource(b: Bench, name: []const u8) ![]u8 {
        var path_buf: [256]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buf, "resources/{s}", .{name});
        return std.Io.Dir.cwd().readFileAlloc(b.io, path, b.gpa, .limited(64 << 20));
    }
};

fn millis(d: std.Io.Duration) u64 {
    return @intCast(@max(0, d.toMilliseconds()));
}

fn ratio(ours: std.Io.Duration, theirs: std.Io.Duration) f64 {
    return @as(f64, @floatFromInt(ours.toNanoseconds())) / @as(f64, @floatFromInt(@max(1, theirs.toNanoseconds())));
}

/// What bcdec writes per pixel for each codec.
fn Reference(comptime codec: Codecs) type {
    return struct {
        const block_size = @sizeOf(codec.blockType());
        const channels = switch (codec) {
            .bc4 => 1,
            .bc5 => 2,
            .bc6 => 3,
            else => 4,
        };
        // BC6 comes out as RGB halves, everything else as bytes
        const half = codec == .bc6;
        const pixel_size = channels * @as(usize, if (half) 2 else 1);

        fn decodeBlock(src: [*]const u8, dst: [*]u8, pitch: c_int, signed: bool) void {
            switch (codec) {
                .bc1 => bcdec.bcdec_bc1(src, dst, pitch),
                .bc2 => bcdec.bcdec_bc2(src, dst, pitch),
                .bc3 => bcdec.bcdec_bc3(src, dst, pitch),
                .bc4 => bcdec.bcdec_bc4(src, dst, pitch),
                .bc5 => bcdec.bcdec_bc5(src, dst, pitch),
                // This one takes its pitch in halves, not bytes
                .bc6 => bcdec.bcdec_bc6h_half(src, dst, @divExact(pitch, 2), @intFromBool(signed)),
                .bc7 => bcdec.bcdec_bc7(src, dst, pitch),
            }
        }
    };
}

const ReferenceImage = struct {
    pixels: []u8,
    stride: usize,
};

/// bcdec writes whole 4x4 blocks, so the image is padded out to a multiple of 4.
fn decodeWithBcdec(gpa: std.mem.Allocator, comptime codec: Codecs, data: []const u8, dimensions: Dimensions, signed: bool) !ReferenceImage {
    const R = Reference(codec);
    const blocks_x = (dimensions.width + 3) / 4;
    const blocks_y = (dimensions.height + 3) / 4;
    if (data.len < blocks_x * blocks_y * R.block_size) return error.SourceTooSmall;

    const stride = blocks_x * 4 * R.pixel_size;
    const pixels = try gpa.alloc(u8, stride * blocks_y * 4);
    for (0..blocks_y) |by| {
        for (0..blocks_x) |bx| {
            const src = data[(by * blocks_x + bx) * R.block_size ..];
            const dst = pixels[by * 4 * stride + bx * 4 * R.pixel_size ..];
            R.decodeBlock(src.ptr, dst.ptr, @intCast(stride), signed);
        }
    }
    return .{ .pixels = pixels, .stride = stride };
}

const Diff = struct {
    differ: usize = 0,
    count: usize = 0,
    max: f64 = 0,
    sum_sq: f64 = 0,
};

/// Compares the channels bcdec outputs. `ours` is tightly packed with `pixel_size` byte pixels.
fn compare(comptime codec: Codecs, ours: []const u8, pixel_size: usize, reference: ReferenceImage, dimensions: Dimensions) Diff {
    const R = Reference(codec);
    const channel_size: usize = if (R.half) 2 else 1;

    var diff: Diff = .{};
    for (0..dimensions.height) |y| {
        for (0..dimensions.width) |x| {
            const a = ours[(y * dimensions.width + x) * pixel_size ..];
            const b = reference.pixels[y * reference.stride + x * R.pixel_size ..];
            for (0..R.channels) |c| {
                const delta = @abs(channelValue(R.half, a[c * channel_size ..]) - channelValue(R.half, b[c * channel_size ..]));
                if (delta != 0) diff.differ += 1;
                diff.max = @max(diff.max, delta);
                diff.sum_sq += delta * delta;
                diff.count += 1;
            }
        }
    }
    return diff;
}

fn channelValue(comptime half: bool, bytes: []const u8) f64 {
    if (!half) return @floatFromInt(bytes[0]);
    const bits = std.mem.readInt(u16, bytes[0..2], .little);
    return @floatCast(@as(f16, @bitCast(bits)));
}

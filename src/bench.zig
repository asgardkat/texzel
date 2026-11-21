const std = @import("std");
const texzel = @import("texzel");

const Dimensions = texzel.core.Dimensions;
const R8U = texzel.pixel_formats.R8U;
const RG8U = texzel.pixel_formats.RG8U;
const RGBA8U = texzel.pixel_formats.RGBA8U;
const RGBA16F = texzel.pixel_formats.RGBA16F;

pub const std_options: std.Options = .{
    .log_level = .info,
};

const ziggy: Dimensions = .{ .width = 512, .height = 512 };
const zero: Dimensions = .{ .width = 500, .height = 501 };
const gradient: Dimensions = .{ .width = 960, .height = 480 };
const night: Dimensions = .{ .width = 1024, .height = 512 };

pub fn main(init: std.process.Init) !void {
    const b: Bench = .{ .gpa = init.gpa, .io = init.io };

    try b.decode(.bc1, RGBA8U, "ziggy.bc1", ziggy, 1000, "");
    try b.decode(.bc1, RGBA8U, "zero.bc1", zero, 1000, "");
    try b.decode(.bc1, RGBA8U, "ziggy.bc1a", ziggy, 1000, "");
    try b.decode(.bc2, RGBA8U, "ziggy.bc2", ziggy, 1000, "");
    try b.decode(.bc2, RGBA8U, "alpha_gradient.bc2", gradient, 1000, "");
    try b.decode(.bc3, RGBA8U, "ziggy.bc3", ziggy, 1000, "");
    try b.decode(.bc3, RGBA8U, "alpha_gradient.bc3", gradient, 1000, "");
    try b.decode(.bc4, R8U, "ziggy.bc4", ziggy, 1000, "");
    try b.decode(.bc5, RG8U, "ziggy.bc5", ziggy, 1000, "");
    try b.decode(.bc6, RGBA16F, "night.bc6u", night, 100, "");
    try b.decode(.bc6, RGBA16F, "night.bc6s", night, 100, "");
    try b.decode(.bc7, RGBA8U, "ziggy.bc7", ziggy, 100, "");
    try b.decode(.bc7, RGBA8U, "alpha_gradient.bc7", gradient, 100, "");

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

    /// `preset` names one of the codec's option presets, or "" for the default options.
    fn decode(
        b: Bench,
        comptime codec: texzel.Codecs,
        comptime PixelFormat: type,
        name: []const u8,
        dimensions: Dimensions,
        repeat: usize,
        comptime preset: []const u8,
    ) !void {
        const data = try b.readResource(name);
        defer b.gpa.free(data);

        const options = presetOptions(codec.blockType().DecodeOptions, preset);
        const start = std.Io.Timestamp.now(b.io, .awake);
        for (0..repeat) |_| {
            const image = try texzel.decode(b.gpa, codec, PixelFormat, dimensions, data, options);
            image.deinit();
        }
        report("decode", codec, preset, repeat, name, start.untilNow(b.io, .awake));
    }

    fn encode(
        b: Bench,
        comptime codec: texzel.Codecs,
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

        const options = presetOptions(codec.blockType().EncodeOptions, preset);
        const start = std.Io.Timestamp.now(b.io, .awake);
        for (0..repeat) |_| {
            const compressed = try texzel.encode(b.gpa, codec, PixelFormat, image, options);
            b.gpa.free(compressed);
        }
        report("encode", codec, preset, repeat, name, start.untilNow(b.io, .awake));
    }

    fn readResource(b: Bench, name: []const u8) ![]u8 {
        var path_buf: [256]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buf, "resources/{s}", .{name});
        return std.Io.Dir.cwd().readFileAlloc(b.io, path, b.gpa, .limited(64 << 20));
    }
};

fn presetOptions(comptime Options: type, comptime preset: []const u8) Options {
    return if (preset.len == 0) .{} else @field(Options, preset);
}

fn report(
    comptime action: []const u8,
    comptime codec: texzel.Codecs,
    comptime preset: []const u8,
    repeat: usize,
    name: []const u8,
    elapsed: std.Io.Duration,
) void {
    const label = @tagName(codec) ++ (if (preset.len > 0) " (" ++ preset ++ ")" else "");
    std.log.info("{s} {s} x {d} on {s} in {d}ms", .{ label, action, repeat, name, elapsed.toMilliseconds() });
}

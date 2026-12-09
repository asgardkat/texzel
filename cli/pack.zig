//! `texzel pack`: one texture from channels of others, like an ORM map from three greyscale maps.

const std = @import("std");
const texzel = @import("texzel");
const common = @import("common.zig");
const output = @import("output.zig");

const Ctx = common.Ctx;
const RGBA32F = texzel.pixel_formats.RGBA32F;

pub const help =
    \\Usage: texzel pack <out> [-r SRC] [-g SRC] [-b SRC] [-a SRC] [options]
    \\
    \\Builds a texture from channels of other files, like an ORM map from three greyscale maps.
    \\SRC is a file, which gives its red channel, a file and a channel like mask.png:a, or a
    \\number. Unset channels are 0, and alpha 1. Files must be the same size. Values are packed
    \\as stored, so sRGB isn't converted.
    \\
++ output.help_edits ++ "\n" ++ output.help_texture ++
    \\                          The format defaults to r8g8b8a8_unorm
    \\
    \\PNG, BMP, TGA and EXR:
    \\
++ output.help_image;

/// Where a channel comes from.
const Source = union(enum) {
    value: f32,
    file: struct { path: []const u8, channel: output.Channel },

    fn parse(ctx: Ctx, flag: []const u8, text: []const u8) !Source {
        if (std.fmt.parseFloat(f32, text)) |v| return .{ .value = v } else |_| {}
        // A colon and one letter is a channel, so Windows drive letters still work
        if (text.len > 2 and text[text.len - 2] == ':') {
            const channel: ?output.Channel = switch (std.ascii.toLower(text[text.len - 1])) {
                'r' => .r,
                'g' => .g,
                'b' => .b,
                'a' => .a,
                else => null,
            };
            if (channel) |c| return .{ .file = .{ .path = text[0 .. text.len - 2], .channel = c } };
        }
        if (text.len == 0) return ctx.fail("{s} needs a file or a number", .{flag});
        return .{ .file = .{ .path = text, .channel = .r } };
    }
};

pub fn run(ctx: Ctx, args: *common.Args) !void {
    var o: output.Output = .{};
    var sources: [4]Source = .{ .{ .value = 0 }, .{ .value = 0 }, .{ .value = 0 }, .{ .value = 1 } };
    var out: ?[]const u8 = null;
    next: while (args.next()) |arg| {
        for ([_][]const u8{ "-r", "-g", "-b", "-a" }, &sources) |flag, *s| if (std.mem.eql(u8, arg, flag)) {
            s.* = try .parse(ctx, arg, try args.value(arg));
            continue :next;
        };
        if (try o.take(args, arg)) continue;
        if (common.isFlag(arg)) return args.unknown("pack", arg);
        if (out != null) return ctx.fail("pack takes one output, then {s}", .{arg});
        out = arg;
    }
    const path = out orelse return ctx.fail("pack needs an output, see texzel help pack", .{});
    const out_type = common.FileType.of(path) orelse
        return ctx.fail("can't tell what to write from {s}, give it .dds, .ktx2, .png, .bmp, .tga or .exr", .{path});
    try o.check(ctx, out_type);

    // Each file's read once, however many channels it gives
    var files: std.StringArrayHashMapUnmanaged(*common.Image) = .empty;
    defer for (files.values()) |image| image.deinit();
    for (sources) |s| switch (s) {
        .value => {},
        .file => |f| if (!files.contains(f.path)) {
            var loaded = try common.load(ctx, f.path);
            defer loaded.deinit(ctx.gpa);
            const image = try (common.Pick{}).decode(ctx, loaded.texture);
            files.put(ctx.arena, f.path, image) catch |err| {
                image.deinit();
                return err;
            };
        },
    };
    if (files.count() == 0) return ctx.fail("pack needs at least one file to take its size from", .{});
    const dims = files.values()[0].dimensions;
    for (files.keys(), files.values()) |name, image| {
        const d = image.dimensions;
        if (d.width != dims.width or d.height != dims.height)
            return ctx.fail("{s} is {d} x {d}, not {d} x {d} like {s}", .{ name, d.width, d.height, dims.width, dims.height, files.keys()[0] });
    }

    const image = try common.Image.init(ctx.gpa, dims);
    defer image.deinit();
    for (image.data, 0..) |*p, i| {
        var v: [4]f32 = undefined;
        for (sources, &v) |s, *c| c.* = switch (s) {
            .value => |x| x,
            .file => |f| texel(files.get(f.path).?.data[i], f.channel),
        };
        p.* = .{ .r = v[0], .g = v[1], .b = v[2], .a = v[3] };
    }

    switch (out_type) {
        .texture => |file| {
            var images = try texzel.Images(RGBA32F).init(ctx.gpa, .{ .format = .r32g32b32a32_sfloat, .width = dims.width, .height = dims.height });
            defer images.deinit();
            @memcpy(images.get(0, 0).data, image.data);
            var texture = try o.encodeImages(ctx, images, .raw, .r8g8b8a8_unorm, .level_major);
            defer texture.deinit();
            try common.writeTexture(ctx, path, texture, file, o.texture);
        },
        .image => |file| try o.writeImage(ctx, path, file, image, .raw),
    }
}

fn texel(p: RGBA32F, c: output.Channel) f32 {
    return switch (c) {
        .r => p.r,
        .g => p.g,
        .b => p.b,
        .a => p.a,
        .zero => 0,
        .one => 1,
    };
}

test "sources are numbers, files, or files with a channel" {
    const ctx: Ctx = undefined;
    try std.testing.expectEqual(0.5, (try Source.parse(ctx, "-r", "0.5")).value);
    const plain = (try Source.parse(ctx, "-r", "C:/maps/ao.png")).file;
    try std.testing.expectEqualStrings("C:/maps/ao.png", plain.path);
    try std.testing.expectEqual(.r, plain.channel);
    const alpha = (try Source.parse(ctx, "-a", "diffuse.png:a")).file;
    try std.testing.expectEqualStrings("diffuse.png", alpha.path);
    try std.testing.expectEqual(.a, alpha.channel);
}

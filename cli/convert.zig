//! `texzel convert`: any file to any other, re-encoding, remaking mips and picking surfaces as asked.

const std = @import("std");
const texzel = @import("texzel");
const common = @import("common.zig");
const output = @import("output.zig");

const Ctx = common.Ctx;
const Texture = texzel.core.Texture;
const RGBA32F = texzel.pixel_formats.RGBA32F;

pub const help =
    \\Usage: texzel convert <in> <out> [options]
    \\
    \\The output's extension picks the file: .dds, .ktx2, .png, .bmp, .tga or .exr.
    \\
++ output.help_edits ++ "\n" ++ output.help_texture ++
    \\                          The format defaults to the input's
    \\
    \\PNG, BMP, TGA and EXR take one surface:
    \\
++ common.Pick.help ++ output.help_image ++
    \\
    \\sRGB colour becomes linear for float formats and EXR, and back for PNG, BMP and TGA.
    \\
;

pub fn run(ctx: Ctx, args: *common.Args) !void {
    var o: output.Output = .{};
    var pick: common.Pick = .{};
    var paths: [2][]const u8 = undefined;
    var path_count: usize = 0;
    while (args.next()) |arg| {
        if (try pick.take(args, arg)) {
            o.image_only = o.image_only orelse arg;
        } else if (try o.take(args, arg)) {
            continue;
        } else if (common.isFlag(arg)) {
            return args.unknown("convert", arg);
        } else if (path_count < 2) {
            paths[path_count] = arg;
            path_count += 1;
        } else {
            return ctx.fail("convert takes one input and one output, then {s}", .{arg});
        }
    }
    if (path_count != 2) return ctx.fail("convert needs an input and an output, see texzel help convert", .{});
    const in, const out = paths;
    const out_type = common.FileType.of(out) orelse
        return ctx.fail("can't tell what to write from {s}, give it .dds, .ktx2, .png, .bmp, .tga or .exr", .{out});
    try o.check(ctx, out_type);

    var loaded = try common.load(ctx, in);
    defer loaded.deinit(ctx.gpa);
    const from: common.Transfer = .of(loaded.texture.shape.format);
    switch (out_type) {
        .texture => |file| {
            var texture = try convertTexture(ctx, loaded.texture, o);
            defer texture.deinit();
            try common.writeTexture(ctx, out, texture, file, o.texture);
        },
        .image => |file| {
            const image = try pick.decode(ctx, loaded.texture);
            defer image.deinit();
            try o.writeImage(ctx, out, file, image, from);
        },
    }
}

/// `source` as `o` asks. A copy even when nothing changes, to free alike.
fn convertTexture(ctx: Ctx, source: Texture, o: output.Output) !Texture {
    const s = source.shape;
    if ((o.format == null or o.format == s.format) and !o.premultiply and !o.edits.any()) {
        const levels = o.newLevels(s.levels) orelse return copy(ctx, source);
        // The first level's kept as it is, so it isn't compressed twice
        return texzel.regenerateMips(ctx.gpa, source, o.mipOptions(levels)) catch |err|
            ctx.fail("can't make mips: {s}", .{common.describe(err)});
    }
    var images = texzel.decodeTexture(ctx.gpa, RGBA32F, source, ctx.threads) catch |err|
        return ctx.fail("can't decode {t}: {s}", .{ s.format, common.describe(err) });
    defer images.deinit();
    return o.encodeImages(ctx, images, .of(s.format), s.format, source.order);
}

fn copy(ctx: Ctx, source: Texture) !Texture {
    const s = source.shape;
    var t = try Texture.alloc(ctx.gpa, s, source.order);
    errdefer t.deinit();
    for (0..s.items()) |item| for (0..s.levels) |level| {
        const l: u32 = @intCast(level);
        @memcpy(try t.surfaceMut(item, l), try source.surface(item, l));
    };
    return t;
}

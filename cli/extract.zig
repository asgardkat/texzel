//! `texzel extract`: every surface of a texture as its own image.

const std = @import("std");
const texzel = @import("texzel");
const common = @import("common.zig");

pub const help =
    \\Usage: texzel extract <in> [dir] [options]
    \\
    \\Writes every mip, layer, face and slice as an image, named like
    \\  sky_layer1_px_mip2_slice0.png
    \\leaving out the parts the texture doesn't have. The directory defaults to the current one.
    \\
    \\  --as png|bmp|tga|exr    File type. Default: EXR for float formats, PNG for the rest
    \\
;

const face_names = [6][]const u8{ "px", "nx", "py", "ny", "pz", "nz" };

pub fn run(ctx: common.Ctx, args: *common.Args) !void {
    var file: ?texzel.FileFormat = null;
    var in: ?[]const u8 = null;
    var dir: []const u8 = ".";
    var dir_given = false;
    while (args.next()) |arg| {
        if (std.mem.eql(u8, arg, "--as")) {
            file = try args.choice(arg, texzel.FileFormat);
        } else if (common.isFlag(arg)) {
            return args.unknown("extract", arg);
        } else if (in == null) {
            in = arg;
        } else if (!dir_given) {
            dir = arg;
            dir_given = true;
        } else {
            return ctx.fail("extract takes an input and a directory, then {s}", .{arg});
        }
    }
    const path = in orelse return ctx.fail("extract needs a file, see texzel help extract", .{});

    var loaded = try common.load(ctx, path);
    defer loaded.deinit(ctx.gpa);
    const s = loaded.texture.shape;
    const from: common.Transfer = .of(s.format);
    const as: texzel.FileFormat = file orelse if (from == .linear) .exr else .png;
    const to: common.Transfer = if (as == .exr) .linear else .srgb;

    std.Io.Dir.cwd().createDirPath(ctx.io, dir) catch |err| return ctx.fail("can't make {s}: {t}", .{ dir, err });
    const stem = std.fs.path.stem(path);
    for (0..s.layers) |layer| for (0..if (s.cube) 6 else 1) |face| for (0..s.levels) |level| {
        const depth = s.levelDimensions(@intCast(level)).depth;
        for (0..depth) |slice| {
            var name: std.Io.Writer.Allocating = .init(ctx.arena);
            const w = &name.writer;
            try w.writeAll(stem);
            if (s.layers > 1) try w.print("_layer{d}", .{layer});
            if (s.cube) try w.print("_{s}", .{face_names[face]});
            if (s.levels > 1) try w.print("_mip{d}", .{level});
            if (depth > 1) try w.print("_slice{d}", .{slice});
            try w.print(".{t}", .{as});
            const out = try std.fs.path.join(ctx.arena, &.{ dir, name.written() });

            const pick: common.Pick = .{ .level = @intCast(level), .layer = @intCast(layer), .face = @intCast(face), .slice = @intCast(slice) };
            const image = try pick.decode(ctx, loaded.texture);
            defer image.deinit();
            common.retransfer(image.data, from, to);
            try common.writeImage(ctx, out, image, as, .{});
            try ctx.out.print("{s}\n", .{out});
        }
    };
}

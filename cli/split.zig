//! `texzel split`: each channel of a texture as its own greyscale image.

const std = @import("std");
const texzel = @import("texzel");
const common = @import("common.zig");

pub const help =
    \\Usage: texzel split <in> [dir] [options]
    \\
    \\Writes each channel as a greyscale image, named like albedo_r.png, with values as stored.
    \\Alpha is left out when it's all 1. The directory defaults to the current one.
    \\
    \\  --as png|bmp|tga|exr    File type. Default: PNG
    \\
++ common.Pick.help;

pub fn run(ctx: common.Ctx, args: *common.Args) !void {
    var as: texzel.FileFormat = .png;
    var pick: common.Pick = .{};
    var in: ?[]const u8 = null;
    var dir: ?[]const u8 = null;
    while (args.next()) |arg| {
        if (try pick.take(args, arg)) continue;
        if (std.mem.eql(u8, arg, "--as")) {
            as = try args.choice(arg, texzel.FileFormat);
        } else if (common.isFlag(arg)) {
            return args.unknown("split", arg);
        } else if (in == null) {
            in = arg;
        } else if (dir == null) {
            dir = arg;
        } else {
            return ctx.fail("split takes an input and a directory, then {s}", .{arg});
        }
    }
    const path = in orelse return ctx.fail("split needs a file, see texzel help split", .{});

    var loaded = try common.load(ctx, path);
    defer loaded.deinit(ctx.gpa);
    const image = try pick.decode(ctx, loaded.texture);
    defer image.deinit();
    const grey = try common.Image.init(ctx.gpa, image.dimensions);
    defer grey.deinit();

    const out_dir = dir orelse ".";
    std.Io.Dir.cwd().createDirPath(ctx.io, out_dir) catch |err| return ctx.fail("can't make {s}: {t}", .{ out_dir, err });
    const stem = std.fs.path.stem(path);
    inline for (.{ "r", "g", "b", "a" }) |c| {
        const all_one = for (image.data) |p| {
            if (@field(p, c) != 1) break false;
        } else true;
        if (!(std.mem.eql(u8, c, "a") and all_one)) {
            for (grey.data, image.data) |*g, p| {
                const v = @field(p, c);
                g.* = .{ .r = v, .g = v, .b = v, .a = 1 };
            }
            const name = try std.fmt.allocPrint(ctx.arena, "{s}_" ++ c ++ ".{t}", .{ stem, as });
            const out = try std.fs.path.join(ctx.arena, &.{ out_dir, name });
            try common.writeImage(ctx, out, grey, as, .{});
            try ctx.out.print("{s}\n", .{out});
        }
    }
}

//! `texzel compare`: how far apart two surfaces are, per channel.

const std = @import("std");
const common = @import("common.zig");
const RGBA32F = @import("texzel").pixel_formats.RGBA32F;

pub const help =
    \\Usage: texzel compare <a> <b> [options]
    \\
    \\Decodes one surface of each and shows the largest difference, RMSE and PSNR of each channel,
    \\with 1 as the peak. The files can be any format, but must be the same size. If one holds sRGB
    \\colour and the other linear, the second is converted to match the first.
    \\
++ common.Pick.help ++
    \\  --min-psnr DB           Fail if RGB's PSNR is below this, for scripts
    \\
;

pub const Stats = struct {
    max: [4]f64 = @splat(0),
    squares: [4]f64 = @splat(0),
    count: usize = 0,

    pub fn of(a: []const RGBA32F, b: []const RGBA32F) Stats {
        var s: Stats = .{ .count = a.len };
        for (a, b) |x, y| {
            const d = [4]f64{ x.r - y.r, x.g - y.g, x.b - y.b, x.a - y.a };
            for (d, 0..) |v, c| {
                s.max[c] = @max(s.max[c], @abs(v));
                s.squares[c] += v * v;
            }
        }
        return s;
    }

    /// Mean square error of the channels from `first` to `last`.
    pub fn mse(s: Stats, first: usize, last: usize) f64 {
        var sum: f64 = 0;
        for (s.squares[first .. last + 1]) |q| sum += q;
        return sum / @as(f64, @floatFromInt(s.count * (last - first + 1)));
    }

    /// Infinite when they match.
    pub fn psnr(s: Stats, first: usize, last: usize) f64 {
        const m = s.mse(first, last);
        return if (m == 0) std.math.inf(f64) else -10 * std.math.log10(m);
    }
};

pub fn run(ctx: common.Ctx, args: *common.Args) !void {
    var pick: common.Pick = .{};
    var min_psnr: ?f32 = null;
    var paths: [2][]const u8 = undefined;
    var path_count: usize = 0;
    while (args.next()) |arg| {
        if (try pick.take(args, arg)) continue;
        if (std.mem.eql(u8, arg, "--min-psnr")) {
            min_psnr = try args.float(arg);
        } else if (common.isFlag(arg)) {
            return args.unknown("compare", arg);
        } else if (path_count < 2) {
            paths[path_count] = arg;
            path_count += 1;
        } else {
            return ctx.fail("compare takes two files, then {s}", .{arg});
        }
    }
    if (path_count != 2) return ctx.fail("compare needs two files, see texzel help compare", .{});

    var images: [2]*common.Image = undefined;
    var transfers: [2]common.Transfer = undefined;
    for (paths, &images, &transfers, 0..) |path, *image, *transfer, i| {
        var loaded = try common.load(ctx, path);
        defer loaded.deinit(ctx.gpa);
        transfer.* = .of(loaded.texture.shape.format);
        image.* = pick.decode(ctx, loaded.texture) catch |err| {
            if (i == 1) images[0].deinit();
            return err;
        };
    }
    defer for (images) |image| image.deinit();
    common.retransfer(images[1].data, transfers[1], transfers[0]);
    const a, const b = .{ images[0].dimensions, images[1].dimensions };
    if (a.width != b.width or a.height != b.height)
        return ctx.fail("they're different sizes, {d} x {d} and {d} x {d}", .{ a.width, a.height, b.width, b.height });

    const stats: Stats = .of(images[0].data, images[1].data);
    const w = ctx.out;
    try w.print("{s:<8}{s:>12}{s:>12}{s:>12}\n", .{ "channel", "max diff", "rmse", "psnr" });
    for ("rgba", 0..) |name, c| {
        try w.print("{c:<8}{d:>12.5}{d:>12.5}", .{ name, stats.max[c], @sqrt(stats.mse(c, c)) });
        try printPsnr(w, stats.psnr(c, c));
    }
    try w.print("{s:<8}{s:>12}{d:>12.5}", .{ "rgb", "", @sqrt(stats.mse(0, 2)) });
    const rgb = stats.psnr(0, 2);
    try printPsnr(w, rgb);
    if (min_psnr) |min| if (rgb < min) {
        try w.flush();
        return ctx.fail("RGB's PSNR {d:.2} dB is below {d:.2}", .{ rgb, min });
    };
}

fn printPsnr(w: *std.Io.Writer, v: f64) !void {
    if (std.math.isInf(v)) return w.print("{s:>12}\n", .{"same"});
    try w.print("{d:>9.2} dB\n", .{v});
}

test "stats measure each channel and match as infinite" {
    const P = RGBA32F;
    const a = [_]P{ .{ .r = 1, .g = 0, .b = 0, .a = 1 }, .{ .r = 0, .g = 0, .b = 0, .a = 1 } };
    const b = [_]P{ .{ .r = 0.9, .g = 0, .b = 0, .a = 1 }, .{ .r = 0, .g = 0, .b = 0, .a = 1 } };
    const s: Stats = .of(&a, &b);
    try std.testing.expectApproxEqAbs(0.1, s.max[0], 1e-6);
    try std.testing.expectApproxEqAbs(0.005, s.mse(0, 0), 1e-6);
    try std.testing.expect(std.math.isInf(s.psnr(3, 3)));
    try std.testing.expectApproxEqAbs(-10 * std.math.log10(0.005 / 3.0), s.psnr(0, 2), 1e-3);
}

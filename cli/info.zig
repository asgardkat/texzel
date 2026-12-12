//! `texzel info`: what's in each file.

const std = @import("std");
const texzel = @import("texzel");
const common = @import("common.zig");

pub const help =
    \\Usage: texzel info <file>...
    \\
    \\Shows each file's format, size, mips, layers, faces and alpha.
    \\
;

pub fn run(ctx: common.Ctx, args: *common.Args) !void {
    var any = false;
    while (args.next()) |arg| {
        if (common.isFlag(arg)) return args.unknown("info", arg);
        if (any) try ctx.out.writeByte('\n');
        any = true;
        var loaded = try common.load(ctx, arg);
        defer loaded.deinit(ctx.gpa);
        try show(ctx.out, arg, loaded);
    }
    if (!any) return ctx.fail("info needs a file, see texzel help info", .{});
}

fn show(w: *std.Io.Writer, path: []const u8, loaded: common.Loaded) !void {
    const s = loaded.texture.shape;
    const f = s.format;
    try w.print("{s}\n", .{path});
    try w.print("  file     {s}, {Bi:.1}\n", .{ kindName(loaded.kind), loaded.bytes.len });
    try w.print("  format   {t}", .{f});
    if (f.toDxgi()) |d| try w.print(", DXGI {d}", .{@backingInt(d)});
    if (f.toVulkan()) |v| try w.print(", Vulkan {d}", .{v});
    try w.writeByte('\n');
    try w.print("  size     {d} x {d}", .{ s.width, s.height });
    if (s.dimension == .texture3d) try w.print(" x {d}", .{s.depth});
    if (s.dimension == .texture1d) try w.writeAll(", 1D");
    try w.writeByte('\n');
    try w.print("  mips     {d} of {d}\n", .{ s.levels, s.fullLevels() });
    if (s.cube) {
        try w.print("  cubes    {d}\n", .{s.layers});
    } else if (s.layers > 1) {
        try w.print("  layers   {d}\n", .{s.layers});
    }
    try w.print("  alpha    {s}\n", .{switch (s.alpha) {
        .unknown => "not given",
        .straight => "straight",
        .premultiplied => "premultiplied",
        .opaque_ => "opaque",
        .custom => "custom",
        _ => "unknown value",
    }});
    try w.print("  data     {Bi:.1}\n", .{s.dataSize()});
}

fn kindName(kind: texzel.container.Kind) []const u8 {
    return switch (kind) {
        .dds => "DDS",
        .ktx2 => "KTX2",
        .exr => "EXR",
        .png => "PNG",
        .jpeg => "JPEG",
        .bmp => "BMP",
        .tga => "TGA",
    };
}

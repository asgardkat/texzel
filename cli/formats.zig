//! `texzel formats`: every format and what texzel does with it.

const std = @import("std");
const texzel = @import("texzel");
const common = @import("common.zig");

const Format = texzel.core.Format;
const RGBA32F = texzel.pixel_formats.RGBA32F;

pub const help =
    \\Usage: texzel formats [filter]...
    \\
    \\Lists every format, or those whose names hold any filter, with its block size and bytes, and
    \\whether texzel decodes and encodes it and DDS and KTX2 hold it.
    \\
;

pub fn run(ctx: common.Ctx, args: *common.Args) !void {
    var filters: std.ArrayList([]const u8) = .empty;
    while (args.next()) |arg| {
        if (common.isFlag(arg)) return args.unknown("formats", arg);
        try filters.append(ctx.arena, arg);
    }
    const w = ctx.out;
    try w.print("{s:<28}{s:>7}{s:>7}{s:>8}{s:>8}{s:>6}{s:>6}\n", .{ "format", "block", "bytes", "decode", "encode", "dds", "ktx2" });
    var shown: usize = 0;
    for (std.enums.values(Format)) |f| {
        if (!matches(@tagName(f), filters.items)) continue;
        shown += 1;
        const b = f.block();
        var size: [8]u8 = undefined;
        const block = if (b.width == 1 and b.height == 1) "" else try std.fmt.bufPrint(&size, "{d}x{d}", .{ b.width, b.height });
        try w.print("{s:<28}{s:>7}{d:>7}{s:>8}{s:>8}{s:>6}{s:>6}\n", .{
            @tagName(f),
            block,
            b.bytes,
            yes(try decodes(ctx.gpa, f)),
            yes(try encodes(ctx.gpa, f)),
            yes(f.toDxgi() != null),
            yes(f.toVulkan() != null),
        });
    }
    if (shown == 0) return ctx.fail("no format names hold {s}", .{filters.items[0]});
}

fn matches(name: []const u8, filters: []const []const u8) bool {
    if (filters.len == 0) return true;
    for (filters) |f| if (std.mem.indexOf(u8, name, f) != null) return true;
    return false;
}

fn yes(b: bool) []const u8 {
    return if (b) "yes" else "-";
}

/// One block's worth, to see if texzel takes it.
fn sample(f: Format) texzel.core.Dimensions {
    const b = f.block();
    return .{ .width = b.width, .height = b.height };
}

fn decodes(gpa: std.mem.Allocator, f: Format) !bool {
    const bytes = try gpa.alloc(u8, f.imageSize(sample(f)));
    defer gpa.free(bytes);
    @memset(bytes, 0);
    const image = texzel.decodeSurface(gpa, RGBA32F, f, sample(f), bytes, .{}) catch |err| return if (err == error.OutOfMemory) err else false;
    image.deinit();
    return true;
}

fn encodes(gpa: std.mem.Allocator, f: Format) !bool {
    const image = try common.Image.init(gpa, sample(f));
    defer image.deinit();
    @memset(image.data, .{ .r = 0.5, .g = 0.5, .b = 0.5, .a = 1 });
    const bytes = texzel.encodeSurface(gpa, f, RGBA32F, image, .{}) catch |err| return if (err == error.OutOfMemory) err else false;
    gpa.free(bytes);
    return true;
}

//! The texzel command line: inspect, convert, extract and compare textures.

const std = @import("std");
const common = @import("common.zig");

const commands = .{
    .{ "info", @import("info.zig") },
    .{ "convert", @import("convert.zig") },
    .{ "extract", @import("extract.zig") },
    .{ "split", @import("split.zig") },
    .{ "pack", @import("pack.zig") },
    .{ "compare", @import("compare.zig") },
    .{ "formats", @import("formats.zig") },
};

const usage =
    \\texzel: read, convert and write GPU textures
    \\
    \\Usage: texzel <command> [options]
    \\
    \\Commands:
    \\  info <file>...          Show each file's format, size, mips, layers and alpha
    \\  convert <in> <out>      Convert a texture or image, picked by the output's extension
    \\  extract <in> [dir]      Write every surface as an image
    \\  split <in> [dir]        Write each channel as a greyscale image
    \\  pack <out> -r -g -b -a  Build a texture from channels of other files
    \\  compare <a> <b>         Show how far apart two textures are, per channel
    \\  formats [filter]...     List the formats and what texzel does with each
    \\  help [command]          Show a command's options
    \\
    \\Files: DDS, KTX2, PNG, EXR, BMP and TGA, and JPEG to read.
    \\Any command takes --no-threads to use one thread.
    \\
;

pub fn main(init: std.process.Init) !u8 {
    var out_buf: [4096]u8 = undefined;
    var err_buf: [1024]u8 = undefined;
    var out: std.Io.File.Writer = .initStreaming(.stdout(), init.io, &out_buf);
    var err: std.Io.File.Writer = .initStreaming(.stderr(), init.io, &err_buf);

    const all = try init.minimal.args.toSlice(init.arena.allocator());
    var args: std.ArrayList([]const u8) = .empty;
    var threads = true;
    for (all[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--no-threads")) threads = false else try args.append(init.arena.allocator(), arg);
    }
    const ctx: common.Ctx = .{
        .gpa = init.gpa,
        .arena = init.arena.allocator(),
        .io = init.io,
        .threads = if (threads) init.io else null,
        .out = &out.interface,
        .err = &err.interface,
    };

    run(ctx, args.items) catch |e| {
        out.interface.flush() catch {};
        if (e != error.Reported) {
            err.interface.print("texzel: {s}\n", .{common.describe(e)}) catch {};
            err.interface.flush() catch {};
        }
        return 1;
    };
    try out.interface.flush();
    return 0;
}

fn run(ctx: common.Ctx, args: []const []const u8) !void {
    if (args.len == 0) return ctx.out.writeAll(usage);
    const name = args[0];
    var rest: common.Args = .{ .ctx = ctx, .list = args[1..] };
    if (isHelp(name)) {
        const of = rest.next() orelse return ctx.out.writeAll(usage);
        inline for (commands) |c| if (std.mem.eql(u8, of, c[0])) return ctx.out.writeAll(c[1].help);
        return ctx.fail("no command {s}, see texzel help", .{of});
    }
    inline for (commands) |c| if (std.mem.eql(u8, name, c[0])) {
        for (rest.list) |arg| if (isHelp(arg)) return ctx.out.writeAll(c[1].help);
        return c[1].run(ctx, &rest);
    };
    return ctx.fail("no command {s}, see texzel help", .{name});
}

fn isHelp(arg: []const u8) bool {
    return std.mem.eql(u8, arg, "help") or std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help");
}

test {
    inline for (commands) |c| std.testing.refAllDecls(c[1]);
    std.testing.refAllDecls(common);
    std.testing.refAllDecls(@import("output.zig"));
}

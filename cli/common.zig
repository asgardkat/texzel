//! What the commands share: their context, arguments, files, and colour transfer.

const std = @import("std");
const texzel = @import("texzel");

const Format = texzel.core.Format;
const Texture = texzel.core.Texture;
const RGBA32F = texzel.pixel_formats.RGBA32F;
pub const Image = texzel.core.RawImageData(RGBA32F);

pub const Ctx = struct {
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    io: std.Io,
    /// Spreads encoding and decoding over threads, null for one
    threads: ?std.Io,
    out: *std.Io.Writer,
    err: *std.Io.Writer,

    /// Prints a message to stderr and gives `error.Reported`, which exits with 1.
    pub fn fail(ctx: Ctx, comptime fmt: []const u8, args: anytype) error{Reported} {
        ctx.err.print("texzel: " ++ fmt ++ "\n", args) catch {};
        ctx.err.flush() catch {};
        return error.Reported;
    }
};

/// A command's arguments, taken in order.
pub const Args = struct {
    ctx: Ctx,
    list: []const []const u8,
    at: usize = 0,

    pub fn next(a: *Args) ?[]const u8 {
        if (a.at == a.list.len) return null;
        defer a.at += 1;
        return a.list[a.at];
    }

    /// The value after `flag`.
    pub fn value(a: *Args, flag: []const u8) ![]const u8 {
        return a.next() orelse a.ctx.fail("{s} needs a value", .{flag});
    }

    pub fn int(a: *Args, flag: []const u8) !u32 {
        const v = try a.value(flag);
        return std.fmt.parseInt(u32, v, 10) catch a.ctx.fail("{s} takes a whole number, not {s}", .{ flag, v });
    }

    pub fn float(a: *Args, flag: []const u8) !f32 {
        const v = try a.value(flag);
        return std.fmt.parseFloat(f32, v) catch a.ctx.fail("{s} takes a number, not {s}", .{ flag, v });
    }

    pub fn choice(a: *Args, flag: []const u8, comptime E: type) !E {
        const v = try a.value(flag);
        return std.meta.stringToEnum(E, v) orelse a.ctx.fail("{s} takes {s}, not {s}", .{ flag, comptime names(E), v });
    }

    /// Fails on an option the command doesn't know.
    pub fn unknown(a: *Args, command: []const u8, arg: []const u8) error{Reported} {
        return a.ctx.fail("{s} has no option {s}, see texzel help {s}", .{ command, arg, command });
    }
};

/// `name` in capitals, like a file type.
pub fn upper(ctx: Ctx, name: []const u8) []const u8 {
    return std.ascii.allocUpperString(ctx.arena, name) catch name;
}

pub fn isFlag(arg: []const u8) bool {
    return arg.len > 1 and arg[0] == '-';
}

fn names(comptime E: type) []const u8 {
    var s: []const u8 = "";
    for (std.meta.fieldNames(E), 0..) |name, i| s = s ++ (if (i == 0) "" else ", ") ++ name;
    return s;
}

/// A format by name, or a failure listing the names it starts.
pub fn parseFormat(ctx: Ctx, name: []const u8) !Format {
    if (std.meta.stringToEnum(Format, name)) |f| return f;
    var close: std.Io.Writer.Allocating = .init(ctx.arena);
    for (std.enums.values(Format)) |f| if (std.mem.startsWith(u8, @tagName(f), name)) {
        try close.writer.print(" {t}", .{f});
    };
    if (close.written().len > 0) return ctx.fail("no format {s}, did you mean one of{s}?", .{ name, close.written() });
    return ctx.fail("no format {s}, see texzel formats", .{name});
}

/// A file read whole. A DDS texture points into its bytes.
pub const Loaded = struct {
    bytes: []u8,
    kind: texzel.container.Kind,
    texture: Texture,

    pub fn deinit(l: *Loaded, gpa: std.mem.Allocator) void {
        l.texture.deinit();
        gpa.free(l.bytes);
    }
};

pub fn load(ctx: Ctx, path: []const u8) !Loaded {
    const bytes = std.Io.Dir.cwd().readFileAlloc(ctx.io, path, ctx.gpa, .unlimited) catch |err|
        return ctx.fail("can't read {s}: {t}", .{ path, err });
    errdefer ctx.gpa.free(bytes);
    const kind = texzel.container.kindOf(bytes) orelse
        return ctx.fail("{s} isn't a DDS, KTX2, PNG, EXR, BMP or TGA file", .{path});
    const texture = texzel.readTexture(ctx.gpa, bytes, .{}) catch |err|
        return ctx.fail("can't read {s}: {s}", .{ path, describe(err) });
    return .{ .bytes = bytes, .kind = kind, .texture = texture };
}

/// What a failure means, for messages.
pub fn describe(err: anyerror) []const u8 {
    return switch (err) {
        error.OutOfMemory => "out of memory",
        error.InvalidImage => "the file is damaged or not what it claims",
        error.TooBig => "it's bigger than texzel reads, 16384 a side or 4 GiB",
        error.UnsupportedFormat => "texzel doesn't handle that format there",
        error.InvalidShape => "its sizes and counts don't go together",
        error.TruncatedData => "it's cut short",
        else => @errorName(err),
    };
}

/// What a file's extension says it holds.
pub const FileType = union(enum) {
    texture: enum { dds, ktx2 },
    image: texzel.FileFormat,

    pub fn of(path: []const u8) ?FileType {
        const ext = std.fs.path.extension(path);
        const all = .{ .{ ".dds", FileType{ .texture = .dds } }, .{ ".ktx2", FileType{ .texture = .ktx2 } }, .{ ".png", FileType{ .image = .png } }, .{ ".bmp", FileType{ .image = .bmp } }, .{ ".tga", FileType{ .image = .tga } }, .{ ".exr", FileType{ .image = .exr } } };
        inline for (all) |e| if (std.ascii.eqlIgnoreCase(ext, e[0])) return e[1];
        return null;
    }
};

pub const TextureWrite = struct {
    dx10: bool = false,
    zlib: bool = false,
};

/// Writes `texture` as a DDS or KTX2 file.
pub fn writeTexture(ctx: Ctx, path: []const u8, texture: Texture, file: @FieldType(FileType, "texture"), options: TextureWrite) !void {
    var out: std.Io.Writer.Allocating = .init(ctx.gpa);
    defer out.deinit();
    const written = switch (file) {
        .dds => texzel.container.dds.write(&out.writer, texture, .{ .header = if (options.dx10) .dx10 else .auto }),
        .ktx2 => texzel.container.ktx2.write(ctx.gpa, &out.writer, texture, .{ .supercompression = if (options.zlib) .zlib else .none }),
    };
    written catch |err| return switch (err) {
        error.UnsupportedFormat => ctx.fail("{s} can't hold this {t} texture", .{ upper(ctx, @tagName(file)), texture.shape.format }),
        else => ctx.fail("can't write {s}: {s}", .{ path, describe(err) }),
    };
    try save(ctx, path, out.written());
}

pub const ImageWrite = struct {
    /// EXR as 32 bit floats
    float: bool = false,
    rle: bool = true,
};

/// Writes `image` as a PNG, BMP, TGA or EXR file. EXR gets alpha only if it isn't all 1.
pub fn writeImage(ctx: Ctx, path: []const u8, image: *const Image, file: texzel.FileFormat, options: ImageWrite) !void {
    const bytes = switch (file) {
        inline else => |f| texzel.writeFile(ctx.gpa, f, RGBA32F, image, switch (f) {
            .png, .bmp => .{},
            .tga => .{ .rle = options.rle },
            .exr => .{ .alpha = hasAlpha(image), .float = options.float },
        }),
    } catch |err| return ctx.fail("can't write {s}: {s}", .{ path, describe(err) });
    defer ctx.gpa.free(bytes);
    try save(ctx, path, bytes);
}

fn save(ctx: Ctx, path: []const u8, bytes: []const u8) !void {
    std.Io.Dir.cwd().writeFile(ctx.io, .{ .sub_path = path, .data = bytes }) catch |err|
        return ctx.fail("can't write {s}: {t}", .{ path, err });
}

fn hasAlpha(image: *const Image) bool {
    for (image.data) |p| if (p.a != 1) return true;
    return false;
}

/// How a format's values relate to light.
pub const Transfer = enum {
    srgb,
    /// Floats in linear light
    linear,
    /// Whatever they were stored as, like normals or masks
    raw,

    pub fn of(format: Format) Transfer {
        if (format.isSrgb()) return .srgb;
        return switch (format.info().numeric) {
            .sfloat, .ufloat => .linear,
            else => .raw,
        };
    }
};

/// Re-encodes colour between sRGB and linear light. Raw values stay as they are.
pub fn retransfer(pixels: []RGBA32F, from: Transfer, to: Transfer) void {
    if (from == to or from == .raw or to == .raw) return;
    const conv = texzel.core.conversion;
    const f = if (to == .linear) &conv.srgbToLinear else &conv.linearToSrgb;
    for (pixels) |*p| {
        p.r = f(p.r);
        p.g = f(p.g);
        p.b = f(p.b);
    }
}

/// Which surface of a texture to take: a level of one face of one layer, and a slice of a volume.
pub const Pick = struct {
    level: u32 = 0,
    layer: u32 = 0,
    face: u32 = 0,
    slice: u32 = 0,

    pub const help =
        \\  --level N, --layer N    Which mip and array layer. Default 0
        \\  --face N, --slice N     Which cube face, from +X -X +Y -Y +Z -Z, and volume slice
        \\
    ;

    /// Takes `arg` and its value if it's one of the flags that pick a surface.
    pub fn take(p: *Pick, args: *Args, arg: []const u8) !bool {
        inline for (.{ "level", "layer", "face", "slice" }) |name| {
            if (std.mem.eql(u8, arg, "--" ++ name)) {
                @field(p, name) = try args.int(arg);
                return true;
            }
        }
        return false;
    }

    /// The picked surface as floats, as stored, after checking `texture` has it.
    pub fn decode(p: Pick, ctx: Ctx, texture: Texture) !*Image {
        const s = texture.shape;
        if (p.level >= s.levels) return ctx.fail("--level {d} is past the last, {d}", .{ p.level, s.levels - 1 });
        if (p.layer >= s.layers) return ctx.fail("--layer {d} is past the last, {d}", .{ p.layer, s.layers - 1 });
        if (s.cube and p.face >= 6) return ctx.fail("--face {d} is past the last, 5", .{p.face});
        if (!s.cube and p.face != 0) return ctx.fail("--face is only for cubemaps", .{});
        const dims = s.levelDimensions(p.level);
        if (p.slice >= dims.depth) return ctx.fail("--slice {d} is past the last, {d}", .{ p.slice, dims.depth - 1 });

        const bytes = texture.surface(s.item(p.layer, p.face), p.level) catch |err| return ctx.fail("can't read the surface: {s}", .{describe(err)});
        const volume = texzel.decodeSurface(ctx.gpa, RGBA32F, s.format, dims, bytes, .{ .io = ctx.threads }) catch |err|
            return ctx.fail("can't decode {t}: {s}", .{ s.format, describe(err) });
        if (dims.depth == 1) return volume;
        defer volume.deinit();
        const image = try Image.init(ctx.gpa, dims.slice());
        const n = dims.slice().size();
        @memcpy(image.data, volume.data[p.slice * n ..][0..n]);
        return image;
    }
};

test "file types come from extensions, in any case" {
    try std.testing.expectEqual(FileType{ .texture = .ktx2 }, FileType.of("a/b.KTX2").?);
    try std.testing.expectEqual(FileType{ .image = .exr }, FileType.of("sky.exr").?);
    try std.testing.expectEqual(null, FileType.of("photo.jpg"));
}

test "sRGB and linear convert both ways, raw stays" {
    var p = [_]RGBA32F{.{ .r = 0.5, .g = 1, .b = 0, .a = 0.5 }};
    retransfer(&p, .srgb, .raw);
    try std.testing.expectEqual(0.5, p[0].r);
    retransfer(&p, .srgb, .linear);
    try std.testing.expectApproxEqAbs(0.214, p[0].r, 0.001);
    try std.testing.expectEqual(0.5, p[0].a);
    retransfer(&p, .linear, .srgb);
    try std.testing.expectApproxEqAbs(0.5, p[0].r, 0.001);
}

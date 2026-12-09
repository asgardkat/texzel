//! What convert and pack share: the options for what they write, edits to pixels, and writing.

const std = @import("std");
const texzel = @import("texzel");
const common = @import("common.zig");

const Ctx = common.Ctx;
const Format = texzel.core.Format;
const Texture = texzel.core.Texture;
const RGBA32F = texzel.pixel_formats.RGBA32F;
const Transfer = texzel.Transfer;

pub const help_edits =
    \\Edits, made first, in this order:
    \\  --dilate N|all          Spread kept colour N texels into empty ones, or fill them all
    \\  --key COLOR             Texels of this colour are empty, not clear ones. #rrggbb or r,g,b
    \\  --swizzle XXXX          Channels from r, g, b, a, 0 or 1, like bgra or rrr1
    \\
;

pub const help_texture =
    \\DDS and KTX2:
    \\  -f, --format NAME       Format to write, see texzel formats
    \\  --mips                  Make a full mip chain
    \\  --levels N              Make N levels, 1 to drop mips
    \\  --normals xyz|xy        Mips renormalize normals. xy rebuilds Z, as for BC5
    \\  --alpha-cutoff V        Mips keep the first level's share of alpha at or above V
    \\  --srgb, --linear        Average mips in linear light, or as stored. Default: from the data
    \\  --no-bleed              Don't spread colour into clear texels of mips
    \\  --premultiply           Multiply colour by alpha
    \\  --quality fast|basic|slow
    \\                          BC6 and BC7 speed against quality. Default: basic
    \\  --opaque                BC7 spends every bit on colour
    \\  --dx10                  DDS always gets a DX10 header
    \\  --zlib                  KTX2 levels compressed with zlib
    \\
;

pub const help_image =
    \\  --float                 EXR as 32 bit floats instead of halves
    \\  --no-rle                TGA uncompressed
    \\
;

pub fn parseSwizzle(ctx: Ctx, text: []const u8) ![4]texzel.Channel {
    if (text.len != 4) return ctx.fail("--swizzle takes four of r, g, b, a, 0 or 1, not {s}", .{text});
    var out: [4]texzel.Channel = undefined;
    for (text, &out) |c, *o| o.* = switch (std.ascii.toLower(c)) {
        'r' => .r,
        'g' => .g,
        'b' => .b,
        'a' => .a,
        '0' => .zero,
        '1' => .one,
        else => return ctx.fail("--swizzle takes r, g, b, a, 0 or 1, not {c}", .{c}),
    };
    return out;
}

/// `#rrggbb`, `rrggbb` or `r,g,b` from 0 to 255.
pub fn parseColour(text: []const u8) ?RGBA32F {
    var v: [3]u8 = undefined;
    const hex = if (std.mem.startsWith(u8, text, "#")) text[1..] else text;
    if (hex.len == 6) hex: {
        for (&v, 0..) |*c, i| c.* = std.fmt.parseInt(u8, hex[i * 2 ..][0..2], 16) catch break :hex;
        return of(v);
    }
    var parts = std.mem.splitScalar(u8, text, ',');
    for (&v) |*c| c.* = std.fmt.parseInt(u8, std.mem.trim(u8, parts.next() orelse return null, " "), 10) catch return null;
    if (parts.next() != null) return null;
    return of(v);
}

fn of(v: [3]u8) RGBA32F {
    return .{ .r = @as(f32, @floatFromInt(v[0])) / 255, .g = @as(f32, @floatFromInt(v[1])) / 255, .b = @as(f32, @floatFromInt(v[2])) / 255 };
}

/// The options for what a command writes.
pub const Output = struct {
    convert: texzel.ConvertOptions = .{},
    texture: common.TextureWrite = .{},
    image: common.ImageWrite = .{},
    /// Rings to dilate, null inside for all, and the colour that's empty
    dilate: ?(?u32) = null,
    key: ?RGBA32F = null,
    /// The first option given that only DDS and KTX2 take, and the first that only images take
    texture_only: ?[]const u8 = null,
    image_only: ?[]const u8 = null,

    /// Takes `arg` and its value if it's one of the output options.
    pub fn take(o: *Output, args: *common.Args, arg: []const u8) !bool {
        const ctx = args.ctx;
        const is = struct {
            fn is(a: []const u8, names: []const []const u8) bool {
                for (names) |n| if (std.mem.eql(u8, a, n)) return true;
                return false;
            }
        }.is;
        if (is(arg, &.{"--dilate"})) {
            const v = try args.value(arg);
            o.dilate = if (std.mem.eql(u8, v, "all")) @as(?u32, null) else std.fmt.parseInt(u32, v, 10) catch
                return ctx.fail("--dilate takes a number of texels or all, not {s}", .{v});
        } else if (is(arg, &.{"--key"})) {
            const v = try args.value(arg);
            o.key = parseColour(v) orelse return ctx.fail("--key takes #rrggbb or r,g,b, not {s}", .{v});
        } else if (is(arg, &.{"--swizzle"})) {
            o.convert.edits.swizzle = try parseSwizzle(ctx, try args.value(arg));
        } else if (is(arg, &.{ "--float", "--no-rle" })) {
            o.image_only = o.image_only orelse arg;
            if (is(arg, &.{"--float"})) o.image.float = true else o.image.rle = false;
        } else if (is(arg, &.{ "-f", "--format" })) {
            o.convert.format = try common.parseFormat(ctx, try args.value(arg));
        } else if (is(arg, &.{"--mips"})) {
            o.convert.levels = 0;
        } else if (is(arg, &.{"--levels"})) {
            o.convert.levels = try args.int(arg);
            if (o.convert.levels == 0) return ctx.fail("--levels takes 1 or more, or use --mips for a full chain", .{});
        } else if (is(arg, &.{"--normals"})) {
            o.convert.mip.normals = switch (try args.choice(arg, enum { xyz, xy })) {
                .xyz => .xyz,
                .xy => .xy,
            };
        } else if (is(arg, &.{"--alpha-cutoff"})) {
            o.convert.mip.alpha_cutoff = try args.float(arg);
        } else if (is(arg, &.{"--srgb"})) {
            o.convert.mip.srgb = true;
        } else if (is(arg, &.{"--linear"})) {
            o.convert.mip.srgb = false;
        } else if (is(arg, &.{"--no-bleed"})) {
            o.convert.mip.bleed = false;
        } else if (is(arg, &.{"--premultiply"})) {
            o.convert.premultiply = true;
        } else if (is(arg, &.{"--quality"})) {
            o.convert.encode.quality = try args.choice(arg, @FieldType(texzel.EncodeSurfaceOptions, "quality"));
        } else if (is(arg, &.{"--opaque"})) {
            o.convert.encode.opaque_ = true;
        } else if (is(arg, &.{"--dx10"})) {
            o.texture.dx10 = true;
        } else if (is(arg, &.{"--zlib"})) {
            o.texture.zlib = true;
        } else {
            return false;
        }
        if (!is(arg, &.{ "--dilate", "--key", "--swizzle", "--float", "--no-rle" })) o.texture_only = o.texture_only orelse arg;
        return true;
    }

    /// Checks the options go together and suit `file`.
    pub fn check(o: *Output, ctx: Ctx, file: common.FileType) !void {
        if (o.key != null and o.dilate == null) return ctx.fail("--key goes with --dilate", .{});
        if (o.dilate) |margin| o.convert.edits.dilate = .{ .margin = margin, .key = o.key };
        o.convert.encode.io = ctx.threads;
        switch (file) {
            .texture => |f| if (o.image_only) |flag| return ctx.fail("{s} is for PNG, BMP, TGA and EXR, not {s}", .{ flag, common.upper(ctx, @tagName(f)) }),
            .image => |f| if (o.texture_only) |flag| return ctx.fail("{s} is for DDS and KTX2, not {s}", .{ flag, common.upper(ctx, @tagName(f)) }),
        }
    }

    /// `texture` converted as asked, to `default` if no format's given.
    pub fn convertTexture(o: Output, ctx: Ctx, texture: Texture, default: Format) !Texture {
        var options = o.convert;
        const target = options.format orelse default;
        options.format = target;
        return texzel.convert(ctx.gpa, texture, options) catch |err| {
            if (err == error.UnsupportedFormat and !try canEncode(ctx.gpa, target)) return ctx.fail("can't encode {t}, only decode it", .{target});
            return ctx.fail("can't convert {t} to {t}: {s}", .{ texture.shape.format, target, common.describe(err) });
        };
    }

    /// Writes `image`, stored as `from` has it, edited, as a PNG, BMP, TGA or EXR.
    pub fn writeImage(o: Output, ctx: Ctx, path: []const u8, file: texzel.FileFormat, image: *common.Image, from: Transfer) !void {
        o.convert.edits.apply(ctx.gpa, image) catch |err| return ctx.fail("can't edit: {s}", .{common.describe(err)});
        texzel.retransfer(image.data, from, if (file == .exr) .linear else .srgb);
        try common.writeImage(ctx, path, image, file, o.image);
    }
};

/// Whether texzel encodes `format`, tried on one block.
pub fn canEncode(gpa: std.mem.Allocator, format: Format) !bool {
    const b = format.block();
    const image = try common.Image.init(gpa, .{ .width = b.width, .height = b.height });
    defer image.deinit();
    @memset(image.data, .{ .r = 0.5, .g = 0.5, .b = 0.5, .a = 1 });
    const bytes = texzel.encodeSurface(gpa, format, RGBA32F, image, .{}) catch |err| return if (err == error.OutOfMemory) err else false;
    gpa.free(bytes);
    return true;
}

test "colours parse as hex or decimal" {
    try std.testing.expectEqual(RGBA32F{ .r = 1, .g = 0, .b = 0 }, parseColour("#ff0000").?);
    try std.testing.expectEqual(RGBA32F{ .r = 0, .g = 1, .b = 0 }, parseColour("00FF00").?);
    try std.testing.expectEqual(RGBA32F{ .r = 0, .g = 0, .b = 1 }, parseColour("0, 0,255").?);
    try std.testing.expectEqual(null, parseColour("#ff00"));
    try std.testing.expectEqual(null, parseColour("1,2,3,4"));
    try std.testing.expectEqual(null, parseColour("300,0,0"));
}

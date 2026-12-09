//! What convert and pack share: the options for what they write, edits to pixels, and writing.

const std = @import("std");
const texzel = @import("texzel");
const common = @import("common.zig");

const Ctx = common.Ctx;
const Format = texzel.core.Format;
const Texture = texzel.core.Texture;
const RGBA32F = texzel.pixel_formats.RGBA32F;
const Images = texzel.Images(RGBA32F);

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

pub const Channel = enum { r, g, b, a, zero, one };

/// Changes to pixels before they're written.
pub const Edits = struct {
    /// Rings to dilate, null inside for all
    dilate: ?(?u32) = null,
    key: ?RGBA32F = null,
    swizzle: ?[4]Channel = null,

    pub fn any(e: Edits) bool {
        return e.dilate != null or e.swizzle != null;
    }

    pub fn apply(e: Edits, ctx: Ctx, image: *common.Image) !void {
        if (e.dilate) |margin| texzel.core.mips.bleed(ctx.gpa, RGBA32F, image, .{ .margin = margin, .key = e.key }) catch |err|
            return ctx.fail("can't dilate: {s}", .{common.describe(err)});
        if (e.swizzle) |sw| for (image.data) |*p| {
            const v = [4]f32{ p.r, p.g, p.b, p.a };
            p.* = .{ .r = channel(v, sw[0]), .g = channel(v, sw[1]), .b = channel(v, sw[2]), .a = channel(v, sw[3]) };
        };
    }
};

fn channel(v: [4]f32, c: Channel) f32 {
    return switch (c) {
        .zero => 0,
        .one => 1,
        else => v[@backingInt(c)],
    };
}

pub fn parseSwizzle(ctx: Ctx, text: []const u8) ![4]Channel {
    if (text.len != 4) return ctx.fail("--swizzle takes four of r, g, b, a, 0 or 1, not {s}", .{text});
    var out: [4]Channel = undefined;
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
    format: ?Format = null,
    /// 0 for a full chain, null to keep the input's
    levels: ?u32 = null,
    mip: texzel.MipOptions = .{},
    premultiply: bool = false,
    encode: texzel.EncodeSurfaceOptions = .{},
    texture: common.TextureWrite = .{},
    image: common.ImageWrite = .{},
    edits: Edits = .{},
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
            o.edits.dilate = if (std.mem.eql(u8, v, "all")) @as(?u32, null) else std.fmt.parseInt(u32, v, 10) catch
                return ctx.fail("--dilate takes a number of texels or all, not {s}", .{v});
        } else if (is(arg, &.{"--key"})) {
            const v = try args.value(arg);
            o.edits.key = parseColour(v) orelse return ctx.fail("--key takes #rrggbb or r,g,b, not {s}", .{v});
        } else if (is(arg, &.{"--swizzle"})) {
            o.edits.swizzle = try parseSwizzle(ctx, try args.value(arg));
        } else if (is(arg, &.{ "--float", "--no-rle" })) {
            o.image_only = o.image_only orelse arg;
            if (is(arg, &.{"--float"})) o.image.float = true else o.image.rle = false;
        } else if (is(arg, &.{ "-f", "--format" })) {
            o.format = try common.parseFormat(ctx, try args.value(arg));
        } else if (is(arg, &.{"--mips"})) {
            o.levels = 0;
        } else if (is(arg, &.{"--levels"})) {
            o.levels = try args.int(arg);
            if (o.levels == 0) return ctx.fail("--levels takes 1 or more, or use --mips for a full chain", .{});
        } else if (is(arg, &.{"--normals"})) {
            o.mip.normals = switch (try args.choice(arg, enum { xyz, xy })) {
                .xyz => .xyz,
                .xy => .xy,
            };
        } else if (is(arg, &.{"--alpha-cutoff"})) {
            o.mip.alpha_cutoff = try args.float(arg);
        } else if (is(arg, &.{"--srgb"})) {
            o.mip.srgb = true;
        } else if (is(arg, &.{"--linear"})) {
            o.mip.srgb = false;
        } else if (is(arg, &.{"--no-bleed"})) {
            o.mip.bleed = false;
        } else if (is(arg, &.{"--premultiply"})) {
            o.premultiply = true;
        } else if (is(arg, &.{"--quality"})) {
            o.encode.quality = try args.choice(arg, @FieldType(texzel.EncodeSurfaceOptions, "quality"));
        } else if (is(arg, &.{"--opaque"})) {
            o.encode.opaque_ = true;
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
        if (o.edits.key != null and o.edits.dilate == null) return ctx.fail("--key goes with --dilate", .{});
        o.encode.io = ctx.threads;
        switch (file) {
            .texture => |f| if (o.image_only) |flag| return ctx.fail("{s} is for PNG, BMP, TGA and EXR, not {s}", .{ flag, common.upper(ctx, @tagName(f)) }),
            .image => |f| if (o.texture_only) |flag| return ctx.fail("{s} is for DDS and KTX2, not {s}", .{ flag, common.upper(ctx, @tagName(f)) }),
        }
    }

    /// Levels to make, null to keep them. Mip options alone remake the chain, or make a full one.
    pub fn newLevels(o: Output, have: u32) ?u32 {
        const mip_flags = o.mip.normals != .none or o.mip.alpha_cutoff != null or o.mip.srgb != null or !o.mip.bleed;
        return o.levels orelse if (mip_flags) (if (have > 1) have else 0) else null;
    }

    pub fn mipOptions(o: Output, levels: ?u32) texzel.MipOptions {
        var mip = o.mip;
        mip.levels = levels orelse 0;
        mip.encode = o.encode;
        // Normals are data even in an sRGB file like a PNG
        if (mip.normals != .none) mip.srgb = mip.srgb orelse false;
        return mip;
    }

    /// `images`, stored as `from` has them, edited and encoded to the asked format or `default`.
    pub fn encodeImages(o: Output, ctx: Ctx, images_: Images, from: common.Transfer, default: Format, order: texzel.core.texture.Order) !Texture {
        var images = images_;
        const target = o.format orelse default;
        for (images.images) |image| try o.edits.apply(ctx, image);
        var to: common.Transfer = .of(target);
        for (images.images) |image| common.retransfer(image.data, from, to);
        // Values stored as they were keep the input's meaning
        if (to == .raw) to = from;
        images.shape.format = target;
        if (o.premultiply) images.premultiply() catch |err| return ctx.fail("can't premultiply: {s}", .{common.describe(err)});

        const levels = o.newLevels(images.shape.levels);
        var mipped: ?Images = null;
        defer if (mipped) |*m| m.deinit();
        if (levels != null) {
            var mip = o.mipOptions(levels);
            mip.srgb = mip.srgb orelse (to == .srgb);
            mipped = texzel.generateMips(ctx.gpa, RGBA32F, images, mip) catch |err|
                return ctx.fail("can't make mips: {s}", .{common.describe(err)});
        }
        return texzel.encodeTexture(ctx.gpa, RGBA32F, mipped orelse images, target, order, o.encode) catch |err| switch (err) {
            error.UnsupportedFormat => ctx.fail("can't encode {t}, only decode it", .{target}),
            else => ctx.fail("can't encode {t}: {s}", .{ target, common.describe(err) }),
        };
    }

    /// Writes `image`, stored as `from` has it, edited, as a PNG, BMP, TGA or EXR.
    pub fn writeImage(o: Output, ctx: Ctx, path: []const u8, file: texzel.FileFormat, image: *common.Image, from: common.Transfer) !void {
        try o.edits.apply(ctx, image);
        common.retransfer(image.data, from, if (file == .exr) .linear else .srgb);
        try common.writeImage(ctx, path, image, file, o.image);
    }
};

test "colours parse as hex or decimal" {
    try std.testing.expectEqual(RGBA32F{ .r = 1, .g = 0, .b = 0 }, parseColour("#ff0000").?);
    try std.testing.expectEqual(RGBA32F{ .r = 0, .g = 1, .b = 0 }, parseColour("00FF00").?);
    try std.testing.expectEqual(RGBA32F{ .r = 0, .g = 0, .b = 1 }, parseColour("0, 0,255").?);
    try std.testing.expectEqual(null, parseColour("#ff00"));
    try std.testing.expectEqual(null, parseColour("1,2,3,4"));
    try std.testing.expectEqual(null, parseColour("300,0,0"));
}

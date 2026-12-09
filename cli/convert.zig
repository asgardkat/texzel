//! `texzel convert`: any file to any other, re-encoding, remaking mips and picking surfaces as asked.

const std = @import("std");
const texzel = @import("texzel");
const common = @import("common.zig");

const Ctx = common.Ctx;
const Format = texzel.core.Format;
const Texture = texzel.core.Texture;
const RGBA32F = texzel.pixel_formats.RGBA32F;

pub const help =
    \\Usage: texzel convert <in> <out> [options]
    \\
    \\The output's extension picks the file: .dds, .ktx2, .png, .bmp, .tga or .exr.
    \\
    \\DDS and KTX2:
    \\  -f, --format NAME       Format to write, see texzel formats. Default: the input's
    \\  --mips                  Make a full mip chain
    \\  --levels N              Make N levels, 1 to drop mips
    \\  --normals xyz|xy        Mips renormalize normals. xy rebuilds Z, as for BC5
    \\  --alpha-cutoff V        Mips keep the first level's share of alpha at or above V
    \\  --srgb, --linear        Average mips in linear light, or as stored. Default: from the data
    \\  --no-bleed              Don't spread colour into clear texels
    \\  --premultiply           Multiply colour by alpha
    \\  --quality fast|basic|slow
    \\                          BC6 and BC7 speed against quality. Default: basic
    \\  --opaque                BC7 spends every bit on colour
    \\  --dx10                  DDS always gets a DX10 header
    \\  --zlib                  KTX2 levels compressed with zlib
    \\
    \\PNG, BMP, TGA and EXR take one surface:
++ common.Pick.help ++
    \\  --float                 EXR as 32 bit floats instead of halves
    \\  --no-rle                TGA uncompressed
    \\
    \\sRGB colour becomes linear for float formats and EXR, and back for PNG, BMP and TGA.
    \\
;

const Options = struct {
    format: ?Format = null,
    /// 0 for a full chain, null to keep the input's
    levels: ?u32 = null,
    mip: texzel.MipOptions = .{},
    premultiply: bool = false,
    encode: texzel.EncodeSurfaceOptions = .{},
    texture: common.TextureWrite = .{},
    image: common.ImageWrite = .{},
    pick: common.Pick = .{},
    /// The first option given that only DDS and KTX2 take, and the first that only images take
    texture_only: ?[]const u8 = null,
    image_only: ?[]const u8 = null,
};

pub fn run(ctx: Ctx, args: *common.Args) !void {
    var o: Options = .{};
    var paths: [2][]const u8 = undefined;
    var path_count: usize = 0;
    while (args.next()) |arg| {
        const is = struct {
            fn is(a: []const u8, names: []const []const u8) bool {
                for (names) |n| if (std.mem.eql(u8, a, n)) return true;
                return false;
            }
        }.is;
        if (try o.pick.take(args, arg)) {
            o.image_only = o.image_only orelse arg;
            continue;
        }
        if (is(arg, &.{ "--float", "--no-rle" })) {
            o.image_only = o.image_only orelse arg;
            if (is(arg, &.{"--float"})) o.image.float = true else o.image.rle = false;
            continue;
        }
        if (!common.isFlag(arg)) {
            if (path_count == 2) return ctx.fail("convert takes one input and one output, then {s}", .{arg});
            paths[path_count] = arg;
            path_count += 1;
            continue;
        }
        o.texture_only = o.texture_only orelse arg;
        if (is(arg, &.{ "-f", "--format" })) {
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
            return args.unknown("convert", arg);
        }
    }
    if (path_count != 2) return ctx.fail("convert needs an input and an output, see texzel help convert", .{});
    const in, const out = paths;
    const out_type = common.FileType.of(out) orelse
        return ctx.fail("can't tell what to write from {s}, give it .dds, .ktx2, .png, .bmp, .tga or .exr", .{out});

    var loaded = try common.load(ctx, in);
    defer loaded.deinit(ctx.gpa);
    o.encode.io = ctx.threads;
    switch (out_type) {
        .texture => |file| {
            if (o.image_only) |flag| return ctx.fail("{s} is for PNG, BMP, TGA and EXR, not {s}", .{ flag, common.upper(ctx, @tagName(file)) });
            var texture = try convertTexture(ctx, loaded.texture, o);
            defer texture.deinit();
            try common.writeTexture(ctx, out, texture, file, o.texture);
        },
        .image => |file| {
            if (o.texture_only) |flag| return ctx.fail("{s} is for DDS and KTX2, not {s}", .{ flag, common.upper(ctx, @tagName(file)) });
            const image = try o.pick.decode(ctx, loaded.texture);
            defer image.deinit();
            const to: common.Transfer = if (file == .exr) .linear else .srgb;
            common.retransfer(image.data, .of(loaded.texture.shape.format), to);
            try common.writeImage(ctx, out, image, file, o.image);
        },
    }
}

/// `source` as the format and mips `o` asks for. A copy even when nothing changes, to free alike.
fn convertTexture(ctx: Ctx, source: Texture, o: Options) !Texture {
    const s = source.shape;
    const target = o.format orelse s.format;
    const mip_flags = o.mip.normals != .none or o.mip.alpha_cutoff != null or o.mip.srgb != null or !o.mip.bleed;
    // Mip options alone remake the input's chain, or a full one if it has none
    const levels: ?u32 = o.levels orelse if (mip_flags) (if (s.levels > 1) s.levels else 0) else null;
    var mip = o.mip;
    mip.levels = levels orelse 0;
    mip.encode = o.encode;
    // Normals are data even in an sRGB file like a PNG
    if (mip.normals != .none) mip.srgb = mip.srgb orelse false;

    if (target == s.format and !o.premultiply) {
        if (levels == null) return copy(ctx, source);
        // The first level's kept as it is, so it isn't compressed twice
        return texzel.regenerateMips(ctx.gpa, source, mip) catch |err| ctx.fail("can't make mips: {s}", .{common.describe(err)});
    }

    var images = texzel.decodeTexture(ctx.gpa, RGBA32F, source, ctx.threads) catch |err|
        return ctx.fail("can't decode {t}: {s}", .{ s.format, common.describe(err) });
    defer images.deinit();
    const from: common.Transfer = .of(s.format);
    var to: common.Transfer = .of(target);
    for (images.images) |image| common.retransfer(image.data, from, to);
    // Values stored as they were keep the input's meaning
    if (to == .raw) to = from;
    images.shape.format = target;
    if (o.premultiply) images.premultiply() catch |err| return ctx.fail("can't premultiply: {s}", .{common.describe(err)});

    if (levels != null) {
        mip.srgb = mip.srgb orelse (to == .srgb);
        const mipped = texzel.generateMips(ctx.gpa, RGBA32F, images, mip) catch |err|
            return ctx.fail("can't make mips: {s}", .{common.describe(err)});
        images.deinit();
        images = mipped;
    }
    return texzel.encodeTexture(ctx.gpa, RGBA32F, images, target, source.order, o.encode) catch |err| switch (err) {
        error.UnsupportedFormat => ctx.fail("can't encode {t}, only decode it", .{target}),
        else => ctx.fail("can't encode {t}: {s}", .{ target, common.describe(err) }),
    };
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

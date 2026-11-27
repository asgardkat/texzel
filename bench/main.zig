//! Times texzel against other texture libraries. Run with `zig build bench -Doptimize=ReleaseFast`.
//!
//! Decoders are checked against texzel's output. Encoders, texzel's included, are scored by decoding
//! their output with an independent decoder (bcdec for BCn, etcdec for ETC2/EAC) and comparing it to
//! the source, so the quality numbers never trust texzel's own decoder.
//!
//! Arguments after `--` filter rows by substring, e.g. `zig build bench -Doptimize=ReleaseFast -- etc2 "decode bc7"`.
//! `--min-ms=N` sets how long each measurement runs for (default 300).

const std = @import("std");
const texzel = @import("texzel");
const c = @import("libs");

const Codecs = texzel.Codecs;
const Dimensions = texzel.core.Dimensions;
const pf = texzel.pixel_formats;

const ziggy: Dimensions = .{ .width = 512, .height = 512 };
const zero: Dimensions = .{ .width = 500, .height = 501 };
const gradient: Dimensions = .{ .width = 960, .height = 480 };
const night: Dimensions = .{ .width = 1024, .height = 512 };

pub fn main(init: std.process.Init) !void {
    var buf: [4096]u8 = undefined;
    var stdout: std.Io.File.Writer = .init(.stdout(), init.io, &buf);

    var filters: std.ArrayList([]const u8) = .empty;
    var min_ms: u64 = 300;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args[1..]) |arg| {
        if (std.mem.startsWith(u8, arg, "--min-ms=")) {
            min_ms = try std.fmt.parseInt(u64, arg["--min-ms=".len..], 10);
        } else {
            try filters.append(init.arena.allocator(), arg);
        }
    }

    c.bc7enc_bench_init();
    c.rgbcx_bench_init();

    const b: Bench = .{
        .gpa = init.gpa,
        .io = init.io,
        .out = &stdout.interface,
        .filters = filters.items,
        .min_ns = min_ms * std.time.ns_per_ms,
    };

    try b.out.print("Times are per image, each side writing into an output it reuses. The ratio is texzel's time\n", .{});
    try b.out.print("over theirs, so lower is better for texzel.\n", .{});
    try b.out.print("Encode ratios are against the first texzel row.\n", .{});

    try b.out.print("\n{s:<34}{s:>10}  {s:<" ++ detail_width ++ "}{s:>8}\n", .{ "decode", "ms", "output vs texzel", "ratio" });
    try b.decode(.bc1, pf.RGBA8U, "ziggy.bc1", ziggy, .{});
    try b.decode(.bc1, pf.RGBA8U, "zero.bc1", zero, .{});
    try b.decode(.bc1, pf.RGBA8U, "ziggy.bc1a", ziggy, .{});
    try b.decode(.bc2, pf.RGBA8U, "ziggy.bc2", ziggy, .{});
    try b.decode(.bc2, pf.RGBA8U, "alpha_gradient.bc2", gradient, .{});
    try b.decode(.bc3, pf.RGBA8U, "ziggy.bc3", ziggy, .{});
    try b.decode(.bc3, pf.RGBA8U, "alpha_gradient.bc3", gradient, .{});
    try b.decode(.bc4, pf.R8U, "ziggy.bc4", ziggy, .{});
    try b.decode(.bc5, pf.RG8U, "ziggy.bc5", ziggy, .{});
    try b.decode(.bc6, pf.RGBA16F, "night.bc6u", night, .{ .is_signed = false });
    try b.decode(.bc6, pf.RGBA16F, "night.bc6s", night, .{ .is_signed = true });
    try b.decode(.bc7, pf.RGBA8U, "ziggy.bc7", ziggy, .{});
    try b.decode(.bc7, pf.RGBA8U, "alpha_gradient.bc7", gradient, .{});
    try b.decode(.etc1, pf.RGBA8U, "ziggy.etc1", ziggy, .{});
    try b.decode(.etc1, pf.RGBA8U, "night.etc1", night, .{});
    try b.decode(.etc2_rgb, pf.RGBA8U, "ziggy.etc2", ziggy, .{});
    try b.decode(.etc2_rgb, pf.RGBA8U, "night.etc2", night, .{});
    try b.decode(.etc2_rgba1, pf.RGBA8U, "ziggy.etc2a1", ziggy, .{});
    try b.decode(.etc2_rgba, pf.RGBA8U, "ziggy.etc2a8", ziggy, .{});
    try b.decode(.etc2_rgba, pf.RGBA8U, "alpha_gradient.etc2a8", gradient, .{});
    try b.decode(.eac_r11, pf.R16U, "ziggy.eacr", ziggy, .{});
    try b.decode(.eac_rg11, pf.RG16U, "ziggy.eacrg", ziggy, .{});
    try b.decode(.astc_4x4, pf.RGBA8U, "ziggy.astc4x4", ziggy, .{});
    try b.decode(.astc_6x5, pf.RGBA8U, "ziggy.astc6x5", ziggy, .{});
    try b.decode(.astc_8x8, pf.RGBA8U, "ziggy.astc8x8", ziggy, .{});
    try b.decode(.astc_12x12, pf.RGBA8U, "ziggy.astc12x12", ziggy, .{});
    try b.decode(.astc_6x6, pf.RGBA8U, "night.astc6x6", night, .{});
    try b.decode(.astc_5x4, pf.RGBA8U, "alpha_gradient.astc5x4", gradient, .{});
    try b.decode(.astc_10x8, pf.RGBA8U, "alpha_gradient.astc10x8", gradient, .{});
    try b.decode(.astc_hdr_4x4, pf.RGBA16F, "night.astchdr4x4", night, .{});
    try b.decode(.astc_hdr_6x6, pf.RGBA16F, "night.astchdr6x6", night, .{});
    try b.decode(.astc_hdr_12x12, pf.RGBA16F, "night.astchdr12x12", night, .{});
    try b.decode(.astc_hdr_6x6, pf.RGBA16F, "alpha_gradient.astchdr6x6", gradient, .{});

    try b.out.print("\n{s:<34}{s:>10}  {s:<" ++ detail_width ++ "}{s:>8}\n", .{ "encode", "ms", "quality, decoded by bcdec/etcdec", "ratio" });
    try b.encode(.bc1, pf.RGBA8U, "ziggy.rgba", ziggy, &.{""});
    try b.encode(.bc1, pf.RGBA8U, "night.rgba", night, &.{""});
    try b.encode(.bc2, pf.RGBA8U, "ziggy.rgba", ziggy, &.{""});
    try b.encode(.bc2, pf.RGBA8U, "alpha_gradient.rgba", gradient, &.{""});
    try b.encode(.bc3, pf.RGBA8U, "ziggy.rgba", ziggy, &.{""});
    try b.encode(.bc3, pf.RGBA8U, "alpha_gradient.rgba", gradient, &.{""});
    try b.encode(.bc4, pf.R8U, "ziggy.r", ziggy, &.{""});
    try b.encode(.bc5, pf.RG8U, "ziggy.rg", ziggy, &.{""});
    try b.encode(.bc6, pf.RGBA16F, "night.rgba16f", night, &.{ "fast", "basic", "slow" });
    try b.encode(.bc7, pf.RGBA8U, "night.rgba", night, &.{ "opaque_fast", "opaque_basic", "opaque_slow" });
    try b.encode(.bc7, pf.RGBA8U, "ziggy.rgba", ziggy, &.{ "alpha_fast", "alpha_basic", "alpha_slow" });
    try b.encode(.bc7, pf.RGBA8U, "alpha_gradient.rgba", gradient, &.{ "alpha_fast", "alpha_basic", "alpha_slow" });
    try b.encode(.etc1, pf.RGBA8U, "ziggy.rgba", ziggy, &.{""});
    try b.encode(.etc1, pf.RGBA8U, "night.rgba", night, &.{""});
    try b.encode(.etc2_rgb, pf.RGBA8U, "ziggy.rgba", ziggy, &.{""});
    try b.encode(.etc2_rgb, pf.RGBA8U, "night.rgba", night, &.{""});
    try b.encode(.etc2_rgba1, pf.RGBA8U, "ziggy.rgba", ziggy, &.{""});
    try b.encode(.etc2_rgba, pf.RGBA8U, "ziggy.rgba", ziggy, &.{""});
    try b.encode(.etc2_rgba, pf.RGBA8U, "alpha_gradient.rgba", gradient, &.{""});
    try b.encode(.eac_r11, pf.R8U, "ziggy.r", ziggy, &.{""});
    try b.encode(.eac_rg11, pf.RG8U, "ziggy.rg", ziggy, &.{""});
}

/// Width of the output and quality column, so the ratio lines up after it.
const detail_width = "48";

const Bench = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    out: *std.Io.Writer,
    filters: []const []const u8,
    min_ns: u64,

    fn wanted(b: Bench, label: []const u8) bool {
        if (b.filters.len == 0) return true;
        for (b.filters) |f| if (std.mem.indexOf(u8, label, f) != null) return true;
        return false;
    }

    fn decode(
        b: Bench,
        comptime codec: Codecs,
        comptime PixelFormat: type,
        name: []const u8,
        dimensions: Dimensions,
        options: codec.blockType().DecodeOptions,
    ) !void {
        var label_buf: [96]u8 = undefined;
        const label = try std.fmt.bufPrint(&label_buf, "decode {s} {s}", .{ @tagName(codec), name });
        if (!b.wanted(label)) return;

        const data = try b.readResource(name);
        defer b.gpa.free(data);

        try b.out.print("{s} {s}\n", .{ @tagName(codec), name });

        // Every side decodes into an output it reuses, so allocating and faulting in fresh pages isn't
        // timed. The warm up run in `time` touches it first.
        const image = try texzel.newRawImage(b.gpa, PixelFormat, dimensions);
        defer image.deinit();

        const Ctx = struct { data: []const u8, dimensions: Dimensions, options: codec.blockType().DecodeOptions, pixels: []PixelFormat };
        const ours = try b.time(Ctx{ .data = data, .dimensions = dimensions, .options = options, .pixels = image.data }, struct {
            fn run(ctx: Ctx) !void {
                try texzel.block.helpers.decodeInto(codec.blockType(), PixelFormat, ctx.dimensions, ctx.data, ctx.options, ctx.pixels);
            }
        }.run);
        try b.row("texzel", ours, "", null);

        const our_view: View = .{ .pixels = image.asBuffer(), .stride = dimensions.width * @sizeOf(PixelFormat), .layout = comptime layoutOf(PixelFormat) };

        const signed = if (codec == .bc6) options.is_signed else false;
        for (decodersFor(codec, signed)) |decoder| {
            if (decoder.whole_blocks_only and !wholeBlocks(dimensions)) {
                try b.out.print("  {s:<32}{s:>10}\n", .{ decoder.name, "needs a multiple of 4" });
                continue;
            }

            const out = try decoderOutput(b.gpa, decoder, dimensions);
            defer b.gpa.free(out.backing);

            const DecoderCtx = struct { decoder: Decoder, data: []const u8, dimensions: Dimensions, out: DecoderOutput };
            const theirs = try b.time(DecoderCtx{ .decoder = decoder, .data = data, .dimensions = dimensions, .out = out }, struct {
                fn run(ctx: DecoderCtx) !void {
                    ctx.decoder.run(ctx.data, ctx.dimensions, ctx.out.bytes, ctx.out.stride);
                }
            }.run);

            const diff = compare(our_view, out.view(decoder.layout), dimensions, our_view.layout.offsets.len, null);

            var detail_buf: [128]u8 = undefined;
            var detail: std.Io.Writer = .fixed(&detail_buf);
            if (diff.differ == 0) {
                try detail.writeAll("identical");
            } else {
                try detail.print("{d} of {d} differ, max by", .{ diff.differ, diff.count });
                for (diff.channel_max[0..diff.channels], "rgba"[0..diff.channels]) |m, channel| try detail.print(" {c} {d}", .{ channel, m });
            }
            try b.row(decoder.name, theirs, detail.buffered(), ours / theirs);
        }
    }

    /// `presets` names the codec's option presets to try, "" being the default options.
    fn encode(
        b: Bench,
        comptime codec: Codecs,
        comptime PixelFormat: type,
        name: []const u8,
        dimensions: Dimensions,
        comptime presets: []const []const u8,
    ) !void {
        var label_buf: [96]u8 = undefined;
        const label = try std.fmt.bufPrint(&label_buf, "encode {s} {s}", .{ @tagName(codec), name });
        if (!b.wanted(label)) return;

        const data = try b.readResource(name);
        defer b.gpa.free(data);

        const image = try texzel.rawImageFromBuffer(b.gpa, PixelFormat, dimensions, data);
        defer image.deinit();

        const source: View = .{ .pixels = image.asBuffer(), .stride = dimensions.width * @sizeOf(PixelFormat), .layout = comptime layoutOf(PixelFormat) };
        const quality = qualityFor(codec, source.layout);

        try b.out.print("{s} {s}\n", .{ @tagName(codec), name });

        const Options = codec.blockType().EncodeOptions;
        var texzel_ms: f64 = 0;
        inline for (presets) |preset| {
            const options: Options = if (preset.len == 0) .{} else @field(Options, preset);

            // Encoders write into an output they reuse too
            const compressed = try b.gpa.alloc(u8, texzel.block.helpers.compressedSize(codec.blockType(), dimensions));
            defer b.gpa.free(compressed);

            const Ctx = struct { image: *const texzel.core.RawImageData(PixelFormat), options: Options, compressed: []u8 };
            const ms = try b.time(Ctx{ .image = image, .options = options, .compressed = compressed }, struct {
                fn run(ctx: Ctx) !void {
                    try texzel.block.helpers.encodeInto(codec.blockType(), PixelFormat, ctx.image, ctx.options, ctx.compressed);
                }
            }.run);
            if (texzel_ms == 0) texzel_ms = ms;

            var name_buf: [64]u8 = undefined;
            const label_text = if (preset.len == 0) "texzel" else try std.fmt.bufPrint(&name_buf, "texzel {s}", .{preset});
            var quality_buf: [64]u8 = undefined;
            try b.row(label_text, ms, try b.qualityText(codec, compressed, source, dimensions, quality, &quality_buf), null);
        }

        for (encodersFor(codec)) |encoder| {
            if (encoder.whole_blocks_only and !wholeBlocks(dimensions)) {
                try b.out.print("  {s:<32}{s:>10}\n", .{ encoder.name, "needs a multiple of 4" });
                continue;
            }

            // Put the pixels in the order the encoder reads them, outside the timing
            const input = try relayout(b.gpa, source, dimensions, encoder.input);
            defer b.gpa.free(input.backing);

            const out = try alignedAlloc(b.gpa, blocksIn(dimensions) * @sizeOf(codec.blockType()));
            defer b.gpa.free(out.backing);

            const Ctx = struct { encoder: Encoder, input: []const u8, dimensions: Dimensions, out: []u8 };
            const ms = try b.time(Ctx{ .encoder = encoder, .input = input.view.pixels, .dimensions = dimensions, .out = out.bytes }, struct {
                fn run(ctx: Ctx) !void {
                    ctx.encoder.run(ctx.input, ctx.dimensions, ctx.out);
                }
            }.run);

            var quality_buf: [64]u8 = undefined;
            try b.row(encoder.name, ms, try b.qualityText(codec, out.bytes, source, dimensions, quality, &quality_buf), texzel_ms / ms);
        }
    }

    /// One result line. `ratio` is left blank for texzel's own rows.
    fn row(b: Bench, name: []const u8, ms: f64, detail: []const u8, ratio: ?f64) !void {
        try b.out.print("  {s:<32}{d:>10.3}  {s:<" ++ detail_width ++ "}", .{ name, ms, detail });
        if (ratio) |r| try b.out.print("{d:>7.2}x", .{r});
        try b.out.writeAll("\n");
        try b.out.flush();
    }

    fn qualityText(b: Bench, comptime codec: Codecs, compressed: []const u8, source: View, dimensions: Dimensions, quality: Quality, buf: []u8) ![]const u8 {
        const reference = referenceDecoder(codec);
        const decoded = try runDecoder(b.gpa, reference, compressed, dimensions);
        defer b.gpa.free(decoded.backing);

        const diff = compare(source, decoded.view, dimensions, quality.channels, quality.transparent_below);
        if (source.layout.kind == .f16) {
            // HDR values have no fixed peak, so PSNR doesn't mean much here
            return std.fmt.bufPrint(buf, "RMSE {d:.5}", .{@sqrt(diff.mse(0, diff.channels))});
        } else if (diff.channels == 4) {
            // Color and alpha apart, so one doesn't hide the other
            return std.fmt.bufPrint(buf, "rgb {f}  a {f}", .{ Psnr{ .mse = diff.mse(0, 3) }, Psnr{ .mse = diff.mse(3, 4) } });
        } else {
            return std.fmt.bufPrint(buf, "{f}", .{Psnr{ .mse = diff.mse(0, diff.channels) }});
        }
    }

    /// Runs `f` until at least `min_ns` has passed and returns the average milliseconds per run.
    fn time(b: Bench, ctx: anytype, comptime f: fn (@TypeOf(ctx)) anyerror!void) !f64 {
        // A warm up run so caches and lazy setup don't count. Slow enough ones are measurement enough.
        const warm_up = std.Io.Timestamp.now(b.io, .awake);
        try f(ctx);
        const first: u64 = @intCast(@max(0, warm_up.untilNow(b.io, .awake).toNanoseconds()));
        if (first >= b.min_ns) return @as(f64, @floatFromInt(first)) / std.time.ns_per_ms;

        var runs: u64 = 0;
        const start = std.Io.Timestamp.now(b.io, .awake);
        var elapsed: u64 = 0;
        while (runs == 0 or elapsed < b.min_ns) {
            try f(ctx);
            runs += 1;
            elapsed = @intCast(@max(0, start.untilNow(b.io, .awake).toNanoseconds()));
        }
        return @as(f64, @floatFromInt(elapsed)) / @as(f64, @floatFromInt(runs)) / std.time.ns_per_ms;
    }

    fn readResource(b: Bench, name: []const u8) ![]u8 {
        var path_buf: [256]u8 = undefined;
        const path = try std.fmt.bufPrint(&path_buf, "resources/{s}", .{name});
        return std.Io.Dir.cwd().readFileAlloc(b.io, path, b.gpa, .limited(64 << 20));
    }
};

// Pixel layouts

/// How one library lays out pixels in memory.
const Layout = struct {
    pixel_size: usize,
    /// Byte offset of each channel in texzel's order: r, g, b then a, as many as there are.
    offsets: []const usize,
    kind: Kind = .u8,

    const Kind = enum { u8, u16, f16 };
};

const rgba8: Layout = .{ .pixel_size = 4, .offsets = &.{ 0, 1, 2, 3 } };
const bgra8: Layout = .{ .pixel_size = 4, .offsets = &.{ 2, 1, 0, 3 } };
const rgb8_in_rgba: Layout = .{ .pixel_size = 4, .offsets = &.{ 0, 1, 2 } };
const r8: Layout = .{ .pixel_size = 1, .offsets = &.{0} };
const rg8: Layout = .{ .pixel_size = 2, .offsets = &.{ 0, 1 } };
const r8_in_rgba: Layout = .{ .pixel_size = 4, .offsets = &.{0} };
const rg8_in_rgba: Layout = .{ .pixel_size = 4, .offsets = &.{ 0, 1 } };
const r8_in_bgra: Layout = .{ .pixel_size = 4, .offsets = &.{2} };
const rg8_in_bgra: Layout = .{ .pixel_size = 4, .offsets = &.{ 2, 1 } };
const r16: Layout = .{ .pixel_size = 2, .offsets = &.{0}, .kind = .u16 };
const rg16: Layout = .{ .pixel_size = 4, .offsets = &.{ 0, 2 }, .kind = .u16 };
const rgb16f: Layout = .{ .pixel_size = 6, .offsets = &.{ 0, 2, 4 }, .kind = .f16 };
const rgba16f: Layout = .{ .pixel_size = 8, .offsets = &.{ 0, 2, 4, 6 }, .kind = .f16 };

fn layoutOf(comptime PixelFormat: type) Layout {
    const names = [_][]const u8{ "r", "g", "b", "a" };
    var offsets: []const usize = &.{};
    var kind: Layout.Kind = .u8;
    for (names) |n| {
        if (!@hasField(PixelFormat, n)) break;
        offsets = offsets ++ .{@offsetOf(PixelFormat, n)};
        kind = switch (@FieldType(PixelFormat, n)) {
            u8 => .u8,
            u16 => .u16,
            f16 => .f16,
            else => @compileError("unsupported channel type"),
        };
    }
    const final = offsets;
    return .{ .pixel_size = @sizeOf(PixelFormat), .offsets = final, .kind = kind };
}

const View = struct {
    pixels: []const u8,
    stride: usize,
    layout: Layout,

    fn value(v: View, x: usize, y: usize, channel: usize) f64 {
        const at = v.pixels[y * v.stride + x * v.layout.pixel_size + v.layout.offsets[channel] ..];
        return switch (v.layout.kind) {
            .u8 => @floatFromInt(at[0]),
            .u16 => @floatFromInt(std.mem.readInt(u16, at[0..2], .little)),
            .f16 => @floatCast(@as(f16, @bitCast(std.mem.readInt(u16, at[0..2], .little)))),
        };
    }
};

/// Pixel buffer with 8 byte alignment, which etcpak's 32 and 64 bit pointers need.
const Buffer = struct {
    backing: []u64,
    bytes: []u8,
};

fn alignedAlloc(gpa: std.mem.Allocator, size: usize) !Buffer {
    const backing = try gpa.alloc(u64, (size + 7) / 8);
    return .{ .backing = backing, .bytes = std.mem.sliceAsBytes(backing)[0..size] };
}

const Owned = struct {
    backing: []u64,
    view: View,
};

/// Copies `source` into `layout`. Bytes with no channel are 255.
fn relayout(gpa: std.mem.Allocator, source: View, dimensions: Dimensions, layout: Layout) !Owned {
    std.debug.assert(source.layout.kind == .u8 and layout.kind == .u8);
    const stride = dimensions.width * layout.pixel_size;
    const out = try alignedAlloc(gpa, stride * dimensions.height);
    @memset(out.bytes, 255);
    for (0..dimensions.height) |y| {
        for (0..dimensions.width) |x| {
            for (layout.offsets, 0..) |offset, channel| {
                if (channel >= source.layout.offsets.len) break;
                out.bytes[y * stride + x * layout.pixel_size + offset] = @intFromFloat(source.value(x, y, channel));
            }
        }
    }
    return .{ .backing = out.backing, .view = .{ .pixels = out.bytes, .stride = stride, .layout = layout } };
}

fn blocksIn(dimensions: Dimensions) usize {
    return @as(usize, (dimensions.width + 3) / 4) * ((dimensions.height + 3) / 4);
}

fn wholeBlocks(dimensions: Dimensions) bool {
    return dimensions.width % 4 == 0 and dimensions.height % 4 == 0;
}

// Comparing

const Diff = struct {
    differ: usize = 0,
    count: usize = 0,
    max: f64 = 0,
    sum_sq: f64 = 0,
    channels: usize = 0,
    channel_max: [4]f64 = @splat(0),
    channel_sum_sq: [4]f64 = @splat(0),
    channel_count: [4]usize = @splat(0),

    /// Mean squared error over channels `from` up to `to`.
    fn mse(diff: Diff, from: usize, to: usize) f64 {
        var sum: f64 = 0;
        var count: usize = 0;
        for (from..to) |ch| {
            sum += diff.channel_sum_sq[ch];
            count += diff.channel_count[ch];
        }
        return sum / @as(f64, @floatFromInt(@max(1, count)));
    }
};

/// Compares the first `channels` channels both sides have. Values are brought to the narrower side's
/// precision first. With `transparent_below`, texels whose source alpha is under it only compare alpha.
fn compare(a: View, b: View, dimensions: Dimensions, channels: usize, transparent_below: ?f64) Diff {
    const count = @min(channels, a.layout.offsets.len, b.layout.offsets.len);
    const alpha_channel = 3;

    var diff: Diff = .{ .channels = count };
    for (0..dimensions.height) |y| {
        for (0..dimensions.width) |x| {
            const transparent = if (transparent_below) |limit|
                a.layout.offsets.len > alpha_channel and a.value(x, y, alpha_channel) < limit
            else
                false;

            for (0..count) |ch| {
                if (transparent and ch != alpha_channel) continue;
                var va = a.value(x, y, ch);
                var vb = b.value(x, y, ch);
                if (a.layout.kind == .u16 and b.layout.kind == .u8) va = narrow(va);
                if (b.layout.kind == .u16 and a.layout.kind == .u8) vb = narrow(vb);

                const delta = @abs(va - vb);
                if (delta != 0) diff.differ += 1;
                diff.max = @max(diff.max, delta);
                diff.channel_max[ch] = @max(diff.channel_max[ch], delta);
                diff.channel_sum_sq[ch] += delta * delta;
                diff.channel_count[ch] += 1;
                diff.sum_sq += delta * delta;
                diff.count += 1;
            }
        }
    }
    return diff;
}

const Psnr = struct {
    mse: f64,

    pub fn format(p: Psnr, w: *std.Io.Writer) std.Io.Writer.Error!void {
        if (p.mse == 0) return w.writeAll("lossless");
        try w.print("{d:.2} dB", .{10 * std.math.log10(255 * 255 / p.mse)});
    }
};

fn narrow(value: f64) f64 {
    return @round(value * 255 / 65535);
}

/// Which channels count towards an encoder's quality.
const Quality = struct {
    channels: usize,
    transparent_below: ?f64 = null,
};

fn qualityFor(comptime codec: Codecs, source: Layout) Quality {
    return switch (codec) {
        // These only store color
        .etc1, .etc2_rgb => .{ .channels = 3 },
        // Transparent texels lose their color. For BC1 that's only when the encoder uses transparency.
        .bc1, .etc2_rgba1 => .{ .channels = 4, .transparent_below = 128 },
        .bc6 => .{ .channels = 3 },
        else => .{ .channels = source.offsets.len },
    };
}

// Decoders

const Decoder = struct {
    name: []const u8,
    layout: Layout,
    /// Writes the image into `out`, which holds whole blocks with rows `stride` bytes apart.
    run: *const fn (data: []const u8, dimensions: Dimensions, out: []u8, stride: usize) void,
    whole_blocks_only: bool = false,
    /// Writes rows exactly as wide as the image, not padded out to whole 4x4 blocks.
    tight: bool = false,
};

/// Somewhere for `decoder` to write an image.
const DecoderOutput = struct {
    backing: []u64,
    bytes: []u8,
    stride: usize,

    fn view(out: DecoderOutput, layout: Layout) View {
        return .{ .pixels = out.bytes, .stride = out.stride, .layout = layout };
    }
};

fn decoderOutput(gpa: std.mem.Allocator, decoder: Decoder, dimensions: Dimensions) !DecoderOutput {
    const stride = if (decoder.tight) dimensions.width * decoder.layout.pixel_size else ((dimensions.width + 3) / 4) * 4 * decoder.layout.pixel_size;
    const rows = if (decoder.tight) dimensions.height else ((dimensions.height + 3) / 4) * 4;
    const out = try alignedAlloc(gpa, stride * rows);
    return .{ .backing = out.backing, .bytes = out.bytes, .stride = stride };
}

fn runDecoder(gpa: std.mem.Allocator, decoder: Decoder, data: []const u8, dimensions: Dimensions) !Owned {
    const out = try decoderOutput(gpa, decoder, dimensions);
    decoder.run(data, dimensions, out.bytes, out.stride);
    return .{ .backing = out.backing, .view = out.view(decoder.layout) };
}

/// A decoder that writes a block straight into the image, like bcdec and etcdec.
fn pitchedDecoder(comptime block_size: usize, comptime pixel_size: usize, comptime f: anytype) fn ([]const u8, Dimensions, []u8, usize) void {
    return struct {
        fn run(data: []const u8, dimensions: Dimensions, out: []u8, stride: usize) void {
            const blocks_x = (dimensions.width + 3) / 4;
            const blocks_y = (dimensions.height + 3) / 4;
            for (0..blocks_y) |by| {
                for (0..blocks_x) |bx| {
                    const src = data[(by * blocks_x + bx) * block_size ..];
                    const dst = out[by * 4 * stride + bx * 4 * pixel_size ..];
                    f(src.ptr, dst.ptr, @intCast(stride));
                }
            }
        }
    }.run;
}

/// A decoder that writes 16 packed texels, like rgbcx.
fn packedDecoder(comptime block_size: usize, comptime pixel_size: usize, comptime f: anytype) fn ([]const u8, Dimensions, []u8, usize) void {
    return pitchedDecoder(block_size, pixel_size, struct {
        fn run(src: [*]const u8, dst: [*]u8, pitch: c_int) void {
            var texels: [16 * pixel_size]u8 = undefined;
            f(src, &texels);
            const stride: usize = @intCast(pitch);
            for (0..4) |y| @memcpy(dst[y * stride ..][0 .. 4 * pixel_size], texels[y * 4 * pixel_size ..][0 .. 4 * pixel_size]);
        }
    }.run);
}

fn etcpakDecoder(comptime format: c_int) fn ([]const u8, Dimensions, []u8, usize) void {
    return struct {
        fn run(data: []const u8, dimensions: Dimensions, out: []u8, _: usize) void {
            c.etcpak_bench_decompress(format, @ptrCast(@alignCast(data.ptr)), @ptrCast(@alignCast(out.ptr)), dimensions.width, dimensions.height);
        }
    }.run;
}

fn bcdecBc6(comptime signed: bool) fn ([*]const u8, [*]u8, c_int) void {
    return struct {
        // This one takes its pitch in halves, not bytes
        fn run(src: [*]const u8, dst: [*]u8, pitch: c_int) void {
            c.bcdec_bc6h_half(src, dst, @divExact(pitch, 2), @intFromBool(signed));
        }
    }.run;
}

/// Decodes `data` for scoring encoders, from a library other than texzel.
fn referenceDecoder(comptime codec: Codecs) Decoder {
    return decodersFor(codec, false)[0];
}

fn astcencDecoder(comptime block_width: u32, comptime block_height: u32, comptime profile: c_int) fn ([]const u8, Dimensions, []u8, usize) void {
    return struct {
        fn run(data: []const u8, dimensions: Dimensions, out: []u8, _: usize) void {
            if (c.astcenc_bench_decompress(data.ptr, data.len, out.ptr, dimensions.width, dimensions.height, block_width, block_height, profile) == 0) {
                @panic("astcenc couldn't decompress");
            }
        }
    }.run;
}

fn isAstc(comptime codec: Codecs) bool {
    return comptime std.mem.startsWith(u8, @tagName(codec), "astc");
}

/// The first entry is the reference decoder used to score encoders.
fn decodersFor(comptime codec: Codecs, signed: bool) []const Decoder {
    if (comptime isAstc(codec)) {
        const Block = codec.blockType();
        const hdr = comptime std.mem.startsWith(u8, @tagName(codec), "astc_hdr");
        const profile = if (hdr) c.ASTCENC_BENCH_HDR else c.ASTCENC_BENCH_LDR;
        return &.{.{ .name = "astcenc", .layout = if (hdr) rgba16f else rgba8, .run = astcencDecoder(Block.texel_width, Block.texel_height, profile), .tight = true }};
    }
    return switch (codec) {
        .bc1 => &.{
            .{ .name = "bcdec", .layout = rgba8, .run = pitchedDecoder(8, 4, c.bcdec_bc1) },
            .{ .name = "rgbcx", .layout = rgba8, .run = packedDecoder(8, 4, c.rgbcx_bench_unpack_bc1) },
            // etcpak's BC1 decoder only writes the first row of each block, so it isn't timed
        },
        .bc2 => &.{
            .{ .name = "bcdec", .layout = rgba8, .run = pitchedDecoder(16, 4, c.bcdec_bc2) },
        },
        .bc3 => &.{
            .{ .name = "bcdec", .layout = rgba8, .run = pitchedDecoder(16, 4, c.bcdec_bc3) },
            .{ .name = "rgbcx", .layout = rgba8, .run = packedDecoder(16, 4, c.rgbcx_bench_unpack_bc3) },
            .{ .name = "etcpak", .layout = rgba8, .run = etcpakDecoder(c.ETCPAK_BENCH_BC3), .whole_blocks_only = true },
        },
        .bc4 => &.{
            .{ .name = "bcdec", .layout = r8, .run = pitchedDecoder(8, 1, c.bcdec_bc4) },
            .{ .name = "rgbcx", .layout = r8, .run = packedDecoder(8, 1, c.rgbcx_bench_unpack_bc4) },
            .{ .name = "etcpak", .layout = r8_in_rgba, .run = etcpakDecoder(c.ETCPAK_BENCH_BC4), .whole_blocks_only = true },
        },
        .bc5 => &.{
            .{ .name = "bcdec", .layout = rg8, .run = pitchedDecoder(16, 2, c.bcdec_bc5) },
            .{ .name = "rgbcx", .layout = rg8, .run = packedDecoder(16, 2, c.rgbcx_bench_unpack_bc5) },
            // etcpak's BC5 decoder skips the last row of each block, so it isn't timed
        },
        .bc6 => if (signed) &.{
            .{ .name = "bcdec", .layout = rgb16f, .run = pitchedDecoder(16, 6, bcdecBc6(true)) },
        } else &.{
            .{ .name = "bcdec", .layout = rgb16f, .run = pitchedDecoder(16, 6, bcdecBc6(false)) },
        },
        .bc7 => &.{
            .{ .name = "bcdec", .layout = rgba8, .run = pitchedDecoder(16, 4, c.bcdec_bc7) },
            .{ .name = "bc7decomp", .layout = rgba8, .run = packedDecoder(16, 4, c.bc7decomp_bench_unpack) },
            .{ .name = "etcpak", .layout = rgba8, .run = etcpakDecoder(c.ETCPAK_BENCH_BC7), .whole_blocks_only = true },
        },
        .etc1, .etc2_rgb => &.{
            .{ .name = "etcdec", .layout = rgba8, .run = pitchedDecoder(8, 4, c.etcdec_etc_rgb) },
            .{ .name = "etcpak", .layout = rgba8, .run = etcpakDecoder(c.ETCPAK_BENCH_ETC2_RGB), .whole_blocks_only = true },
        },
        .etc2_rgba1 => &.{
            .{ .name = "etcdec", .layout = rgba8, .run = pitchedDecoder(8, 4, c.etcdec_etc_rgb_a1) },
        },
        .etc2_rgba => &.{
            .{ .name = "etcdec", .layout = rgba8, .run = pitchedDecoder(16, 4, c.etcdec_eac_rgba) },
            .{ .name = "etcpak", .layout = rgba8, .run = etcpakDecoder(c.ETCPAK_BENCH_ETC2_RGBA), .whole_blocks_only = true },
        },
        .eac_r11 => &.{
            .{ .name = "etcdec", .layout = r16, .run = pitchedDecoder(8, 2, c.etcdec_eac_r11_u16) },
            .{ .name = "etcpak", .layout = r8_in_rgba, .run = etcpakDecoder(c.ETCPAK_BENCH_EAC_R), .whole_blocks_only = true },
        },
        .eac_rg11 => &.{
            .{ .name = "etcdec", .layout = rg16, .run = pitchedDecoder(16, 4, c.etcdec_eac_rg11_u16) },
            .{ .name = "etcpak", .layout = rg8_in_rgba, .run = etcpakDecoder(c.ETCPAK_BENCH_EAC_RG), .whole_blocks_only = true },
        },
        else => unreachable,
    };
}

// Encoders

const Encoder = struct {
    name: []const u8,
    /// The pixel layout the encoder reads.
    input: Layout,
    /// Encodes `input`, tightly packed rows, into `out`.
    run: *const fn (input: []const u8, dimensions: Dimensions, out: []u8) void,
    whole_blocks_only: bool = false,
};

/// An encoder that takes 16 packed texels per block, like stb_dxt and rgbcx.
/// Texels past the edge repeat the last row or column.
fn blockEncoder(comptime block_size: usize, comptime pixel_size: usize, comptime f: anytype) fn ([]const u8, Dimensions, []u8) void {
    return struct {
        fn run(input: []const u8, dimensions: Dimensions, out: []u8) void {
            const blocks_x = (dimensions.width + 3) / 4;
            const blocks_y = (dimensions.height + 3) / 4;
            const stride = dimensions.width * pixel_size;
            for (0..blocks_y) |by| {
                for (0..blocks_x) |bx| {
                    var texels: [16 * pixel_size]u8 = undefined;
                    for (0..4) |y| {
                        const sy = @min(by * 4 + y, dimensions.height - 1);
                        for (0..4) |x| {
                            const sx = @min(bx * 4 + x, dimensions.width - 1);
                            @memcpy(texels[(y * 4 + x) * pixel_size ..][0..pixel_size], input[sy * stride + sx * pixel_size ..][0..pixel_size]);
                        }
                    }
                    f(out[(by * blocks_x + bx) * block_size ..].ptr, &texels);
                }
            }
        }
    }.run;
}

fn stbDxt(comptime alpha: bool, comptime mode: c_int) fn ([*]u8, [*]const u8) void {
    return struct {
        fn run(dst: [*]u8, src: [*]const u8) void {
            c.stb_compress_dxt_block(dst, src, @intFromBool(alpha), mode);
        }
    }.run;
}

fn rgbcxLevel(comptime f: anytype, comptime level: u32) fn ([*]u8, [*]const u8) void {
    return struct {
        fn run(dst: [*]u8, src: [*]const u8) void {
            f(level, dst, src);
        }
    }.run;
}

fn bc7encUber(comptime level: u32) fn ([*]u8, [*]const u8) void {
    return struct {
        fn run(dst: [*]u8, src: [*]const u8) void {
            c.bc7enc_bench_encode(dst, src, level);
        }
    }.run;
}

fn etcpakEncoder(comptime format: c_int) fn ([]const u8, Dimensions, []u8) void {
    return struct {
        fn run(input: []const u8, dimensions: Dimensions, out: []u8) void {
            c.etcpak_bench_compress(format, @ptrCast(@alignCast(input.ptr)), @ptrCast(@alignCast(out.ptr)), dimensions.width, dimensions.height);
        }
    }.run;
}

fn encodersFor(comptime codec: Codecs) []const Encoder {
    return switch (codec) {
        .bc1 => &.{
            .{ .name = "stb_dxt", .input = rgba8, .run = blockEncoder(8, 4, stbDxt(false, c.STB_DXT_NORMAL)) },
            .{ .name = "stb_dxt highqual", .input = rgba8, .run = blockEncoder(8, 4, stbDxt(false, c.STB_DXT_HIGHQUAL)) },
            .{ .name = "rgbcx level 0", .input = rgba8, .run = blockEncoder(8, 4, rgbcxLevel(c.rgbcx_bench_encode_bc1, 0)) },
            .{ .name = "rgbcx level 10", .input = rgba8, .run = blockEncoder(8, 4, rgbcxLevel(c.rgbcx_bench_encode_bc1, 10)) },
            .{ .name = "rgbcx level 18", .input = rgba8, .run = blockEncoder(8, 4, rgbcxLevel(c.rgbcx_bench_encode_bc1, 18)) },
            .{ .name = "etcpak", .input = rgba8, .run = etcpakEncoder(c.ETCPAK_BENCH_BC1), .whole_blocks_only = true },
        },
        .bc3 => &.{
            .{ .name = "stb_dxt", .input = rgba8, .run = blockEncoder(16, 4, stbDxt(true, c.STB_DXT_NORMAL)) },
            .{ .name = "stb_dxt highqual", .input = rgba8, .run = blockEncoder(16, 4, stbDxt(true, c.STB_DXT_HIGHQUAL)) },
            .{ .name = "rgbcx level 0", .input = rgba8, .run = blockEncoder(16, 4, rgbcxLevel(c.rgbcx_bench_encode_bc3, 0)) },
            .{ .name = "rgbcx level 10", .input = rgba8, .run = blockEncoder(16, 4, rgbcxLevel(c.rgbcx_bench_encode_bc3, 10)) },
            .{ .name = "rgbcx level 18", .input = rgba8, .run = blockEncoder(16, 4, rgbcxLevel(c.rgbcx_bench_encode_bc3, 18)) },
            .{ .name = "etcpak", .input = rgba8, .run = etcpakEncoder(c.ETCPAK_BENCH_BC3), .whole_blocks_only = true },
        },
        .bc4 => &.{
            .{ .name = "stb_dxt", .input = r8, .run = blockEncoder(8, 1, c.stb_compress_bc4_block) },
            .{ .name = "rgbcx", .input = r8, .run = blockEncoder(8, 1, c.rgbcx_bench_encode_bc4) },
            .{ .name = "etcpak", .input = r8_in_rgba, .run = etcpakEncoder(c.ETCPAK_BENCH_BC4), .whole_blocks_only = true },
        },
        .bc5 => &.{
            .{ .name = "stb_dxt", .input = rg8, .run = blockEncoder(16, 2, c.stb_compress_bc5_block) },
            .{ .name = "rgbcx", .input = rg8, .run = blockEncoder(16, 2, c.rgbcx_bench_encode_bc5) },
            .{ .name = "etcpak", .input = rg8_in_rgba, .run = etcpakEncoder(c.ETCPAK_BENCH_BC5), .whole_blocks_only = true },
        },
        .bc7 => &.{
            .{ .name = "bc7enc uber 0", .input = rgba8, .run = blockEncoder(16, 4, bc7encUber(0)) },
            .{ .name = "bc7enc uber 2", .input = rgba8, .run = blockEncoder(16, 4, bc7encUber(2)) },
            .{ .name = "bc7enc uber 4", .input = rgba8, .run = blockEncoder(16, 4, bc7encUber(4)) },
            .{ .name = "etcpak", .input = rgba8, .run = etcpakEncoder(c.ETCPAK_BENCH_BC7), .whole_blocks_only = true },
        },
        .etc1 => &.{
            .{ .name = "etcpak", .input = bgra8, .run = etcpakEncoder(c.ETCPAK_BENCH_ETC1), .whole_blocks_only = true },
        },
        .etc2_rgb => &.{
            .{ .name = "etcpak", .input = bgra8, .run = etcpakEncoder(c.ETCPAK_BENCH_ETC2_RGB), .whole_blocks_only = true },
            .{ .name = "etcpak no heuristics", .input = bgra8, .run = etcpakEncoder(c.ETCPAK_BENCH_ETC2_RGB_NO_HEURISTICS), .whole_blocks_only = true },
        },
        .etc2_rgba => &.{
            .{ .name = "etcpak", .input = bgra8, .run = etcpakEncoder(c.ETCPAK_BENCH_ETC2_RGBA), .whole_blocks_only = true },
            .{ .name = "etcpak no heuristics", .input = bgra8, .run = etcpakEncoder(c.ETCPAK_BENCH_ETC2_RGBA_NO_HEURISTICS), .whole_blocks_only = true },
        },
        .eac_r11 => &.{
            .{ .name = "etcpak", .input = r8_in_bgra, .run = etcpakEncoder(c.ETCPAK_BENCH_EAC_R), .whole_blocks_only = true },
        },
        .eac_rg11 => &.{
            .{ .name = "etcpak", .input = rg8_in_bgra, .run = etcpakEncoder(c.ETCPAK_BENCH_EAC_RG), .whole_blocks_only = true },
        },
        // Nothing else here encodes these, and texzel can't encode ASTC
        else => &.{},
    };
}

//! texzel's C API, declared in include/texzel.h. Built as a static and a shared library.

const std = @import("std");
const builtin = @import("builtin");
const texzel = @import("texzel");

const Format = texzel.core.Format;
const Texture = texzel.core.Texture;
const pf = texzel.pixel_formats;

const gpa = std.heap.smp_allocator;

/// `TEXZEL_API_VERSION`
pub const api_version = 1;

/// `texzel_result`
pub const Result = enum(c_int) {
    ok = 0,
    out_of_memory = 1,
    invalid_argument = 2,
    invalid_file = 3,
    too_big = 4,
    unsupported = 5,
    invalid_shape = 6,
    out_of_range = 7,
    buffer_too_small = 8,
    failed = 9,
};

/// `texzel_texture`, a `Texture` texzel owns
const Handle = opaque {};

pub const Shape = extern struct {
    format: u32,
    width: u32,
    height: u32,
    depth: u32,
    levels: u32,
    layers: u32,
    dimension: u32,
    cube: u32,
    alpha: u32,
};

pub const Bytes = extern struct {
    data: ?[*]u8,
    len: usize,
};

pub const ReadOptions = extern struct {
    size: usize,
    max_side: u32,
    max_bytes: u64,
};

pub const ConvertOptions = extern struct {
    size: usize,
    format: u32,
    levels: u32,
    normals: u32,
    alpha_cutoff: f32,
    mip_srgb: u32,
    mip_no_bleed: u32,
    premultiply: u32,
    keep_values: u32,
    quality: u32,
    opaque_: u32,
    dilate: u32,
    dilate_use_key: u32,
    dilate_key: [3]f32,
    swizzle: [4]u8,
    one_thread: u32,
};

pub const WriteOptions = extern struct {
    size: usize,
    dds_dx10: u32,
    ktx2_zlib: u32,
    tga_no_rle: u32,
    exr_float: u32,
    item: u32,
    level: u32,
    slice: u32,
};

const all_ones = 0xFFFF_FFFF;

pub const Pixels = enum(u32) {
    rgba8 = 1,
    rgba16f = 2,
    rgba32f = 3,

    fn Type(comptime p: Pixels) type {
        return switch (p) {
            .rgba8 => pf.RGBA8U,
            .rgba16f => pf.RGBA16F,
            .rgba32f => pf.RGBA32F,
        };
    }
};

/// `texzel_file`, in the order of `TEXZEL_FILE_`
const files = [_]texzel.container.Kind{ .dds, .ktx2, .png, .bmp, .tga, .exr, .jpeg };

const Error = error{InvalidArgument} || anyerror;

fn resultOf(err: anyerror) c_int {
    const r: Result = switch (err) {
        error.OutOfMemory => .out_of_memory,
        error.InvalidArgument => .invalid_argument,
        error.InvalidImage, error.TruncatedData => .invalid_file,
        error.TooBig => .too_big,
        error.UnsupportedFormat => .unsupported,
        error.InvalidShape => .invalid_shape,
        error.OutOfRange => .out_of_range,
        error.DestinationTooSmall, error.SourceTooSmall => .buffer_too_small,
        else => .failed,
    };
    return @backingInt(r);
}

fn call(result: anyerror!void) c_int {
    result catch |err| return resultOf(err);
    return 0;
}

/// `given` over defaults, as far as its size reaches, so older callers' smaller structs still work.
fn optionsOf(comptime T: type, given: ?*const T) error{InvalidArgument}!T {
    var out = std.mem.zeroes(T);
    out.size = @sizeOf(T);
    const p = given orelse return out;
    if (p.size == 0) return error.InvalidArgument;
    const n = @min(p.size, @sizeOf(T));
    @memcpy(std.mem.asBytes(&out)[0..n], std.mem.asBytes(p)[0..n]);
    return out;
}

fn formatOf(n: u32) error{InvalidArgument}!Format {
    if (n == 0 or n > std.math.maxInt(@typeInfo(Format).@"enum".tag_type)) return error.InvalidArgument;
    return std.enums.fromInt(Format, n) orelse error.InvalidArgument;
}

fn textureOf(h: ?*const Handle) error{InvalidArgument}!*Texture {
    return @ptrCast(@alignCast(@constCast(h orelse return error.InvalidArgument)));
}

/// Hands `texture` to C, or frees it if that fails.
fn give(texture: Texture, out: ?*?*Handle) !void {
    var t = texture;
    errdefer t.deinit();
    const o = out orelse return error.InvalidArgument;
    const p = try gpa.create(Texture);
    p.* = t;
    o.* = @ptrCast(p);
}

/// `len` bytes at `ptr` as `T`, refusing a null or misaligned pointer.
fn slice(comptime T: type, ptr: ?*const anyopaque, n: usize) error{InvalidArgument}![]const T {
    const p = ptr orelse return error.InvalidArgument;
    if (@intFromPtr(p) % @alignOf(T) != 0) return error.InvalidArgument;
    const items: [*]const T = @ptrCast(@alignCast(p));
    return items[0..n];
}

// The thread pool, made once and kept, as making one per call would race over signal handlers

var pool: std.Io.Threaded = undefined;
var pool_ready: std.atomic.Value(bool) = .init(false);
var pool_lock: std.atomic.Mutex = .unlocked;

fn ioFor(one_thread: u32) ?std.Io {
    if (one_thread != 0 or builtin.single_threaded) return null;
    if (!pool_ready.load(.acquire)) {
        while (!pool_lock.tryLock()) std.atomic.spinLoopHint();
        defer pool_lock.unlock();
        if (!pool_ready.load(.monotonic)) {
            pool = .init(gpa, .{});
            restoreSignals();
            pool_ready.store(true, .release);
        }
    }
    return pool.io();
}

/// The pool sets SIGIO and SIGPIPE to do nothing, to interrupt blocking calls. texzel's tasks never
/// block, so the host's own handlers go back.
fn restoreSignals() void {
    const posix = std.posix;
    if (builtin.os.tag == .windows or posix.Sigaction == void or !pool.have_signal_handler) return;
    if (posix.SIG != void and @hasField(posix.SIG, "IO")) posix.sigaction(.IO, &pool.old_sig_io, null);
    if (posix.SIG != void and @hasField(posix.SIG, "PIPE")) posix.sigaction(.PIPE, &pool.old_sig_pipe, null);
    pool.have_signal_handler = false;
}

pub export fn texzel_api_version() u32 {
    return api_version;
}

pub export fn texzel_result_name(result: c_int) [*:0]const u8 {
    return switch (std.enums.fromInt(Result, result) orelse return "TEXZEL_ERROR_UNKNOWN") {
        .ok => "TEXZEL_OK",
        inline else => |r| comptime blk: {
            var name: [@tagName(r).len]u8 = undefined;
            _ = std.ascii.upperString(&name, @tagName(r));
            break :blk "TEXZEL_ERROR_" ++ name;
        },
    };
}

pub export fn texzel_file_kind(bytes: ?[*]const u8, len: usize) u32 {
    const b = bytes orelse return 0;
    const kind = texzel.container.kindOf(b[0..len]) orelse return 0;
    return @intCast(std.mem.indexOfScalar(texzel.container.Kind, &files, kind).? + 1);
}

pub export fn texzel_read(bytes: ?[*]const u8, len: usize, options: ?*const ReadOptions, out: ?*?*Handle) c_int {
    return call(read(bytes, len, options, out));
}

fn read(bytes: ?[*]const u8, len: usize, options: ?*const ReadOptions, out: ?*?*Handle) !void {
    const b = bytes orelse return error.InvalidArgument;
    const o = try optionsOf(ReadOptions, options);
    var read_options: texzel.container.ReadOptions = .{};
    if (o.max_side != 0) read_options.max_side = o.max_side;
    if (o.max_bytes != 0) read_options.max_bytes = o.max_bytes;
    var t = try texzel.readTexture(gpa, b[0..len], read_options);
    defer t.deinit();
    // A DDS points into the caller's bytes, so it's copied
    try give(try texzel.convert(gpa, t, .{}), out);
}

pub export fn texzel_texture_create(shape: ?*const Shape, out: ?*?*Handle) c_int {
    return call(create(shape, out));
}

fn create(shape: ?*const Shape, out: ?*?*Handle) !void {
    const s = shape orelse return error.InvalidArgument;
    const t = try Texture.alloc(gpa, try shapeOf(s.*), .level_major);
    @memset(@constCast(t.data), 0);
    try give(t, out);
}

fn shapeOf(s: Shape) !texzel.core.Shape {
    const depth = @max(s.depth, 1);
    return .{
        .format = try formatOf(s.format),
        .width = s.width,
        .height = s.height,
        .depth = depth,
        .levels = @max(s.levels, 1),
        .layers = @max(s.layers, 1),
        .dimension = switch (s.dimension) {
            0 => if (depth > 1) .texture3d else .texture2d,
            1 => .texture1d,
            2 => .texture2d,
            3 => .texture3d,
            else => return error.InvalidArgument,
        },
        .cube = switch (s.cube) {
            0 => false,
            1 => true,
            else => return error.InvalidArgument,
        },
        .alpha = if (s.alpha <= 4) @fromBackingInt(@as(u3, @intCast(s.alpha))) else return error.InvalidArgument,
    };
}

pub export fn texzel_texture_from_pixels(width: u32, height: u32, pixels: u32, srgb: u32, data: ?*const anyopaque, len: usize, out: ?*?*Handle) c_int {
    return call(fromPixels(width, height, pixels, srgb, data, len, out));
}

fn fromPixels(width: u32, height: u32, pixels: u32, srgb: u32, data: ?*const anyopaque, len: usize, out: ?*?*Handle) !void {
    const p = std.enums.fromInt(Pixels, pixels) orelse return error.InvalidArgument;
    const format: Format = switch (p) {
        .rgba8 => if (srgb != 0) .r8g8b8a8_srgb else .r8g8b8a8_unorm,
        .rgba16f => .r16g16b16a16_sfloat,
        .rgba32f => .r32g32b32a32_sfloat,
    };
    var t = try Texture.alloc(gpa, .{ .format = format, .width = width, .height = height }, .level_major);
    errdefer t.deinit();
    if (len < t.data.len) return error.SourceTooSmall;
    @memcpy(@constCast(t.data), (try slice(u8, data, t.data.len)));
    try give(t, out);
}

pub export fn texzel_texture_free(h: ?*Handle) void {
    const t = textureOf(h) catch return;
    t.deinit();
    gpa.destroy(t);
}

pub export fn texzel_texture_shape(h: ?*const Handle, out: ?*Shape) void {
    const t = textureOf(h) catch return;
    const o = out orelse return;
    const s = t.shape;
    o.* = .{
        .format = @backingInt(s.format),
        .width = s.width,
        .height = s.height,
        .depth = s.depth,
        .levels = s.levels,
        .layers = s.layers,
        .dimension = switch (s.dimension) {
            .texture1d => 1,
            .texture2d => 2,
            .texture3d => 3,
        },
        .cube = @intFromBool(s.cube),
        .alpha = @backingInt(s.alpha),
    };
}

pub export fn texzel_texture_surface(h: ?*Handle, item: u32, level: u32, data: ?*?*anyopaque, len: ?*usize) c_int {
    return call(surface(h, item, level, data, len));
}

fn surface(h: ?*Handle, item: u32, level: u32, data: ?*?*anyopaque, len: ?*usize) !void {
    const bytes = try (try textureOf(h)).surfaceMut(item, level);
    (data orelse return error.InvalidArgument).* = bytes.ptr;
    (len orelse return error.InvalidArgument).* = bytes.len;
}

pub export fn texzel_pixels_size(pixels: u32, width: u32, height: u32, depth: u32) usize {
    const p = std.enums.fromInt(Pixels, pixels) orelse return 0;
    const n = @as(usize, width) * height * @max(depth, 1);
    return switch (p) {
        inline else => |c| n * @sizeOf(c.Type()),
    };
}

pub export fn texzel_decode_surface(h: ?*const Handle, item: u32, level: u32, pixels: u32, out: ?*anyopaque, len: usize, one_thread: u32) c_int {
    return call(decodeSurface(h, item, level, pixels, out, len, one_thread));
}

fn decodeSurface(h: ?*const Handle, item: u32, level: u32, pixels: u32, out: ?*anyopaque, len: usize, one_thread: u32) !void {
    const t = try textureOf(h);
    const bytes = try t.surface(item, level);
    const dims = t.shape.levelDimensions(level);
    switch (std.enums.fromInt(Pixels, pixels) orelse return error.InvalidArgument) {
        inline else => |p| {
            const T = p.Type();
            if (len < dims.size() * @sizeOf(T)) return error.DestinationTooSmall;
            const to: []T = @constCast(try slice(T, out, dims.size()));
            try texzel.decodeSurfaceInto(T, t.shape.format, dims, bytes, to, .{ .io = ioFor(one_thread) });
        },
    }
}

pub export fn texzel_encode_surface(h: ?*Handle, item: u32, level: u32, pixels: u32, data: ?*const anyopaque, len: usize, options: ?*const ConvertOptions) c_int {
    return call(encodeSurface(h, item, level, pixels, data, len, options));
}

fn encodeSurface(h: ?*Handle, item: u32, level: u32, pixels: u32, data: ?*const anyopaque, len: usize, options: ?*const ConvertOptions) !void {
    const t = try textureOf(h);
    const o = try optionsOf(ConvertOptions, options);
    const out = try t.surfaceMut(item, level);
    const dims = t.shape.levelDimensions(level);
    switch (std.enums.fromInt(Pixels, pixels) orelse return error.InvalidArgument) {
        inline else => |p| {
            const T = p.Type();
            if (len < dims.size() * @sizeOf(T)) return error.SourceTooSmall;
            try texzel.encodeSurfaceInto(t.shape.format, T, dims, try slice(T, data, dims.size()), out, try encodeOptions(o));
        },
    }
}

fn encodeOptions(o: ConvertOptions) !texzel.EncodeSurfaceOptions {
    return .{
        .quality = switch (o.quality) {
            0, 2 => .basic,
            1 => .fast,
            3 => .slow,
            else => return error.InvalidArgument,
        },
        .opaque_ = o.opaque_ != 0,
        .io = ioFor(o.one_thread),
    };
}

pub export fn texzel_convert(h: ?*const Handle, options: ?*const ConvertOptions, out: ?*?*Handle) c_int {
    return call(convert(h, options, out));
}

fn convert(h: ?*const Handle, options: ?*const ConvertOptions, out: ?*?*Handle) !void {
    const t = try textureOf(h);
    const o = try optionsOf(ConvertOptions, options);
    var c: texzel.ConvertOptions = .{
        .format = if (o.format == 0) null else try formatOf(o.format),
        .levels = switch (o.levels) {
            0 => null,
            all_ones => 0,
            else => |n| n,
        },
        .premultiply = o.premultiply != 0,
        .convert_colour = o.keep_values == 0,
        .encode = try encodeOptions(o),
    };
    c.mip.normals = switch (o.normals) {
        0 => .none,
        1 => .xyz,
        2 => .xy,
        else => return error.InvalidArgument,
    };
    if (o.alpha_cutoff > 0) c.mip.alpha_cutoff = o.alpha_cutoff;
    c.mip.srgb = switch (o.mip_srgb) {
        0 => null,
        1 => true,
        2 => false,
        else => return error.InvalidArgument,
    };
    c.mip.bleed = o.mip_no_bleed == 0;
    if (o.dilate != 0) c.edits.dilate = .{
        .margin = if (o.dilate == all_ones) null else o.dilate,
        .key = if (o.dilate_use_key != 0) .{ .r = o.dilate_key[0], .g = o.dilate_key[1], .b = o.dilate_key[2] } else null,
    };
    if (!std.mem.allEqual(u8, &o.swizzle, 0)) {
        var sw: [4]texzel.Channel = undefined;
        for (o.swizzle, &sw) |ch, *s| s.* = switch (std.ascii.toLower(ch)) {
            'r' => .r,
            'g' => .g,
            'b' => .b,
            'a' => .a,
            '0' => .zero,
            '1' => .one,
            else => return error.InvalidArgument,
        };
        c.edits.swizzle = sw;
    }
    try give(try texzel.convert(gpa, t.*, c), out);
}

pub export fn texzel_write(h: ?*const Handle, file: u32, options: ?*const WriteOptions, out: ?*Bytes) c_int {
    return call(write(h, file, options, out));
}

fn write(h: ?*const Handle, file: u32, options: ?*const WriteOptions, out: ?*Bytes) !void {
    const t = try textureOf(h);
    const o = try optionsOf(WriteOptions, options);
    const result = out orelse return error.InvalidArgument;
    if (file == 0 or file > files.len) return error.InvalidArgument;
    const bytes = try texzel.writeTexture(gpa, t.*, files[file - 1], .{
        .dds = .{ .header = if (o.dds_dx10 != 0) .dx10 else .auto },
        .ktx2 = .{ .supercompression = if (o.ktx2_zlib != 0) .zlib else .none },
        .tga = .{ .rle = o.tga_no_rle == 0 },
        .exr_float = o.exr_float != 0,
        .item = o.item,
        .level = o.level,
        .slice = o.slice,
    });
    result.* = .{ .data = bytes.ptr, .len = bytes.len };
}

pub export fn texzel_bytes_free(bytes: ?*Bytes) void {
    const b = bytes orelse return;
    if (b.data) |d| gpa.free(d[0..b.len]);
    b.* = .{ .data = null, .len = 0 };
}

pub export fn texzel_format_name(format: u32) ?[*:0]const u8 {
    const f = formatOf(format) catch return null;
    return @tagName(f).ptr;
}

pub export fn texzel_format_from_name(name: ?[*:0]const u8) u32 {
    const f = std.meta.stringToEnum(Format, std.mem.span(name orelse return 0)) orelse return 0;
    return @backingInt(f);
}

pub export fn texzel_format_block(format: u32, width: ?*u32, height: ?*u32, bytes: ?*u32) c_int {
    const f = formatOf(format) catch |err| return resultOf(err);
    const b = f.block();
    if (width) |w| w.* = b.width;
    if (height) |ht| ht.* = b.height;
    if (bytes) |by| by.* = b.bytes;
    return 0;
}

pub export fn texzel_format_size(format: u32, width: u32, height: u32, depth: u32) usize {
    const f = formatOf(format) catch return 0;
    return f.imageSize(.{ .width = width, .height = height, .depth = @max(depth, 1) });
}

pub export fn texzel_format_to_vulkan(format: u32) u32 {
    const f = formatOf(format) catch return 0;
    return f.toVulkan() orelse 0;
}

pub export fn texzel_format_from_vulkan(vk_format: u32) u32 {
    const f = Format.fromVulkan(vk_format) orelse return 0;
    return @backingInt(f);
}

pub export fn texzel_format_to_dxgi(format: u32) u32 {
    const f = formatOf(format) catch return 0;
    return if (f.toDxgi()) |d| @backingInt(d) else 0;
}

pub export fn texzel_format_from_dxgi(dxgi_format: u32) u32 {
    const f = Format.fromDxgi(@fromBackingInt(dxgi_format)) orelse return 0;
    return @backingInt(f);
}

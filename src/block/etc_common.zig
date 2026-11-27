//! Shared code for the ETC1 and ETC2 color blocks.
//!
//! A color block is 64 bits stored big endian. It holds two base colors, a modifier table for each and
//! a 2 bit selector per texel. ETC2 adds the T, H and planar modes by hiding them in differential
//! blocks whose second base color would overflow, so ETC1 data decodes the same way under ETC2.
//!
//! Selectors are stored column by column, so texel (x, y) is at index `x * 4 + y`.

const std = @import("std");

const RGBA8U = @import("../pixel_formats.zig").RGBA8U;

pub const texel_count = 16;

/// The kind of color block being read or written.
pub const Kind = enum {
    /// Individual and differential modes only.
    etc1,
    /// ETC1 plus the T, H and planar modes.
    etc2,
    /// ETC2 with 1 bit alpha. The diff bit becomes an opaque bit, so there's no individual mode.
    etc2_punchthrough,
};

pub const Mode = enum { individual, differential, t, h, planar };

/// Intensity modifiers for individual and differential mode as {small, large}.
/// Selector 0 adds small, 1 adds large, 2 subtracts small and 3 subtracts large.
const intensity_tables = [8][2]i32{
    .{ 2, 8 },
    .{ 5, 17 },
    .{ 9, 29 },
    .{ 13, 42 },
    .{ 18, 60 },
    .{ 24, 80 },
    .{ 33, 106 },
    .{ 47, 183 },
};

/// Distances between paint colors in T and H mode.
const distance_table = [8]i32{ 3, 6, 11, 16, 23, 32, 41, 64 };

const Rgb = [3]i32;

const transparent_texel: RGBA8U = .{ .r = 0, .g = 0, .b = 0, .a = 0 };

/// Which mode a block is in.
pub fn modeOf(bits: u64, comptime kind: Kind) Mode {
    const diff = bit(bits, 33);
    if (kind != .etc2_punchthrough and !diff) return .individual;
    if (kind == .etc1) return .differential;

    if (overflows(field(bits, 63, 59), field(bits, 58, 56))) return .t;
    if (overflows(field(bits, 55, 51), field(bits, 50, 48))) return .h;
    if (overflows(field(bits, 47, 43), field(bits, 42, 40))) return .planar;
    return .differential;
}

/// Decodes a color block into texels in row order.
pub fn decode(bits: u64, comptime kind: Kind) [texel_count]RGBA8U {
    // In punchthrough a clear opaque bit turns selector 2 transparent
    const transparent_mode = kind == .etc2_punchthrough and !bit(bits, 33);

    return switch (modeOf(bits, kind)) {
        .individual, .differential => |mode| decodeSubblocks(bits, mode == .differential, transparent_mode),
        .t => decodePaints(bits, tPaints(tColors(bits), (field(bits, 35, 34) << 1) | field(bits, 32, 32)), transparent_mode),
        .h => decodePaints(bits, hPaints(hColors(bits), hDistanceIndex(bits)), transparent_mode),
        .planar => decodePlanar(bits),
    };
}

fn decodeSubblocks(bits: u64, differential: bool, transparent_mode: bool) [texel_count]RGBA8U {
    var bases: [2]Rgb = undefined;
    inline for (0..3) |ch| {
        const shift = 8 * ch;
        if (differential) {
            const c0 = field(bits, 63 - shift, 59 - shift);
            const c1 = c0 + signed3(field(bits, 58 - shift, 56 - shift));
            bases[0][ch] = extend5(c0);
            bases[1][ch] = extend5(c1);
        } else {
            bases[0][ch] = extend4(field(bits, 63 - shift, 60 - shift));
            bases[1][ch] = extend4(field(bits, 59 - shift, 56 - shift));
        }
    }

    const tables = [2]usize{ @intCast(field(bits, 39, 37)), @intCast(field(bits, 36, 34)) };

    // Each subblock has 4 possible colors, so work those out once and look texels up
    var paints: [2][4]RGBA8U = undefined;
    for (&paints, bases, tables) |*sub_paints, base, table| {
        for (sub_paints, 0..) |*paint, selector| {
            paint.* = if (intensityModifier(table, @intCast(selector), transparent_mode)) |modifier|
                toTexel(offset(base, modifier))
            else
                transparent_texel;
        }
    }

    var texels: [texel_count]RGBA8U = undefined;
    if (bit(bits, 32)) {
        inline for (0..texel_count) |i| texels[i] = paints[comptime subblockOf(i, true)][selectorOf(bits, i)];
    } else {
        inline for (0..texel_count) |i| texels[i] = paints[comptime subblockOf(i, false)][selectorOf(bits, i)];
    }
    return texels;
}

fn decodePaints(bits: u64, paints: [4]Rgb, transparent_mode: bool) [texel_count]RGBA8U {
    var colors: [4]RGBA8U = undefined;
    for (&colors, paints) |*c, p| c.* = toTexel(p);
    if (transparent_mode) colors[2] = transparent_texel;

    var texels: [texel_count]RGBA8U = undefined;
    inline for (0..texel_count) |i| texels[i] = colors[selectorOf(bits, i)];
    return texels;
}

fn decodePlanar(bits: u64) [texel_count]RGBA8U {
    const plane = planarColors(bits);
    var texels: [texel_count]RGBA8U = undefined;
    inline for (0..texel_count) |i| {
        var color: Rgb = undefined;
        inline for (0..3) |ch| color[ch] = planarValue(plane[0][ch], plane[1][ch], plane[2][ch], i);
        texels[i] = toTexel(color);
    }
    return texels;
}

fn tColors(bits: u64) [2]Rgb {
    return .{
        .{ extend4((field(bits, 60, 59) << 2) | field(bits, 57, 56)), extend4(field(bits, 55, 52)), extend4(field(bits, 51, 48)) },
        .{ extend4(field(bits, 47, 44)), extend4(field(bits, 43, 40)), extend4(field(bits, 39, 36)) },
    };
}

fn hColors(bits: u64) [2]Rgb {
    return .{
        .{ extend4(field(bits, 62, 59)), extend4((field(bits, 58, 56) << 1) | field(bits, 52, 52)), extend4((field(bits, 51, 51) << 3) | field(bits, 49, 47)) },
        .{ extend4(field(bits, 46, 43)), extend4(field(bits, 42, 39)), extend4(field(bits, 38, 35)) },
    };
}

/// The lowest bit of H mode's distance index is implied by which base color is larger.
fn hDistanceIndex(bits: u64) i32 {
    const colors = hColors(bits);
    const implied: i32 = @intFromBool(packedValue(colors[0]) >= packedValue(colors[1]));
    return (field(bits, 34, 34) << 2) | (field(bits, 32, 32) << 1) | implied;
}

/// Origin, horizontal and vertical colors of a planar block, widened to 8 bits.
fn planarColors(bits: u64) [3]Rgb {
    return .{
        .{
            extend6(field(bits, 62, 57)),
            extend7((field(bits, 56, 56) << 6) | field(bits, 54, 49)),
            extend6((field(bits, 48, 48) << 5) | (field(bits, 44, 43) << 3) | field(bits, 41, 39)),
        },
        .{ extend6((field(bits, 38, 34) << 1) | field(bits, 32, 32)), extend7(field(bits, 31, 25)), extend6(field(bits, 24, 19)) },
        .{ extend6(field(bits, 18, 13)), extend7(field(bits, 12, 6)), extend6(field(bits, 5, 0)) },
    };
}

fn tPaints(colors: [2]Rgb, distance_index: i32) [4]Rgb {
    const d = distance_table[@intCast(distance_index)];
    return .{ colors[0], offset(colors[1], d), colors[1], offset(colors[1], -d) };
}

fn hPaints(colors: [2]Rgb, distance_index: i32) [4]Rgb {
    const d = distance_table[@intCast(distance_index)];
    return .{ offset(colors[0], d), offset(colors[0], -d), offset(colors[1], d), offset(colors[1], -d) };
}

/// `planarValue` for every texel.
fn planarValues(origin: i32, horizontal: i32, vertical: i32) Ints {
    const xs: Ints = comptime blk: {
        var v: [texel_count]i32 = undefined;
        for (&v, 0..) |*x, i| x.* = i % 4;
        break :blk v;
    };
    const ys: Ints = comptime blk: {
        var v: [texel_count]i32 = undefined;
        for (&v, 0..) |*y, i| y.* = i / 4;
        break :blk v;
    };
    const raw = xs * @as(Ints, @splat(horizontal - origin)) + ys * @as(Ints, @splat(vertical - origin)) + @as(Ints, @splat(4 * origin + 2));
    return std.math.clamp(raw >> @splat(2), @as(Ints, @splat(0)), @as(Ints, @splat(255)));
}

fn planarValue(origin: i32, horizontal: i32, vertical: i32, i: usize) i32 {
    const x: i32 = @intCast(i % 4);
    const y: i32 = @intCast(i / 4);
    return clamp255((x * (horizontal - origin) + y * (vertical - origin) + 4 * origin + 2) >> 2);
}

/// `null` means the texel is transparent.
fn intensityModifier(table: usize, selector: u2, transparent_mode: bool) ?i32 {
    const t = intensity_tables[table];
    return switch (selector) {
        0 => if (transparent_mode) 0 else t[0],
        1 => t[1],
        2 => if (transparent_mode) null else -t[0],
        3 => -t[1],
    };
}

// Encoding

pub const Encoded = struct {
    bits: u64,
    /// Sum of squared RGB differences over the opaque texels.
    err: u32,
};

/// Encodes texels in row order into a color block. Punchthrough treats alpha below 128 as transparent.
pub fn encode(texels: [texel_count]RGBA8U, comptime kind: Kind) u64 {
    return encodeWithError(texels, kind).bits;
}

/// Like `encode`, but also returns the error the encoder expects the block to decode with.
pub fn encodeWithError(texels: [texel_count]RGBA8U, comptime kind: Kind) Encoded {
    var block: Block = .{ .pixels = undefined, .transparent = 0, .r = undefined, .g = undefined, .b = undefined, .transparent_lanes = undefined };
    var r: [texel_count]i32 = undefined;
    var g: [texel_count]i32 = undefined;
    var b: [texel_count]i32 = undefined;
    for (texels, 0..) |texel, i| {
        block.pixels[i] = .{ texel.r, texel.g, texel.b };
        r[i] = texel.r;
        g[i] = texel.g;
        b[i] = texel.b;
        if (kind == .etc2_punchthrough and texel.a < 128) block.transparent |= @as(u16, 1) << @intCast(i);
    }
    block.r = r;
    block.g = g;
    block.b = b;
    block.transparent_lanes = lanes(block.transparent);
    const transparent_mode = block.transparent != 0;

    var best: Encoded = .{ .bits = 0, .err = std.math.maxInt(u32) };

    for ([_]bool{ false, true }) |flip| {
        const differential, const in_range = encodeDifferential(&block, flip, transparent_mode);
        keepBetter(&best, differential);
        // With both colors in differential range their 5 bits nearly always beat individual mode's 4,
        // so that's only worth trying when the colors had to be pulled together
        if (kind != .etc2_punchthrough and !in_range) keepBetter(&best, encodeIndividual(&block, flip));
    }

    if (kind != .etc1 and best.err != 0) {
        // In punchthrough the diff bit is the opaque bit, everywhere else it has to be set
        const diff_bit = !transparent_mode;
        if (cluster(&block)) |centers| {
            keepBetter(&best, encodeT(&block, centers, diff_bit, transparent_mode));
            keepBetter(&best, encodeH(&block, centers, diff_bit, transparent_mode));
        }
        // Planar blocks are always opaque
        if (!transparent_mode) keepBetter(&best, encodePlanar(&block, best.err));
    }

    return best;
}

// Fitting works on all 16 texels at once
const Ints = @Vector(texel_count, i32);
const Mask = @Vector(texel_count, bool);

/// Bit `i` of `bits` as lane `i`.
fn lanes(bits: u16) Mask {
    const ones: @Vector(texel_count, u16) = @splat(bits);
    const shifts = comptime std.simd.iota(u4, texel_count);
    return (ones >> shifts) & @as(@Vector(texel_count, u16), @splat(1)) == @as(@Vector(texel_count, u16), @splat(1));
}

const Block = struct {
    pixels: [texel_count]Rgb,
    /// Bit `i` set means texel `i` is transparent and only needs the transparent selector.
    transparent: u16,
    r: Ints,
    g: Ints,
    b: Ints,
    transparent_lanes: Mask,

    fn isTransparent(block: *const Block, i: usize) bool {
        return (block.transparent >> @intCast(i)) & 1 == 1;
    }
};

const Fit = struct {
    err: u32,
    selectors: [texel_count]u2,
};

fn keepBetter(best: *Encoded, candidate: Encoded) void {
    if (candidate.err < best.err) best.* = candidate;
}

fn encodeIndividual(block: *const Block, flip: bool) Encoded {
    var bases: [2]Rgb = undefined;
    var tables: [2]usize = undefined;
    var fits: [2]Fit = undefined;

    for (0..2) |sub| {
        const members = subblockMask(sub, flip);
        bases[sub] = quantize(average(block, members), 4);

        var table, var fit = fitSubblock(block, members, extendColor(bases[sub], 4), false);

        // The average ignores which way the modifiers push, so re-center on what was picked
        const refined = quantize(refineBase(block, members, table, fit.selectors, false), 4);
        if (!std.meta.eql(refined, bases[sub])) {
            const refined_table, const refined_fit = fitSubblock(block, members, extendColor(refined, 4), false);
            if (refined_fit.err < fit.err) {
                bases[sub] = refined;
                table = refined_table;
                fit = refined_fit;
            }
        }

        tables[sub] = table;
        fits[sub] = fit;
    }

    var bits: u64 = 0;
    inline for (0..3) |ch| {
        const shift = 8 * ch;
        bits |= put(bases[0][ch], 60 - shift) | put(bases[1][ch], 56 - shift);
    }
    bits |= packSubblockTail(tables, flip, false, mergeSelectors(fits, flip));

    return .{ .bits = bits, .err = fits[0].err + fits[1].err };
}

/// Also returns whether the subblock colors fit the offset range without being pulled together.
fn encodeDifferential(block: *const Block, flip: bool, transparent_mode: bool) struct { Encoded, bool } {
    // ETC1 and ETC2 need the diff bit set. Punchthrough uses it as the opaque bit instead.
    const diff_bit = !transparent_mode;

    var ideal: [2]Rgb = undefined;
    var ideal_tables: [2]usize = undefined;
    var ideal_fits: [2]Fit = undefined;
    for (0..2) |sub| {
        const members = subblockMask(sub, flip);
        const base = quantize(average(block, members), 5);
        const table, const fit = fitSubblock(block, members, extendColor(base, 5), transparent_mode);
        ideal[sub] = base;
        ideal_tables[sub] = table;
        ideal_fits[sub] = fit;

        const refined = quantize(refineBase(block, members, table, fit.selectors, transparent_mode), 5);
        if (std.meta.eql(refined, base)) continue;
        const refined_table, const refined_fit = fitSubblock(block, members, extendColor(refined, 5), transparent_mode);
        if (refined_fit.err < fit.err) {
            ideal[sub] = refined;
            ideal_tables[sub] = refined_table;
            ideal_fits[sub] = refined_fit;
        }
    }

    // The second color is stored as a 3 bit signed offset, so pull far apart colors together.
    // Try keeping each side and moving the other.
    var best: Encoded = .{ .bits = 0, .err = std.math.maxInt(u32) };
    for (0..2) |keep| {
        var bases = ideal;
        const other = 1 - keep;
        for (0..3) |ch| {
            const delta = std.math.clamp(ideal[1][ch] - ideal[0][ch], -4, 3);
            bases[other][ch] = if (keep == 0) bases[0][ch] + delta else bases[1][ch] - delta;
        }

        var tables: [2]usize = undefined;
        var fits: [2]Fit = undefined;
        for (0..2) |sub| {
            // The side that kept its color already has its fit
            if (std.meta.eql(bases[sub], ideal[sub])) {
                tables[sub] = ideal_tables[sub];
                fits[sub] = ideal_fits[sub];
            } else {
                tables[sub], fits[sub] = fitSubblock(block, subblockMask(sub, flip), extendColor(bases[sub], 5), transparent_mode);
            }
        }

        var bits: u64 = 0;
        inline for (0..3) |ch| {
            const shift = 8 * ch;
            bits |= put(bases[0][ch], 59 - shift) | put((bases[1][ch] - bases[0][ch]) & 0b111, 56 - shift);
        }
        bits |= packSubblockTail(tables, flip, diff_bit, mergeSelectors(fits, flip));

        keepBetter(&best, .{ .bits = bits, .err = fits[0].err + fits[1].err });

        // Both sides only differ when the colors were too far apart
        if (std.meta.eql(bases, ideal)) return .{ best, true };
    }
    return .{ best, false };
}

fn encodeT(block: *const Block, centers: [2]Rgb, diff_bit: bool, transparent_mode: bool) Encoded {
    const quantized = [2]Rgb{ quantize(centers[0], 4), quantize(centers[1], 4) };

    var best: Encoded = .{ .bits = 0, .err = std.math.maxInt(u32) };
    // Either cluster can be the lone color, the other one gets spread by the distance
    for (0..2) |single| {
        const colors = [2]Rgb{ quantized[single], quantized[1 - single] };
        const expanded = [2]Rgb{ extendColor(colors[0], 4), extendColor(colors[1], 4) };

        for (0..distance_table.len) |distance_index| {
            const fit = fitPaints(block, tPaints(expanded, @intCast(distance_index)), transparent_mode);
            if (fit.err >= best.err) continue;

            const r1, const g1, const b1 = colors[0];
            const r2, const g2, const b2 = colors[1];
            const d: i32 = @intCast(distance_index);

            // Red is split around bit 58, which along with bits 63..61 has to make the red sum overflow
            var bits = put(r1 >> 2, 59) | put(r1 & 3, 56) | put(g1, 52) | put(b1, 48);
            bits |= put(r2, 44) | put(g2, 40) | put(b2, 36);
            bits |= forceOverflow(r1 >> 2, r1 & 3, 61, 58);

            bits |= put(d >> 1, 34) | put(d & 1, 32) | put(@intFromBool(diff_bit), 33);
            bits |= packSelectors(fit.selectors);

            best = .{ .bits = bits, .err = fit.err };
        }
    }
    return best;
}

fn encodeH(block: *const Block, centers: [2]Rgb, diff_bit: bool, transparent_mode: bool) Encoded {
    const quantized = [2]Rgb{ quantize(centers[0], 4), quantize(centers[1], 4) };
    const first_larger = packedValue(quantized[0]) >= packedValue(quantized[1]);

    var best: Encoded = .{ .bits = 0, .err = std.math.maxInt(u32) };
    for (0..distance_table.len) |distance_index| {
        // The lowest distance bit isn't stored, it comes from which color is larger
        const want_larger_first = distance_index & 1 == 1;
        const colors = if (first_larger == want_larger_first)
            quantized
        else
            [2]Rgb{ quantized[1], quantized[0] };
        if ((packedValue(colors[0]) >= packedValue(colors[1])) != want_larger_first) continue;

        const expanded = [2]Rgb{ extendColor(colors[0], 4), extendColor(colors[1], 4) };
        const fit = fitPaints(block, hPaints(expanded, @intCast(distance_index)), transparent_mode);
        if (fit.err >= best.err) continue;

        const r1, const g1, const b1 = colors[0];
        const r2, const g2, const b2 = colors[1];
        const d: i32 = @intCast(distance_index);

        var bits = put(r1, 59) | put(g1 >> 1, 56) | put(g1 & 1, 52) | put(b1 >> 3, 51) | put(b1 & 7, 47);
        bits |= put(r2, 43) | put(g2, 39) | put(b2, 35);

        // Red must not overflow, green must
        bits |= preventOverflow(bits, 58, 63);
        bits |= forceOverflow(((g1 & 1) << 1) | (b1 >> 3), (b1 & 7) >> 1, 53, 50);

        bits |= put(d >> 2, 34) | put((d >> 1) & 1, 32) | put(@intFromBool(diff_bit), 33);
        bits |= packSelectors(fit.selectors);

        best = .{ .bits = bits, .err = fit.err };
    }
    return best;
}

/// `best_err` is the best error so far, the neighbour search is skipped when planar is far off it.
fn encodePlanar(block: *const Block, best_err_so_far: u32) Encoded {
    var plane: [3]Rgb = undefined;
    var starts: [3][3]i32 = undefined;
    var start_errs: [3]u32 = undefined;

    // Channels don't affect each other, so fit each one on its own
    inline for (.{ block.r, block.g, block.b }, 0..) |channel, ch| {
        const precision: u4 = if (ch == 1) 7 else 6;

        // Least squares fit of value = a + bx * x + by * y over the 4x4 grid
        var sum: f32 = 0;
        var sum_x: f32 = 0;
        var sum_y: f32 = 0;
        for (block.pixels, 0..) |pixel, i| {
            const v: f32 = @floatFromInt(pixel[ch]);
            sum += v;
            sum_x += (@as(f32, @floatFromInt(i % 4)) - 1.5) * v;
            sum_y += (@as(f32, @floatFromInt(i / 4)) - 1.5) * v;
        }
        // Each centered coordinate squared sums to 20 over the grid
        const slope_x = sum_x / 20;
        const slope_y = sum_y / 20;
        const origin = sum / 16 - 1.5 * slope_x - 1.5 * slope_y;
        const ideal = [3]f32{ origin, origin + 4 * slope_x, origin + 4 * slope_y };

        for (&starts[ch], ideal) |*s, value| s.* = quantizeFloat(value, precision);
        const d = planarValues(extend(starts[ch][0], precision), extend(starts[ch][1], precision), extend(starts[ch][2], precision)) - channel;
        start_errs[ch] = @intCast(@reduce(.Add, d * d));
    }

    // The neighbours only shave a little off, so when rounding is far behind they won't catch up
    const rounded_err = start_errs[0] + start_errs[1] + start_errs[2];
    const search = rounded_err / 2 < best_err_so_far;

    var err: u32 = 0;
    inline for (.{ block.r, block.g, block.b }, 0..) |channel, ch| {
        const precision: u4 = if (ch == 1) 7 else 6;
        const start = starts[ch];

        // Rounding each corner on its own isn't always best, so try the neighbours too
        var best_err: u32 = start_errs[ch];
        var best_q = start;
        const max_q = (@as(i32, 1) << precision) - 1;
        var offsets: [3]i32 = .{ -1, -1, -1 };
        while (search) {
            var q: [3]i32 = undefined;
            var in_range = true;
            for (&q, start, offsets) |*value, s, o| {
                value.* = s + o;
                if (value.* < 0 or value.* > max_q) in_range = false;
            }

            if (in_range) {
                const o = extend(q[0], precision);
                const h = extend(q[1], precision);
                const v = extend(q[2], precision);
                const d = planarValues(o, h, v) - channel;
                const channel_err: u32 = @intCast(@reduce(.Add, d * d));
                if (channel_err < best_err) {
                    best_err = channel_err;
                    best_q = q;
                }
            }

            // Step through all 27 offset combinations
            var digit: usize = 0;
            while (digit < 3) : (digit += 1) {
                offsets[digit] += 1;
                if (offsets[digit] <= 1) break;
                offsets[digit] = -1;
            }
            if (digit == 3) break;
        }

        for (0..3) |corner| plane[corner][ch] = best_q[corner];
        err += best_err;
    }

    const ro, const go, const bo = plane[0];
    const rh, const gh, const bh = plane[1];
    const rv, const gv, const bv = plane[2];

    var bits = put(ro, 57) | put(go >> 6, 56) | put(go & 63, 49);
    bits |= put(bo >> 5, 48) | put((bo >> 3) & 3, 43) | put(bo & 7, 39);
    bits |= put(rh >> 1, 34) | put(rh & 1, 32) | put(gh, 25) | put(bh, 19);
    bits |= put(rv, 13) | put(gv, 6) | put(bv, 0);
    bits |= put(1, 33);

    // Red and green must not overflow, blue must
    bits |= preventOverflow(bits, 58, 63);
    bits |= preventOverflow(bits, 50, 55);
    bits |= forceOverflow((bo >> 3) & 3, (bo & 7) >> 1, 45, 42);

    return .{ .bits = bits, .err = err };
}

/// Sets the free bits next to a base color so `base + delta` lands outside 0..31.
///
/// The base's low 2 bits are `low` and the top 2 bits of the delta are `delta_low`. `base_shift` is where
/// the three free high bits of the base start and `delta_sign` is the delta's sign bit.
fn forceOverflow(low: i32, delta_low: i32, comptime base_shift: u6, comptime delta_sign: u6) u64 {
    // A base of 28 + low with a positive delta goes past 31, or a base of low with a negative one goes under 0
    return if (low + delta_low >= 4) @as(u64, 0b111) << base_shift else @as(u64, 1) << delta_sign;
}

/// Picks the free high bit of a base color so it can't overflow with its delta.
fn preventOverflow(bits: u64, comptime delta_sign: u6, comptime free_bit: u6) u64 {
    // A negative delta needs a base of at least 16, a positive one at most 15
    return @as(u64, @intFromBool(bit(bits, delta_sign))) << free_bit;
}

/// `value` moved up to bit `shift`.
fn put(value: i32, shift: u6) u64 {
    return @as(u64, @intCast(value)) << shift;
}

fn packSubblockTail(tables: [2]usize, flip: bool, diff_bit: bool, selectors: [texel_count]u2) u64 {
    return put(@intCast(tables[0]), 37) | put(@intCast(tables[1]), 34) |
        put(@intFromBool(diff_bit), 33) | put(@intFromBool(flip), 32) |
        packSelectors(selectors);
}

fn packSelectors(selectors: [texel_count]u2) u64 {
    var bits: u64 = 0;
    for (selectors, 0..) |selector, i| {
        const j = columnIndex(i);
        bits |= put(selector >> 1, 16 + j) | put(selector & 1, j);
    }
    return bits;
}

fn mergeSelectors(fits: [2]Fit, flip: bool) [texel_count]u2 {
    var selectors: [texel_count]u2 = undefined;
    for (&selectors, 0..) |*selector, i| selector.* = fits[subblockOf(i, flip)].selectors[i];
    return selectors;
}

/// Best table and selectors for the texels in `members` around `base`.
fn fitSubblock(block: *const Block, members: u16, base: Rgb, transparent_mode: bool) struct { usize, Fit } {
    const member_lanes = lanes(members);
    var best_table: usize = 0;
    var best_err: u32 = std.math.maxInt(u32);
    var best_selectors: Ints = @splat(0);

    for (0..intensity_tables.len) |table| {
        var paints: [4]Rgb = undefined;
        for (&paints, 0..) |*paint, selector| {
            // The transparent selector's color is never used
            paint.* = offset(base, intensityModifier(table, @intCast(selector), transparent_mode) orelse 0);
        }

        const err, const selectors = closestPaints(block, member_lanes, paints, transparent_mode);
        if (err < best_err) {
            best_err = err;
            best_selectors = selectors;
            best_table = table;
        }
    }
    return .{ best_table, .{ .err = best_err, .selectors = toSelectors(best_selectors) } };
}

fn fitPaints(block: *const Block, paints: [4]Rgb, transparent_mode: bool) Fit {
    const err, const selectors = closestPaints(block, @splat(true), paints, transparent_mode);
    return .{ .err = err, .selectors = toSelectors(selectors) };
}

/// The closest paint for every texel in `members`, and the total error over them.
fn closestPaints(block: *const Block, members: Mask, paints: [4]Rgb, transparent_mode: bool) struct { u32, Ints } {
    var best_err: Ints = @splat(std.math.maxInt(i32));
    var best_selector: Ints = @splat(0);
    for (paints, 0..) |paint, selector| {
        if (transparent_mode and selector == 2) continue;
        const dr = block.r - @as(Ints, @splat(paint[0]));
        const dg = block.g - @as(Ints, @splat(paint[1]));
        const db = block.b - @as(Ints, @splat(paint[2]));
        const d = dr * dr + dg * dg + db * db;
        const closer = d < best_err;
        best_err = @select(i32, closer, d, best_err);
        best_selector = @select(i32, closer, @as(Ints, @splat(@intCast(selector))), best_selector);
    }

    const zero: Ints = @splat(0);
    best_err = @select(i32, block.transparent_lanes, zero, best_err);
    best_selector = @select(i32, block.transparent_lanes, @as(Ints, @splat(2)), best_selector);
    best_err = @select(i32, members, best_err, zero);
    return .{ @intCast(@reduce(.Add, best_err)), best_selector };
}

fn toSelectors(v: Ints) [texel_count]u2 {
    const values: [texel_count]i32 = v;
    var selectors: [texel_count]u2 = undefined;
    for (&selectors, values) |*sel, value| sel.* = @intCast(value);
    return selectors;
}

/// The base color that would center the chosen modifiers on the texels.
fn refineBase(block: *const Block, members: u16, table: usize, selectors: [texel_count]u2, transparent_mode: bool) Rgb {
    var sum: Rgb = .{ 0, 0, 0 };
    var count: i32 = 0;
    for (0..texel_count) |i| {
        if ((members >> @intCast(i)) & 1 == 0 or block.isTransparent(i)) continue;
        const modifier = intensityModifier(table, selectors[i], transparent_mode).?;
        for (&sum, block.pixels[i]) |*s, p| s.* += p - modifier;
        count += 1;
    }
    if (count == 0) return .{ 0, 0, 0 };

    var result: Rgb = undefined;
    for (&result, sum) |*r, s| r.* = clamp255(@divFloor(s + @divFloor(count, 2), count));
    return result;
}

fn average(block: *const Block, members: u16) Rgb {
    var sum: Rgb = .{ 0, 0, 0 };
    var count: i32 = 0;
    for (0..texel_count) |i| {
        if ((members >> @intCast(i)) & 1 == 0 or block.isTransparent(i)) continue;
        for (&sum, block.pixels[i]) |*s, p| s.* += p;
        count += 1;
    }
    if (count == 0) return .{ 0, 0, 0 };

    var result: Rgb = undefined;
    for (&result, sum) |*r, s| r.* = @divFloor(s + @divFloor(count, 2), count);
    return result;
}

/// The opaque texel furthest from `color`, `null` if there are none.
fn furthestFrom(block: *const Block, color: Rgb) ?usize {
    var furthest: ?usize = null;
    var widest: u32 = 0;
    for (block.pixels, 0..) |p, i| {
        if (block.isTransparent(i)) continue;
        const d = distance(p, color);
        if (furthest == null or d > widest) {
            widest = d;
            furthest = i;
        }
    }
    return furthest;
}

/// Splits the opaque texels into two groups with a few rounds of k-means. `null` if they're all the same.
fn cluster(block: *const Block) ?[2]Rgb {
    // Seed with the texel furthest from the mean, and the one furthest from that
    const mean = average(block, 0xFFFF);
    const first = furthestFrom(block, mean) orelse return null;
    const second = furthestFrom(block, block.pixels[first]) orelse return null;
    if (distance(block.pixels[first], block.pixels[second]) == 0) return null;
    const seeds: [2]usize = .{ first, second };

    var centers = [2]Rgb{ block.pixels[seeds[0]], block.pixels[seeds[1]] };
    for (0..4) |_| {
        var sums = [2]Rgb{ .{ 0, 0, 0 }, .{ 0, 0, 0 } };
        var counts = [2]i32{ 0, 0 };
        for (block.pixels, 0..) |pixel, i| {
            if (block.isTransparent(i)) continue;
            const group: usize = @intFromBool(distance(pixel, centers[1]) < distance(pixel, centers[0]));
            for (&sums[group], pixel) |*s, p| s.* += p;
            counts[group] += 1;
        }
        for (&centers, sums, counts) |*center, sum, count| {
            if (count == 0) continue;
            for (center, sum) |*c, s| c.* = @divFloor(s + @divFloor(count, 2), count);
        }
    }
    return centers;
}

// Bit and color helpers

fn bit(bits: u64, comptime index: u6) bool {
    return (bits >> index) & 1 == 1;
}

fn field(bits: u64, comptime high: comptime_int, comptime low: comptime_int) i32 {
    const mask: u64 = (1 << (high - low + 1)) - 1;
    return @intCast((bits >> low) & mask);
}

fn signed3(value: i32) i32 {
    return if (value >= 4) value - 8 else value;
}

fn overflows(base: i32, delta: i32) bool {
    const sum = base + signed3(delta);
    return sum < 0 or sum > 31;
}

/// Texel `i` in row order is stored at index `x * 4 + y`.
fn columnIndex(i: usize) u6 {
    return @intCast((i % 4) * 4 + i / 4);
}

fn selectorOf(bits: u64, i: usize) u2 {
    const j = columnIndex(i);
    return @intCast((((bits >> (16 + j)) & 1) << 1) | ((bits >> j) & 1));
}

/// Without flip the subblocks are the left and right halves, with flip the top and bottom.
fn subblockOf(i: usize, flip: bool) usize {
    return @intFromBool(if (flip) i / 4 >= 2 else i % 4 >= 2);
}

fn subblockMask(sub: usize, flip: bool) u16 {
    var mask: u16 = 0;
    for (0..texel_count) |i| {
        if (subblockOf(i, flip) == sub) mask |= @as(u16, 1) << @intCast(i);
    }
    return mask;
}

fn packedValue(color: Rgb) i32 {
    return (color[0] << 8) | (color[1] << 4) | color[2];
}

fn extend(value: i32, precision: u4) i32 {
    return switch (precision) {
        4 => extend4(value),
        5 => extend5(value),
        6 => extend6(value),
        7 => extend7(value),
        else => unreachable,
    };
}

fn extend4(value: i32) i32 {
    return (value << 4) | value;
}

fn extend5(value: i32) i32 {
    return (value << 3) | (value >> 2);
}

fn extend6(value: i32) i32 {
    return (value << 2) | (value >> 4);
}

fn extend7(value: i32) i32 {
    return (value << 1) | (value >> 6);
}

fn extendColor(color: Rgb, precision: u4) Rgb {
    return .{ extend(color[0], precision), extend(color[1], precision), extend(color[2], precision) };
}

/// Nearest value at `precision` bits for an 8 bit color.
fn quantize(color: Rgb, precision: u4) Rgb {
    var result: Rgb = undefined;
    for (&result, color) |*r, c| r.* = quantizeFloat(@floatFromInt(c), precision);
    return result;
}

fn quantizeFloat(value: f32, precision: u4) i32 {
    const max: f32 = @floatFromInt((@as(i32, 1) << precision) - 1);
    return @intFromFloat(@round(std.math.clamp(value, 0, 255) * max / 255));
}

fn offset(color: Rgb, amount: i32) Rgb {
    return .{ clamp255(color[0] + amount), clamp255(color[1] + amount), clamp255(color[2] + amount) };
}

fn clamp255(value: i32) i32 {
    return std.math.clamp(value, 0, 255);
}

fn distance(a: Rgb, b: Rgb) u32 {
    var sum: u32 = 0;
    for (a, b) |x, y| sum += @intCast((x - y) * (x - y));
    return sum;
}

fn toTexel(color: Rgb) RGBA8U {
    return .{ .r = @intCast(color[0]), .g = @intCast(color[1]), .b = @intCast(color[2]), .a = 255 };
}

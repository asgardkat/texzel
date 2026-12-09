//! Checks include/texzel.h against the C API: numbers, struct layouts and functions.

const std = @import("std");
const texzel = @import("texzel");
const c = @import("texzel_c");
const h = @import("texzel_h");

fn upper(comptime s: []const u8) []const u8 {
    comptime {
        @setEvalBranchQuota(10_000);
        var out: [s.len]u8 = undefined;
        _ = std.ascii.upperString(&out, s);
        const final = out;
        return &final;
    }
}

test "every format has its number in the header, and the header no others" {
    // The translated header holds all of libc's declarations too
    @setEvalBranchQuota(1_000_000);
    inline for (comptime std.enums.values(texzel.core.Format)) |f| {
        try std.testing.expectEqual(@backingInt(f), @field(h, "TEXZEL_FORMAT_" ++ upper(@tagName(f))));
    }
    var in_header: usize = 0;
    inline for (comptime std.meta.declarations(h)) |name| {
        if (comptime std.mem.startsWith(u8, name, "TEXZEL_FORMAT_") and !std.mem.eql(u8, name, "TEXZEL_FORMAT_NONE")) in_header += 1;
    }
    try std.testing.expectEqual(std.enums.values(texzel.core.Format).len, in_header);
}

test "results, pixels and versions match" {
    // The translated header holds all of libc's declarations too
    @setEvalBranchQuota(1_000_000);
    inline for (comptime std.enums.values(c.Result)) |r| {
        const name = if (r == .ok) "TEXZEL_OK" else "TEXZEL_ERROR_" ++ comptime upper(@tagName(r));
        try std.testing.expectEqual(@backingInt(r), @field(h, name));
        try std.testing.expectEqualStrings(name, std.mem.span(c.texzel_result_name(@backingInt(r))));
    }
    inline for (comptime std.enums.values(c.Pixels)) |p| {
        try std.testing.expectEqual(@backingInt(p), @field(h, "TEXZEL_PIXELS_" ++ upper(@tagName(p))));
    }
    try std.testing.expectEqual(c.api_version, h.TEXZEL_API_VERSION);
}

test "structs are laid out alike" {
    const pairs = .{
        .{ c.Shape, h.texzel_shape },
        .{ c.Bytes, h.texzel_bytes },
        .{ c.ReadOptions, h.texzel_read_options },
        .{ c.ConvertOptions, h.texzel_convert_options },
        .{ c.WriteOptions, h.texzel_write_options },
    };
    inline for (pairs) |pair| {
        const Z, const C = pair;
        try std.testing.expectEqual(@sizeOf(C), @sizeOf(Z));
        const z_fields = comptime std.meta.fieldNames(Z);
        try std.testing.expectEqual(std.meta.fieldNames(C).len, z_fields.len);
        inline for (z_fields) |field| {
            // `opaque` is a Zig keyword
            const name = if (comptime std.mem.eql(u8, field, "opaque_")) "opaque" else field;
            try std.testing.expectEqual(@offsetOf(C, name), @offsetOf(Z, field));
            try std.testing.expectEqual(@sizeOf(@FieldType(C, name)), @sizeOf(@FieldType(Z, field)));
        }
    }
}

test "the header declares every exported function, and nothing else" {
    // The translated header holds all of libc's declarations too
    @setEvalBranchQuota(1_000_000);
    comptime var declared = 0;
    inline for (comptime std.meta.declarations(h)) |name| {
        if (comptime std.mem.startsWith(u8, name, "texzel_") and @typeInfo(@TypeOf(@field(h, name))) == .@"fn") {
            if (!@hasDecl(c, name)) {
                std.debug.print("{s} isn't exported\n", .{name});
                return error.Missing;
            }
            declared += 1;
        }
    }
    comptime var exported = 0;
    inline for (comptime std.meta.declarations(c)) |name| {
        if (comptime std.mem.startsWith(u8, name, "texzel_")) {
            if (!@hasDecl(h, name)) {
                std.debug.print("{s} isn't in the header\n", .{name});
                return error.Missing;
            }
            exported += 1;
        }
    }
    try std.testing.expectEqual(exported, declared);
}

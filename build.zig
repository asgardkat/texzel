const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const texzel_mod = b.addModule("texzel", .{
        .root_source_file = b.path("src/texzel.zig"),
        .target = target,
        .optimize = optimize,
    });

    // Only for docs: C callers use the C API's libraries below, Zig ones the module
    const lib = b.addLibrary(.{
        .linkage = .static,
        .name = "texzel",
        .root_module = texzel_mod,
    });

    // Tests
    const tests = b.addTest(.{
        .name = "texzel_tests",
        .root_module = texzel_mod,
    });
    const run_tests = b.addRunArtifact(tests);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);

    // C API, see include/texzel.h
    const c_mod = b.createModule(.{
        .root_source_file = b.path("c/texzel_c.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = if (target.result.os.tag == .windows) null else true,
        .imports = &.{
            .{ .name = "texzel", .module = texzel_mod },
        },
    });
    const c_static = b.addLibrary(.{
        .linkage = .static,
        .name = "texzel_static",
        .root_module = c_mod,
    });
    c_static.bundle_compiler_rt = true;
    c_static.installHeader(b.path("include/texzel.h"), "texzel.h");
    b.installArtifact(c_static);
    const c_shared = b.addLibrary(.{
        .linkage = .dynamic,
        .name = "texzel",
        .root_module = c_mod,
    });
    // In lib, as the command line tool's texzel.pdb is in bin
    const windows = target.result.os.tag == .windows;
    b.getInstallStep().dependOn(&b.addInstallArtifact(c_shared, .{
        .dest_dir = .{ .override = .lib },
        .pdb_dir = if (windows) .{ .override = .lib } else .default,
    }).step);

    const header = b.addTranslateC(.{
        .root_source_file = b.path("include/texzel.h"),
        .target = target,
        .optimize = optimize,
    });
    const header_tests = b.addTest(.{
        .name = "texzel_header_tests",
        .root_module = b.createModule(.{
            .root_source_file = b.path("c/header_test.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "texzel", .module = texzel_mod },
                .{ .name = "texzel_c", .module = c_mod },
                .{ .name = "texzel_h", .module = header.createModule() },
            },
        }),
    });
    test_step.dependOn(&b.addRunArtifact(header_tests).step);

    // The same C program against each library
    for ([_]*std.Build.Step.Compile{ c_static, c_shared }) |c_lib| {
        const shared = c_lib == c_shared;
        const c_test = b.addExecutable(.{
            .name = if (shared) "texzel_c_test_shared" else "texzel_c_test",
            .root_module = b.createModule(.{
                .target = target,
                .optimize = optimize,
                .link_libc = true,
            }),
        });
        const flags: []const []const u8 = &.{ "-std=c99", "-Wall", "-Wextra", "-Werror" };
        c_test.root_module.addCSourceFile(.{ .file = b.path("c/test.c"), .flags = if (shared) flags ++ &[_][]const u8{"-DTEXZEL_SHARED"} else flags });
        c_test.root_module.addIncludePath(b.path("include"));
        c_test.root_module.linkLibrary(c_lib);
        const run_c_test = b.addRunArtifact(c_test);
        run_c_test.expectExitCode(0);
        // A musl shared build needs musl's loader, which glibc hosts lack, so it runs only on musl hosts
        run_c_test.skip_foreign_checks = shared;
        test_step.dependOn(&run_c_test.step);
    }

    // Command line tool
    const cli_mod = b.createModule(.{
        .root_source_file = b.path("cli/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "texzel", .module = texzel_mod },
        },
    });
    const cli = b.addExecutable(.{
        .name = "texzel",
        .root_module = cli_mod,
    });
    b.installArtifact(cli);

    const run_cli = b.addRunArtifact(cli);
    run_cli.addPassthruArgs();
    const run_step = b.step("run", "Run the texzel command line");
    run_step.dependOn(&run_cli.step);

    const cli_tests = b.addTest(.{
        .name = "texzel_cli_tests",
        .root_module = cli_mod,
    });
    test_step.dependOn(&b.addRunArtifact(cli_tests).step);

    // Docs
    const install_docs = b.addInstallDirectory(.{
        .source_dir = lib.getEmittedDocs(),
        .install_dir = .prefix,
        .install_subdir = "docs",
    });

    const docs_step = b.step("docs", "Install docs");
    docs_step.dependOn(&install_docs.step);

    // Benchmarks against other libraries, fetched lazily by `zig build bench` only
    const bench_step = b.step("bench", "Compare texzel against other texture libraries");
    const bench_mod = b.createModule(.{
        .root_source_file = b.path("bench/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "texzel", .module = texzel_mod },
        },
    });
    if (bench_libs.module(b, bench_step, target, optimize)) |libs| {
        bench_mod.addImport("libs", libs);
    }

    const bench_exe = b.addExecutable(.{
        .name = "texzel_bench",
        .root_module = bench_mod,
    });
    const run_bench = b.addRunArtifact(bench_exe);
    run_bench.addPassthruArgs();
    bench_step.dependOn(&run_bench.step);
}

/// The C and C++ libraries the bench compares against, see bench/libs.h.
const bench_libs = struct {
    const names = [_][]const u8{ "bcdec", "etcdec", "stb", "bc7enc", "etcpak", "astcenc" };

    /// `null` until every library has been fetched.
    fn module(
        b: *std.Build,
        bench_step: *std.Build.Step,
        target: std.Build.ResolvedTarget,
        optimize: std.builtin.OptimizeMode,
    ) ?*std.Build.Module {
        var deps: [names.len]*std.Build.Dependency = undefined;
        var missing = false;
        for (&deps, names) |*dep, name| {
            if (b.dependencyStep(bench_step, name, .{})) |d| dep.* = d else missing = true;
        }
        if (missing) return null;
        const bcdec, const etcdec, const stb, const bc7enc, const etcpak, const astcenc = deps;

        const t = b.addTranslateC(.{
            .root_source_file = b.path("bench/libs.h"),
            .target = target,
            .optimize = optimize,
        });
        for ([_]std.Build.LazyPath{ b.path("bench"), bcdec.path(""), etcdec.path(""), stb.path("") }) |dir| t.addIncludePath(dir);
        const mod = t.createModule();

        // Several of them sign extend with shifts or type pun in ways UBSan traps on
        const c_flags = [_][]const u8{ "-std=c99", "-fno-sanitize=undefined" };
        const cpp_flags = [_][]const u8{ "-std=c++20", "-fno-sanitize=undefined" };

        // bc7enc and etcpak both have a bc7enc.h, so each gets its own library with only its own headers
        const single_header = staticLib(b, "bench_single_header", target, optimize, &.{ b.path("bench"), bcdec.path(""), etcdec.path(""), stb.path("") });
        single_header.root_module.addCSourceFile(.{ .file = b.path("bench/libs.c"), .flags = &c_flags });

        const richgel = staticLib(b, "bench_bc7enc", target, optimize, &.{ b.path("bench"), bcdec.path(""), etcdec.path(""), stb.path(""), bc7enc.path("") });
        richgel.root_module.addCSourceFiles(.{ .root = bc7enc.path(""), .files = &.{"bc7enc.c"}, .flags = &c_flags });
        richgel.root_module.addCSourceFile(.{ .file = b.path("bench/libs_bc7enc.c"), .flags = &c_flags });
        richgel.root_module.addCSourceFile(.{ .file = bc7enc.path("bc7decomp.cpp"), .flags = &cpp_flags });
        richgel.root_module.addCSourceFile(.{ .file = b.path("bench/libs_rgbcx.cpp"), .flags = &cpp_flags });

        // etcpak's decoder calls bcdec, which libs.c builds
        const wolfpld = staticLib(b, "bench_etcpak", target, optimize, &.{ b.path("bench"), etcpak.path(""), bcdec.path(""), etcdec.path(""), stb.path("") });
        wolfpld.root_module.addCSourceFiles(.{
            .root = etcpak.path(""),
            .files = &.{ "ProcessRGB.cpp", "ProcessDxtc.cpp", "Tables.cpp", "Dither.cpp", "bc7enc.cpp", "Decode.cpp" },
            .flags = &cpp_flags,
        });
        wolfpld.root_module.addCSourceFile(.{ .file = b.path("bench/libs_etcpak.cpp"), .flags = &cpp_flags });

        // Only astcenc's decoder is needed, which its own define trims it down to. It picks SIMD from the target.
        const arm = staticLib(b, "bench_astcenc", target, optimize, &.{ b.path("bench"), bcdec.path(""), etcdec.path(""), stb.path(""), astcenc.path("Source") });
        arm.root_module.addCSourceFiles(.{
            .root = astcenc.path("Source"),
            .files = &.{
                "astcenc_averages_and_directions.cpp",   "astcenc_block_sizes.cpp",                 "astcenc_color_quantize.cpp",
                "astcenc_color_unquantize.cpp",          "astcenc_compress_symbolic.cpp",           "astcenc_compute_variance.cpp",
                "astcenc_decompress_symbolic.cpp",       "astcenc_diagnostic_trace.cpp",            "astcenc_entry.cpp",
                "astcenc_find_best_partitioning.cpp",    "astcenc_ideal_endpoints_and_weights.cpp", "astcenc_image.cpp",
                "astcenc_integer_sequence.cpp",          "astcenc_lz_optimize.cpp",                 "astcenc_mathlib.cpp",
                "astcenc_mathlib_softfloat.cpp",         "astcenc_partition_tables.cpp",            "astcenc_percentile_tables.cpp",
                "astcenc_pick_best_endpoint_format.cpp", "astcenc_quantization.cpp",                "astcenc_symbolic_physical.cpp",
                "astcenc_weight_align.cpp",              "astcenc_weight_quant_xfer_tables.cpp",
            },
            .flags = &(cpp_flags ++ [_][]const u8{"-DASTCENC_DECOMPRESS_ONLY"}),
        });
        arm.root_module.addCSourceFile(.{ .file = b.path("bench/libs_astcenc.cpp"), .flags = &cpp_flags });

        for ([_]*std.Build.Step.Compile{ single_header, richgel, wolfpld, arm }) |lib| mod.linkLibrary(lib);
        return mod;
    }

    fn staticLib(
        b: *std.Build,
        name: []const u8,
        target: std.Build.ResolvedTarget,
        optimize: std.builtin.OptimizeMode,
        include_dirs: []const std.Build.LazyPath,
    ) *std.Build.Step.Compile {
        const lib = b.addLibrary(.{
            .linkage = .static,
            .name = name,
            .root_module = b.createModule(.{ .target = target, .optimize = optimize, .link_libcpp = true }),
        });
        for (include_dirs) |dir| lib.root_module.addIncludePath(dir);
        return lib;
    }
};

const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const texzel_mod = b.addModule("texzel", .{
        .root_source_file = b.path("src/texzel.zig"),
        .target = target,
        .optimize = optimize,
    });

    const lib = b.addLibrary(.{
        .linkage = .static,
        .name = "texzel",
        .root_module = texzel_mod,
    });
    b.installArtifact(lib);

    // Tests
    const tests = b.addTest(.{
        .name = "texzel_tests",
        .root_module = texzel_mod,
    });
    const run_tests = b.addRunArtifact(tests);

    const test_step = b.step("test", "Run unit tests");
    test_step.dependOn(&run_tests.step);

    // Docs
    const install_docs = b.addInstallDirectory(.{
        .source_dir = lib.getEmittedDocs(),
        .install_dir = .prefix,
        .install_subdir = "docs",
    });

    const docs_step = b.step("docs", "Install docs");
    docs_step.dependOn(&install_docs.step);

    // Benchmarks against bcdec. It's lazy and tied to this step, so only `zig build bench` fetches it.
    const bench_step = b.step("bench", "Compare texzel against bcdec");
    const bench_mod = b.createModule(.{
        .root_source_file = b.path("bench/main.zig"),
        .target = target,
        .optimize = optimize,
        .imports = &.{
            .{ .name = "texzel", .module = texzel_mod },
        },
    });
    if (b.dependencyStep(bench_step, "bcdec", .{})) |dep| {
        bench_mod.addImport("bcdec", bcdec.cApi(b, dep, target, optimize));
    }

    const bench_exe = b.addExecutable(.{
        .name = "texzel_bench",
        .root_module = bench_mod,
    });
    const run_bench = b.addRunArtifact(bench_exe);
    run_bench.addPassthruArgs();
    bench_step.dependOn(&run_bench.step);
}

/// bcdec, a header only BCn decoder. Just the bench uses it.
const bcdec = struct {
    fn cApi(b: *std.Build, dep: *std.Build.Dependency, target: std.Build.ResolvedTarget, optimize: std.builtin.OptimizeMode) *std.Build.Module {
        const t = b.addTranslateC(.{
            .root_source_file = dep.path("bcdec.h"),
            .target = target,
            .optimize = optimize,
        });
        const mod = t.createModule();
        mod.addIncludePath(dep.path(""));
        mod.addCSourceFile(.{
            .file = b.path("bench/bcdec.c"),
            .flags = &.{
                "-std=c99",
                // It sign extends with shifts that UBSan traps on
                "-fno-sanitize=undefined",
            },
        });
        return mod;
    }
};

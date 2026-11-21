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

    // Benchmarks
    const bench_exe = b.addExecutable(.{
        .name = "texzel_bench",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/bench.zig"),
            .target = target,
            .optimize = optimize,
            .imports = &.{
                .{ .name = "texzel", .module = texzel_mod },
            },
        }),
    });
    b.installArtifact(bench_exe);

    const run_bench = b.addRunArtifact(bench_exe);
    run_bench.step.dependOn(b.getInstallStep());
    run_bench.addPassthruArgs();

    const bench_step = b.step("bench", "Run the Texzel benchmarks");
    bench_step.dependOn(&run_bench.step);
}

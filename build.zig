const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const vaxis = b.dependency("vaxis", .{
        .target = target,
        .optimize = optimize,
    });

    const zf = b.dependency("zf", .{
        .target = target,
        .optimize = optimize,
    });

    const pluck_mod = b.addModule("pluck", .{
        .root_source_file = b.path("src/pluck.zig"),
        .target = target,
        .optimize = optimize,
    });
    pluck_mod.addImport("vaxis", vaxis.module("vaxis"));
    pluck_mod.addImport("zf", zf.module("zf"));

    const test_exe = b.addTest(.{
        .root_module = pluck_mod,
    });
    const test_run = b.addRunArtifact(test_exe);
    const test_step = b.step("test", "test pluck");
    test_step.dependOn(&test_run.step);

    const check_step = b.step("check", "check pluck compiles");
    check_step.dependOn(&test_exe.step);

    const examples: []const []const u8 = &.{ "simple", "queue" };
    for (examples) |example| {
        const exe = b.addExecutable(.{
            .name = example,
            .root_module = b.createModule(.{
                .root_source_file = b.path(b.fmt("examples/{s}.zig", .{example})),
                .target = target,
                .optimize = optimize,
                .imports = &.{
                    .{ .name = "pluck", .module = pluck_mod },
                },
            }),
        });

        const run_exe = b.addRunArtifact(exe);
        const run_step = b.step(b.fmt("run-{s}", .{example}), "run example");
        run_step.dependOn(&run_exe.step);

        check_step.dependOn(&exe.step);
    }
}

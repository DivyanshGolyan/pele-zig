const std = @import("std");

pub fn build(b: *std.Build) void {
    const pele = b.addModule("pele", .{
        .root_source_file = b.path("src/root.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
    const exe = b.addExecutable(.{
        .name = "pele",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = pele.resolved_target,
            .optimize = pele.optimize,
            .imports = &.{.{ .name = "pele", .module = pele }},
        }),
    });
    b.installArtifact(exe);
    const tests = b.addRunArtifact(b.addTest(.{ .root_module = pele }));
    b.step("test", "Run library tests").dependOn(&tests.step);
}

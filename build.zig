const std = @import("std");

pub fn build(b: *std.Build) void {
    const pele = b.addModule("pele", .{
        .root_source_file = b.path("src/root.zig"),
        .target = b.standardTargetOptions(.{}),
        .optimize = b.standardOptimizeOption(.{}),
    });
    const tests = b.addRunArtifact(b.addTest(.{ .root_module = pele }));
    b.step("test", "Run library tests").dependOn(&tests.step);
}

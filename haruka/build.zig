const std = @import("std");

pub fn build(b: *std.Build) void {
    // Standart target and optimization options.
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    
    // The executable itself is added and installed
    const exe = b.addExecutable(.{
        .name = "haruka",
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/main.zig"),
            .target = target,
            .optimize = optimize,
        }),
    });
    b.installArtifact(exe);

    // A run step is added for convenience.
    const run_exe = b.addRunArtifact(exe);
    const run_step = b.step("run", "Run haruka");
    run_step.dependOn(&run_exe.step);
}

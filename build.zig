const std = @import("std");

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const gameplay_tags = b.addModule("gameplay_tags", .{
        .root_source_file = b.path("src/gameplay_tags.zig"),
        .target = target,
        .optimize = optimize,
    });
    const gameplay_attributes = b.addModule("gameplay_attributes", .{
        .root_source_file = b.path("src/gameplay_attributes.zig"),
        .target = target,
        .optimize = optimize,
    });
    const gameplay_interaction = b.addModule("gameplay_interaction", .{
        .root_source_file = b.path("src/gameplay_interaction.zig"),
        .target = target,
        .optimize = optimize,
    });

    const gameplay = b.addModule("zengy_gameplay", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    gameplay.addImport("gameplay_tags", gameplay_tags);
    gameplay.addImport("gameplay_attributes", gameplay_attributes);
    gameplay.addImport("gameplay_interaction", gameplay_interaction);

    const test_step = b.step("test", "Run Gameplay unit tests");
    inline for (.{ gameplay, gameplay_tags, gameplay_attributes, gameplay_interaction }) |module| {
        const module_tests = b.addTest(.{ .root_module = module });
        test_step.dependOn(&b.addRunArtifact(module_tests).step);
    }

    const headless_tests = [_]struct { name: []const u8, path: []const u8, import_name: []const u8, module: *std.Build.Module }{
        .{ .name = "tags", .path = "tests/tags_tests.zig", .import_name = "gameplay_tags", .module = gameplay_tags },
        .{ .name = "attributes", .path = "tests/attributes_tests.zig", .import_name = "gameplay_attributes", .module = gameplay_attributes },
        .{ .name = "interaction", .path = "tests/interaction_tests.zig", .import_name = "gameplay_interaction", .module = gameplay_interaction },
    };
    inline for (headless_tests) |suite| {
        const test_mod = b.createModule(.{
            .root_source_file = b.path(suite.path),
            .target = target,
            .optimize = optimize,
        });
        test_mod.addImport(suite.import_name, suite.module);
        const unit_tests = b.addTest(.{ .root_module = test_mod });
        test_step.dependOn(&b.addRunArtifact(unit_tests).step);
    }

    if (b.lazyDependency("zengy", .{ .target = target, .optimize = optimize, .@"sdk-only" = true })) |sdk| {
        const plugin = b.addModule("gameplay_plugin", .{
            .root_source_file = b.path("src/plugin.zig"),
            .target = target,
            .optimize = optimize,
        });
        plugin.addImport("engine", sdk.module("engine"));
        plugin.addImport("picking", sdk.module("picking"));
        plugin.addImport("gameplay_tags", gameplay_tags);
        plugin.addImport("gameplay_attributes", gameplay_attributes);
        plugin.addImport("gameplay_interaction", gameplay_interaction);

        const plugin_step = b.step("test-plugin", "Run optional Zengy plugin tests");
        const plugin_tests = b.addTest(.{ .root_module = plugin });
        plugin_step.dependOn(&b.addRunArtifact(plugin_tests).step);

        const plugin_suites = [_]struct { path: []const u8, picking: bool }{
            .{ .path = "tests/tags_plugin_tests.zig", .picking = false },
            .{ .path = "tests/attributes_plugin_tests.zig", .picking = false },
            .{ .path = "tests/interaction_plugin_tests.zig", .picking = true },
        };
        inline for (plugin_suites) |suite| {
            const test_mod = b.createModule(.{
                .root_source_file = b.path(suite.path),
                .target = target,
                .optimize = optimize,
            });
            test_mod.addImport("engine", sdk.module("engine"));
            test_mod.addImport("gameplay_plugin", plugin);
            test_mod.addImport("gameplay_tags", gameplay_tags);
            test_mod.addImport("gameplay_attributes", gameplay_attributes);
            test_mod.addImport("gameplay_interaction", gameplay_interaction);
            if (suite.picking) test_mod.addImport("picking", sdk.module("picking"));
            const unit_tests = b.addTest(.{ .root_module = test_mod });
            plugin_step.dependOn(&b.addRunArtifact(unit_tests).step);
        }
        test_step.dependOn(plugin_step);
    }

    const module_examples = [_]struct { name: []const u8, path: []const u8, import_name: []const u8 }{
        .{ .name = "tags", .path = "examples/tags/main.zig", .import_name = "gameplay_tags" },
        .{ .name = "attributes", .path = "examples/attributes/main.zig", .import_name = "gameplay_attributes" },
        .{ .name = "interaction", .path = "examples/interaction/main.zig", .import_name = "gameplay_interaction" },
    };
    const run_examples = b.step("run-examples", "Run one usage example per Gameplay module");
    inline for (module_examples) |module_example| {
        const module_example_mod = b.createModule(.{
            .root_source_file = b.path(module_example.path),
            .target = target,
            .optimize = optimize,
        });
        module_example_mod.addImport(module_example.import_name, b.modules.get(module_example.import_name).?);
        const module_example_exe = b.addExecutable(.{
            .name = "gameplay-" ++ module_example.name,
            .root_module = module_example_mod,
        });
        const module_example_run = b.addRunArtifact(module_example_exe);
        run_examples.dependOn(&module_example_run.step);
        test_step.dependOn(&module_example_run.step);
        const module_example_step = b.step("run-example-" ++ module_example.name, "Run the " ++ module_example.name ++ " example");
        module_example_step.dependOn(&module_example_run.step);
    }
    const run_example = b.step("run-example", "Run the headless Gameplay examples");
    run_example.dependOn(run_examples);

    const bench_mod = b.createModule(.{
        .root_source_file = b.path("bench/tags_bench.zig"),
        .target = target,
        .optimize = .ReleaseFast,
    });
    bench_mod.addImport("gameplay_tags", gameplay_tags);
    const bench_exe = b.addExecutable(.{ .name = "tags-bench", .root_module = bench_mod });
    const bench_step = b.step("bench", "Run tag cardinality and query benchmarks (ReleaseFast)");
    bench_step.dependOn(&b.addRunArtifact(bench_exe).step);

    addVisualExamples(b, target, optimize);
}

fn addVisualExamples(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: std.builtin.OptimizeMode,
) void {
    const wgpu_root = b.option([]const u8, "wgpu-root", "Absolute path to wgpu-native") orelse
        b.pathJoin(&.{ b.root.root_dir.path orelse ".", "..", "..", "..", ".deps", "wgpu-native" });
    const sdk = b.lazyDependency("zengy", .{
        .target = target,
        .optimize = optimize,
        .@"sdk-only" = true,
        .@"zengy-profile" = "desktop",
        .@"wgpu-root" = wgpu_root,
    }) orelse return;
    const zengy_mod = sdk.module("zengy");
    const draw_2d = zengy_mod.import_table.get("draw_2d") orelse return;
    const canvas = b.createModule(.{
        .root_source_file = b.path("examples/canvas.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    canvas.addImport("engine", sdk.module("engine"));
    canvas.addImport("zengy", zengy_mod);
    canvas.addImport("draw_2d", draw_2d);

    const module = b.createModule(.{
        .root_source_file = b.path("examples/interaction_visual/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    module.addImport("engine", sdk.module("engine"));
    module.addImport("zengy", zengy_mod);
    module.addImport("draw_2d", draw_2d);
    module.addImport("canvas", canvas);
    module.addImport("gameplay_interaction", b.modules.get("gameplay_interaction").?);
    const exe = b.addExecutable(.{
        .name = "gameplay-interaction-visual",
        .root_module = module,
    });
    exe.root_module.addRPath(.{ .cwd_relative = b.pathJoin(&.{ wgpu_root, "lib" }) });
    const run = b.addRunArtifact(exe);
    const run_visual = b.step("run-examples-visual", "Open the visual Gameplay examples");
    run_visual.dependOn(&run.step);
    const step = b.step("run-example-interaction-visual", "Open the visual interaction example");
    step.dependOn(&run.step);
}

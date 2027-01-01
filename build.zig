const std = @import("std");

const module_names = [_][]const u8{
    "actions",
    "interactions",
    "smart_objects",
    "attributes",
    "effects",
    "integrations",
};

pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const with_zengy = b.option(bool, "with-zengy", "Build optional Zengy plugins and visual examples") orelse false;
    const foundation_dep = b.dependency("zengy_foundation", .{ .target = target, .optimize = optimize });

    inline for (module_names) |name| {
        _ = b.addModule(name, .{
            .root_source_file = b.path("src/" ++ name ++ ".zig"),
            .target = target,
            .optimize = optimize,
        });
    }
    b.modules.get("interactions").?.addImport("conditions", foundation_dep.module("conditions"));
    b.modules.get("smart_objects").?.addImport("math", foundation_dep.module("math"));
    b.modules.get("smart_objects").?.addImport("conditions", foundation_dep.module("conditions"));
    b.modules.get("smart_objects").?.addImport("reservations", foundation_dep.module("reservations"));
    b.modules.get("attributes").?.addImport("modifiers", foundation_dep.module("modifiers"));
    b.modules.get("effects").?.addImport("modifiers", foundation_dep.module("modifiers"));
    b.modules.get("effects").?.addImport("attributes", b.modules.get("attributes").?);
    b.modules.get("integrations").?.addImport("math", foundation_dep.module("math"));

    const gameplay = b.addModule("zengy_gameplay", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
    });
    inline for (module_names) |name| {
        gameplay.addImport(name, b.modules.get(name).?);
    }

    const test_step = b.step("test", "Run Gameplay unit tests");
    const facade_tests = b.addTest(.{ .root_module = gameplay });
    test_step.dependOn(&b.addRunArtifact(facade_tests).step);
    inline for (module_names) |name| {
        const module_tests = b.addTest(.{ .root_module = b.modules.get(name).? });
        test_step.dependOn(&b.addRunArtifact(module_tests).step);
    }

    const integration = b.createModule(.{
        .root_source_file = b.path("tests/integration.zig"),
        .target = target,
        .optimize = optimize,
    });
    integration.addImport("actions", b.modules.get("actions").?);
    integration.addImport("interactions", b.modules.get("interactions").?);
    integration.addImport("smart_objects", b.modules.get("smart_objects").?);
    integration.addImport("attributes", b.modules.get("attributes").?);
    integration.addImport("effects", b.modules.get("effects").?);
    integration.addImport("integrations", b.modules.get("integrations").?);
    const integration_tests = b.addTest(.{ .root_module = integration });
    test_step.dependOn(&b.addRunArtifact(integration_tests).step);

    if (with_zengy) {
        if (b.lazyDependency("zengy", .{ .target = target, .optimize = optimize, .@"sdk-only" = true })) |sdk| {
            const plugin = b.addModule("gameplay_plugin", .{
                .root_source_file = b.path("src/plugin.zig"),
                .target = target,
                .optimize = optimize,
            });
            plugin.addImport("engine", sdk.module("engine"));
            inline for (.{ "actions", "interactions", "smart_objects", "attributes", "effects" }) |name| {
                plugin.addImport(name, b.modules.get(name).?);
            }
            const plugin_tests = b.addTest(.{ .root_module = plugin });
            const plugin_step = b.step("test-plugin", "Run optional Zengy plugin tests");
            plugin_step.dependOn(&b.addRunArtifact(plugin_tests).step);
            test_step.dependOn(plugin_step);
        }
    }

    const module_examples = [_]struct { name: []const u8, path: []const u8, imports: []const []const u8 }{
        .{ .name = "actions", .path = "examples/actions/main.zig", .imports = &.{"actions"} },
        .{ .name = "interactions", .path = "examples/interactions/main.zig", .imports = &.{"interactions"} },
        .{ .name = "smart-objects", .path = "examples/smart_objects/main.zig", .imports = &.{"smart_objects"} },
        .{ .name = "attributes", .path = "examples/attributes/main.zig", .imports = &.{"attributes"} },
        .{ .name = "effects", .path = "examples/effects/main.zig", .imports = &.{ "effects", "attributes" } },
        .{ .name = "npc", .path = "examples/npc/main.zig", .imports = &.{ "actions", "interactions", "smart_objects", "integrations" } },
    };
    const run_examples = b.step("run-examples", "Run one usage example per Gameplay module");
    inline for (module_examples) |module_example| {
        const module_example_mod = b.createModule(.{
            .root_source_file = b.path(module_example.path),
            .target = target,
            .optimize = optimize,
        });
        inline for (module_example.imports) |import_name| {
            module_example_mod.addImport(import_name, b.modules.get(import_name).?);
        }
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

    if (with_zengy) {
        addVisualExamples(b, target, optimize);
    }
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
        .root_source_file = b.path("examples/npc_visual/main.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
    });
    module.addImport("engine", sdk.module("engine"));
    module.addImport("zengy", zengy_mod);
    module.addImport("draw_2d", draw_2d);
    module.addImport("canvas", canvas);
    module.addImport("smart_objects", b.modules.get("smart_objects").?);
    module.addImport("interactions", b.modules.get("interactions").?);
    const exe = b.addExecutable(.{
        .name = "gameplay-npc-visual",
        .root_module = module,
    });
    exe.root_module.addRPath(.{ .cwd_relative = b.pathJoin(&.{ wgpu_root, "lib" }) });
    const run = b.addRunArtifact(exe);
    const run_visual = b.step("run-examples-visual", "Open the visual Gameplay examples");
    run_visual.dependOn(&run.step);
    const step = b.step("run-example-npc-visual", "Open the visual NPC example");
    step.dependOn(&run.step);
}

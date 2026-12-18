//! Small desktop canvas used by the visual Foundation examples.
//!
//! Opens an SDL3 window through Zengy, then draws rectangles and text with the
//! neutral graphics contract. Escape closes the window.

const std = @import("std");
const engine = @import("engine");
const zengy = @import("zengy");
const draw_2d = @import("draw_2d");

const window_sdl3 = zengy.platform.sdl3.window;
const graphics = zengy.renderer.gpu;
const wgpu = zengy.renderer.wgpu;

extern fn getenv(name: [*:0]const u8) ?[*:0]const u8;

/// RGBA color accepted by the draw-command list.
pub const Color = graphics.Color;

/// Live window, input, and draw list for one visual example.
pub const Canvas = struct {
    app: *engine.App,
    gfx: *graphics.GraphicsDeviceService,
    target: graphics.RenderTargetHandle,
    input: *zengy.platform.window.InputService,
    commands: std.ArrayList(graphics.DrawCommand) = .empty,
    allocator: std.mem.Allocator,
    /// Window size in logical pixels, matching draw commands and the mouse.
    width: f32,
    height: f32,
    pixel_w: u32,
    pixel_h: u32,
    frames: u32 = 0,
    frame_limit: ?u32 = null,

    /// Registers the desktop providers. Call before `initialize`.
    pub fn prepare(app: *engine.App, title: []const u8) !void {
        try app.registerModule(window_sdl3.module());
        try app.registerModule(wgpu.module());
        try app.registerModule(draw_2d.module());
        try app.resources.insert(window_sdl3.WindowConfig, .{
            .title = title,
            .width = 1100,
            .height = 720,
            .resizable = true,
            .metal_view = true,
        });
    }

    /// Creates the surface after `initialize`.
    pub fn attach(app: *engine.App) !Canvas {
        const entry = try app.services.getService("engine.graphics.device", 1);
        const gfx: *graphics.GraphicsDeviceService = @ptrCast(@alignCast(@constCast(entry.api_ptr)));
        const input_entry = try app.services.getService("engine.input", 1);
        const input: *zengy.platform.window.InputService = @ptrCast(@alignCast(@constCast(input_entry.api_ptr)));
        const size = logicalSize(app);
        return .{
            .app = app,
            .gfx = gfx,
            .target = try gfx.createSurface(1, size.pixel_w, size.pixel_h),
            .input = input,
            .allocator = app.allocator,
            .width = size.width,
            .height = size.height,
            .pixel_w = size.pixel_w,
            .pixel_h = size.pixel_h,
            .frame_limit = readFrameLimit(),
        };
    }

    /// Releases the draw list. The graphics device owns the surface until the app shuts down.
    pub fn deinit(self: *Canvas) void {
        self.commands.deinit(self.allocator);
    }

    /// Starts a frame with a solid clear color.
    pub fn begin(self: *Canvas, color: Color) !void {
        self.syncSize();
        self.commands.clearRetainingCapacity();
        try self.commands.append(self.allocator, .{ .clear = color });
    }

    /// Keeps logical size and the surface in step with the current window.
    fn syncSize(self: *Canvas) void {
        const size = logicalSize(self.app);
        if (size.pixel_w != self.pixel_w or size.pixel_h != self.pixel_h) {
            _ = self.gfx.resizeSurface(self.target, size.pixel_w, size.pixel_h);
            self.pixel_w = size.pixel_w;
            self.pixel_h = size.pixel_h;
        }
        self.width = size.width;
        self.height = size.height;
    }

    /// Queues a filled rectangle in window pixels.
    pub fn rect(self: *Canvas, x: f32, y: f32, width: f32, height: f32, color: Color) !void {
        try self.commands.append(self.allocator, .{ .rect = .{
            .x = x,
            .y = y,
            .width = width,
            .height = height,
            .color = color,
        } });
    }

    /// Queues a filled circle approximated by a rounded rectangle.
    pub fn circle(self: *Canvas, x: f32, y: f32, radius: f32, color: Color) !void {
        const size = radius * 2;
        try self.commands.append(self.allocator, .{ .rounded_rect = .{
            .x = x - radius,
            .y = y - radius,
            .width = size,
            .height = size,
            .color = color,
            .corner_radii = .{ radius, radius, radius, radius },
        } });
    }

    /// Queues text. `content` must stay alive until `present`.
    pub fn text(self: *Canvas, x: f32, y: f32, content: []const u8, color: Color) !void {
        try self.commands.append(self.allocator, .{ .text = .{
            .x = x,
            .y = y,
            .content = content,
            .color = color,
            .scale = 2,
        } });
    }

    /// Submits the frame and closes the window when a smoke-test frame limit is set.
    pub fn present(self: *Canvas) !void {
        try self.gfx.beginFrame(self.target);
        try self.gfx.submitDrawCommands(self.target, self.commands.items);
        _ = try self.gfx.present(self.target);
        self.frames += 1;
        if (self.frame_limit) |limit| {
            if (self.frames >= limit) window_sdl3.requestClose(self.app);
        }
    }
};

/// Runs the window loop until Escape or the close button.
pub fn run(app: *engine.App) !void {
    try window_sdl3.runVisualLoop(app);
}

fn readFrameLimit() ?u32 {
    const raw = getenv("ZENGY_EXAMPLE_FRAMES") orelse return null;
    return std.fmt.parseInt(u32, std.mem.span(raw), 10) catch null;
}

/// Physical pixels drive the surface. Draw commands and the pointer use logical pixels.
fn logicalSize(app: *engine.App) struct { width: f32, height: f32, pixel_w: u32, pixel_h: u32 } {
    const px = window_sdl3.pixelSize(app);
    const pixel_w: u32 = if (px) |size| size.width else 1100;
    const pixel_h: u32 = if (px) |size| size.height else 720;
    const dpi: f32 = if (px) |size| (if (size.dpi_scale > 0) size.dpi_scale else 1) else 1;
    return .{
        .width = @as(f32, @floatFromInt(pixel_w)) / dpi,
        .height = @as(f32, @floatFromInt(pixel_h)) / dpi,
        .pixel_w = pixel_w,
        .pixel_h = pixel_h,
    };
}

/// Builds an opaque color.
pub fn rgb(r: f32, g: f32, b: f32) Color {
    return .{ .r = r, .g = g, .b = b, .a = 1 };
}

/// Builds a color with alpha.
pub fn rgba(r: f32, g: f32, b: f32, a: f32) Color {
    return .{ .r = r, .g = g, .b = b, .a = a };
}

//! Runs shaders/black-phosphor-pulse.glsl through the custom shader pipeline
//! and compares the software renderer's port of it with the result.

const std = @import("std");
const testing = std.testing;
const objc = @import("objc");
const shadertoy = @import("../shadertoy.zig");
const crt = @import("../software/crt.zig");
const mtl = @import("api.zig");
const shaders = @import("shaders.zig");
const Buffer = @import("buffer.zig").Buffer;
const Device = @import("Device.zig");
const RenderPass = @import("RenderPass.zig");
const Sampler = @import("Sampler.zig");
const Texture = @import("Texture.zig");

fn renderShader(
    alloc: std.mem.Allocator,
    device: *const Device,
    source: []const u32,
    width: usize,
    height: usize,
    params: crt.Params,
    time_s: f32,
    runtime: ?[:0]const u8,
) ![]u32 {
    const format: mtl.MTLPixelFormat = if (params.linear) .rgba8unorm_srgb else .rgba8unorm;
    const storage: mtl.MTLResourceOptions = .{ .storage_mode = .shared };
    const options: Texture.Options = .{
        .device = device.device,
        .pixel_format = format,
        .resource_options = storage,
        .usage = .{ .shader_read = true, .render_target = true },
    };
    const input: Texture = try .init(options, width, height, std.mem.sliceAsBytes(source));
    defer input.deinit();
    const output: Texture = try .init(options, width, height, null);
    defer output.deinit();
    const sampler: Sampler = try .init(.{
        .device = device.device,
        .min_filter = .linear,
        .mag_filter = .linear,
        .s_address_mode = .clamp_to_edge,
        .t_address_mode = .clamp_to_edge,
    });
    defer sampler.deinit();

    var uniforms = std.mem.zeroes(shadertoy.Uniforms);
    uniforms.resolution = .{ @floatFromInt(width), @floatFromInt(height), 1 };
    uniforms.time = time_s;
    for (0..3) |i| {
        uniforms.background_color[i] = @as(f32, @floatFromInt(params.background[i])) / 255;
        uniforms.selection_background_color[i] = @as(f32, @floatFromInt(params.selection[i])) / 255;
    }
    const uniform_buffer: Buffer(shadertoy.Uniforms) = try .initFill(
        .{ .device = device.device, .resource_options = storage },
        &.{uniforms},
    );
    defer uniform_buffer.deinit();

    const library = try shaders.initLibrary(device.device);
    defer library.release();
    const sources: []const [:0]const u8 = if (runtime == null)
        try shadertoy.loadFromFiles(alloc, .{}, .embedded, .msl)
    else
        &.{};
    defer {
        for (sources) |msl| alloc.free(msl);
        alloc.free(sources);
    }
    const pipeline = try shaders.initPostPipeline(device.device, library, runtime orelse sources[0], format);
    defer pipeline.deinit();

    const queue = device.device.msgSend(objc.Object, objc.sel("newCommandQueue"), .{});
    defer queue.release();
    const commands = queue.msgSend(objc.Object, objc.sel("commandBuffer"), .{});
    const pass: RenderPass = .begin(.{
        .command_buffer = commands,
        .attachments = &.{.{ .target = .{ .texture = output }, .clear_color = .{ 0, 0, 0, 0 } }},
    });
    pass.step(.{
        .pipeline = pipeline,
        .uniforms = uniform_buffer.buffer,
        .textures = &.{input},
        .samplers = &.{sampler},
        .draw = .{ .type = .triangle, .vertex_count = 3 },
    });
    pass.complete();
    commands.msgSend(void, objc.sel("commit"), .{});
    commands.msgSend(void, objc.sel("waitUntilCompleted"), .{});

    const pixels = try alloc.alloc(u32, width * height);
    errdefer alloc.free(pixels);
    output.texture.msgSend(void, objc.sel("getBytes:bytesPerRow:fromRegion:mipmapLevel:"), .{
        @as(*anyopaque, @ptrCast(pixels.ptr)),
        @as(c_ulong, width * 4),
        mtl.MTLRegion{
            .origin = .{ .x = 0, .y = 0, .z = 0 },
            .size = .{ .width = @intCast(width), .height = @intCast(height), .depth = 1 },
        },
        @as(c_ulong, 0),
    });
    return pixels;
}

pub fn compareMetal(runtime: [:0]const u8) !void {
    const pool = objc.AutoreleasePool.init();
    defer pool.deinit();
    var debug: std.heap.DebugAllocator(.{}) = .{};
    defer if (debug.deinit() == .leak) @panic("Metal comparison leaked memory");
    const alloc = debug.allocator();
    const device = try Device.init(alloc, .{});
    defer device.deinit(alloc);
    for (crt.test_sizes) |size| {
        const width, const height = size;
        const scene = try crt.testScene(alloc, width, height);
        defer alloc.free(scene);
        for ([_]bool{ false, true }) |linear| for ([_]f32{ 0, 1.3, 2.9 }) |time| {
            const params: crt.Params = .{
                .linear = linear,
                .background = crt.test_background,
                .selection = crt.test_selection,
            };
            const baked = try renderShader(alloc, device, scene, width, height, params, time, null);
            defer alloc.free(baked);
            const translated = try renderShader(alloc, device, scene, width, height, params, time, runtime);
            defer alloc.free(translated);
            for (std.mem.sliceAsBytes(baked), std.mem.sliceAsBytes(translated)) |a, b| {
                if (@max(a, b) - @min(a, b) > 1) {
                    std.debug.print("size={any} linear={} time={d} baked={d} runtime={d}\n", .{ size, linear, time, a, b });
                    return error.MetalShaderMismatch;
                }
            }
        };
    }
}

test "software CRT matches the shader" {
    const alloc = testing.allocator;
    const device = Device.init(alloc, .{}) catch |err| switch (err) {
        error.NoMetalDevice => return error.SkipZigTest,
        else => return err,
    };
    defer device.deinit(alloc);
    if (device.default_storage_mode != .shared) return error.SkipZigTest;

    for (crt.test_sizes) |size| for ([_]bool{ false, true }) |linear| {
        const width, const height = size;
        const scene = try crt.testScene(alloc, width, height);
        defer alloc.free(scene);
        for ([_]f32{ 0, 1.3, 2.9 }) |time_s| {
            const params: crt.Params = .{
                .linear = linear,
                .background = crt.test_background,
                .selection = crt.test_selection,
            };
            const expected = try renderShader(alloc, device, scene, width, height, params, time_s, null);
            defer alloc.free(expected);
            var effect: crt.Crt = .init(alloc);
            defer effect.deinit();
            _ = try effect.update(scene, width, height, .full, params, time_s);
            try testing.expect(effect.animates());

            var worst: u8 = 0;
            var total: usize = 0;
            var over: usize = 0;
            for (std.mem.sliceAsBytes(expected), std.mem.sliceAsBytes(effect.pixels)) |e, a| {
                const difference = @max(e, a) - @min(e, a);
                worst = @max(worst, difference);
                total += difference;
                if (difference > 1) over += 1;
            }
            const samples = scene.len * 4;
            errdefer std.debug.print("size={any} linear={} time={d} worst={d} total={d} over={d}\n", .{
                size, linear, time_s, worst, total, over,
            });
            // Rounding can put a pixel on the other side of the pulse threshold.
            try testing.expect(worst <= 6);
            try testing.expect(over * 10_000 < samples);
            try testing.expect(total * 5 < samples);
        }
    };
}

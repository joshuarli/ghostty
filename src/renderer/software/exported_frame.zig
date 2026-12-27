//! A finished frame in memory, for hosts that present frames themselves.

const std = @import("std");
const Allocator = std.mem.Allocator;
const DamageRect = @import("Damage.zig").Rect;

pub const ExportedFrame = union(enum) {
    dmabuf: DummyDmabuf,
    memory: Memory,

    /// A backend that uses this type never produces GPU buffers. Keep the variant so
    /// apprt presentation code remains shared; it is never selected.
    pub const DummyDmabuf = struct {
        pub fn deinit(self: DummyDmabuf) void {
            _ = self;
        }
    };

    /// RGBA8, premultiplied, sRGB encoded, top-down rows, tightly packed.
    pub const Memory = struct {
        width: u32,
        height: u32,
        pixels: []u8,
        alloc: Allocator,
        revision: u64,
        /// Null means the whole frame changed. Relative to `revision - 1`.
        damage: ?[]DamageRect,

        pub fn deinit(self: Memory) void {
            self.alloc.free(self.pixels);
            if (self.damage) |rects| self.alloc.free(rects);
        }
    };

    pub fn deinit(self: ExportedFrame) void {
        switch (self) {
            .dmabuf => |v| v.deinit(),
            .memory => |v| v.deinit(),
        }
    }
};

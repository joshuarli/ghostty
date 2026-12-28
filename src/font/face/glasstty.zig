const std = @import("std");
const assert = @import("../../quirks.zig").inlineAssert;
const Allocator = std.mem.Allocator;
const font = @import("../main.zig");
const Glyph = font.Glyph;
const glasstty = @import("../glasstty.zig");
const data = glasstty.data;
const Outline = glasstty.Outline;
const F26Dot6 = @import("../opentype.zig").sfnt.F26Dot6;

/// The embedded font at one size and style.
pub const Face = struct {
    synthetic: packed struct {
        italic: bool = false,
        bold: bool = false,
    } = .{},

    /// The current size this font is set to.
    size: font.face.DesiredSize,

    /// The font is part of the program, so `source` can only be that font.
    pub fn init(
        lib: font.Library,
        source: [:0]const u8,
        opts: font.face.Options,
    ) error{UnsupportedFont}!Face {
        _ = lib;
        if (!std.mem.eql(u8, source, font.embedded.glasstty_soft)) return error.UnsupportedFont;
        return .{ .size = opts.size };
    }

    pub fn deinit(self: *Face) void {
        self.* = undefined;
    }

    pub fn name(self: *const Face, buf: []u8) Allocator.Error![]const u8 {
        _ = self;
        _ = buf;
        return "Glass TTY Soft";
    }

    /// Return a new face that is the same as this but also has synthetic
    /// bold applied.
    pub fn syntheticBold(self: *const Face, opts: font.face.Options) !Face {
        var f: Face = .{ .size = opts.size, .synthetic = self.synthetic };
        f.synthetic.bold = true;
        return f;
    }

    /// Return a new face that is the same as this but has a transformation
    /// matrix applied to italicize it.
    pub fn syntheticItalic(self: *const Face, opts: font.face.Options) !Face {
        var f: Face = .{ .size = opts.size, .synthetic = self.synthetic };
        f.synthetic.italic = true;
        return f;
    }

    /// Resize the font in-place. If this succeeds, the caller is responsible
    /// for clearing any glyph caches, font atlas data, etc.
    pub fn setSize(self: *Face, opts: font.face.Options) !void {
        self.size = opts.size;
    }

    /// The size in 26.6 pixels per em.
    fn pixelSize(self: Face, dpi: u16) i32 {
        const points: i32 = @max(64, @as(i32, @round(self.size.points * 64)));
        return @divTrunc(points * dpi + 36, 72);
    }

    pub fn scale(self: Face) Outline.Scale {
        return .{
            .x = glasstty.fixed.divFix(self.pixelSize(self.size.xdpi), data.units_per_em),
            .y = glasstty.fixed.divFix(self.pixelSize(self.size.ydpi), data.units_per_em),
        };
    }

    /// Returns the glyph index for the given Unicode code point. If this
    /// face doesn't support this glyph, null is returned.
    pub fn glyphIndex(self: Face, cp: u32) ?u32 {
        _ = self;
        return data.glyphIndex(cp) orelse null;
    }

    /// Returns true if this font is colored. This can be used by callers to
    /// determine what kind of atlas to pass in.
    pub fn hasColor(self: Face) bool {
        _ = self;
        return false;
    }

    /// Returns true if the given glyph ID is colorized.
    pub fn isColorGlyph(self: *const Face, glyph_id: u32) bool {
        _ = self;
        _ = glyph_id;
        return false;
    }

    fn boundingRect(outline: *const Outline) Glyph.Size {
        const box = outline.boundingBox();
        return .{
            .x = f26dot6ToF64(box.x_min),
            .y = f26dot6ToF64(box.y_min),
            .width = f26dot6ToF64(box.x_max - box.x_min),
            .height = f26dot6ToF64(box.y_max - box.y_min),
        };
    }

    fn hintedRect(cp: usize, face_scale: Outline.Scale) Glyph.Size {
        const outline = glasstty.hint.load(data.glyphIndex(@intCast(cp)).?, face_scale);
        return boundingRect(&outline);
    }

    /// Render a glyph using the glyph index. The rendered glyph is stored in the
    /// given texture atlas.
    pub fn renderGlyph(
        self: Face,
        alloc: Allocator,
        atlas: *font.Atlas,
        glyph_index: u32,
        opts: Glyph.RenderOptions,
    ) !Glyph {
        if (atlas.format != .grayscale) return error.WrongAtlas;

        const metrics = opts.grid_metrics;
        const constraint = opts.constraint;
        const face_scale = self.scale();

        // A constraint moves or resizes the glyph, which undoes hinting.
        var outline: Outline = if (constraint.doesAnything())
            .loadScaled(@intCast(glyph_index), face_scale)
        else
            glasstty.hint.load(@intCast(glyph_index), face_scale);

        // For synthetic bold, we embolden the glyph.
        if (self.synthetic.bold) {
            // We need to scale the embolden amount based on the font size.
            // This is a heuristic I found worked well across a variety of
            // founts: 1 pixel per 64 units of height.
            const height = data.ascender - data.descender + data.line_gap;
            const font_height: f64 = @floatFromInt(
                glasstty.fixed.pixRound(glasstty.fixed.mulFix(height, face_scale.y)),
            );
            const ratio: f64 = 64.0 / 2048.0;
            outline.embolden(@ceil(font_height * ratio));
        }

        // We get a rect that represents the position
        // and size of the glyph before constraints.
        const rect = boundingRect(&outline);

        // If our glyph is smaller than a quarter pixel in either axis
        // then it has no outlines or they're too small to render.
        //
        // In this case we just return 0-sized glyph struct.
        if (rect.width < 0.25 or rect.height < 0.25) return .{
            .width = 0,
            .height = 0,
            .offset_x = 0,
            .offset_y = 0,
            .atlas_x = 0,
            .atlas_y = 0,
        };

        // We need to add the baseline position before passing to the constrain
        // function since it operates on cell-relative positions, not baseline.
        const cell_width: f64 = @floatFromInt(metrics.cell_width);
        const cell_baseline: f64 = @floatFromInt(metrics.cell_baseline);
        const glyph_size = constraint.constrain(
            .{
                .width = rect.width,
                .height = rect.height,
                .x = rect.x,
                .y = rect.y + cell_baseline,
            },
            metrics,
            opts.constraint_width,
        );

        // We center all glyphs within the pixel-rounded and adjusted
        // cell width if it's larger than the face width, so that they
        // aren't weirdly off to the left.
        //
        // We don't do this if the glyph has a stretch constraint,
        // since in that case the position was already calculated with the
        // new cell width in mind.
        var x = glyph_size.x;
        if ((constraint.size != .stretch) and (metrics.face_width < cell_width)) {
            // We add half the difference to re-center. This is a whole number
            // of pixels, because a part of a pixel would undo the hinting.
            x += @round((cell_width - metrics.face_width) / 2);
        }

        const scale_x = glyph_size.width / rect.width;
        const scale_y = glyph_size.height / rect.height;
        // We skew by 12 degrees to synthesize italics.
        const skew: f64 = if (self.synthetic.italic) @tan(std.math.degreesToRadians(12)) else 0.0;
        for (outline.slice()) |*p| {
            var px = f26dot6ToF64(p.x);
            var py = f26dot6ToF64(p.y);

            // Subtract original bearings
            px -= rect.x;
            py -= rect.y;

            // Scale
            px *= scale_x;
            py *= scale_y;

            // Add new bearings
            px += x;
            py += glyph_size.y - cell_baseline;

            // Skew
            px += py * skew;

            p.x = @bitCast(F26Dot6.from(px));
            p.y = @bitCast(F26Dot6.from(py));
        }

        var bitmap = try glasstty.raster.render(alloc, &outline);
        defer bitmap.deinit(alloc);
        assert(bitmap.width > 0 and bitmap.height > 0);

        const region = try atlas.reserve(alloc, bitmap.width, bitmap.height);
        atlas.set(region, bitmap.data);

        return .{
            .width = bitmap.width,
            .height = bitmap.height,
            .offset_x = bitmap.left,
            // The distance from the bottom of the cell to the top of the glyph.
            .offset_y = bitmap.top + @as(i32, @intCast(metrics.cell_baseline)),
            .atlas_x = region.x,
            .atlas_y = region.y,
        };
    }

    fn f26dot6ToF64(v: i32) f64 {
        return @as(F26Dot6, @bitCast(v)).to(f64);
    }

    /// Get the `FaceMetrics` for this face.
    pub fn getMetrics(self: *const Face) font.Metrics.FaceMetrics {
        // The measured widths and heights are those of the hinted glyphs, and
        // the others are for a whole number of pixels per em.
        const px_per_em: f64 = @floatFromInt((self.pixelSize(self.size.ydpi) + 32) >> 6);
        const px_per_unit = px_per_em / data.units_per_em;

        const face_scale = self.scale();
        var cell_width: f64 = 0;
        var top: f64 = 0;
        var bottom: f64 = 0;
        for (' '..127) |c| {
            const units = data.advance(data.glyphIndex(@intCast(c)).?);
            const advance = glasstty.fixed.mulFix(units, face_scale.x);
            cell_width = @max(cell_width, f26dot6ToF64(glasstty.fixed.pixRound(advance)));
            const rect = hintedRect(c, face_scale);
            top = @max(top, rect.y + rect.height);
            bottom = @min(bottom, rect.y);
        }

        return .{
            .px_per_em = px_per_em,
            .cell_width = cell_width,
            .ascent = data.ascender * px_per_unit,
            .descent = data.descender * px_per_unit,
            .line_gap = data.line_gap * px_per_unit,
            .underline_position = data.underline_position * px_per_unit,
            .underline_thickness = data.underline_thickness * px_per_unit,
            .strikethrough_position = data.strikethrough_position * px_per_unit,
            .strikethrough_thickness = data.strikethrough_thickness * px_per_unit,
            // The font does not specify these.
            .cap_height = hintedRect('H', face_scale).height,
            .ex_height = hintedRect('x', face_scale).height,
            .ascii_height = if (top > bottom) top - bottom else null,
            .ic_width = null,
        };
    }
};

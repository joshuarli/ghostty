//! Draws the embedded personal font, GlassTTY-Soft, without a font library.
//!
//! Everything here is for that one font: quadratic TrueType outlines, a fixed
//! advance width, no layout tables and one weight. Other fonts are out of
//! scope and are not accepted.
//!
//! The rasterizer, the "light" autohinter, the emboldening and the fixed-point
//! rounding are ported from FreeType 2.13.2 (src/smooth/ftgrays.c,
//! src/autofit/aflatin.c, src/autofit/afcjk.c, src/autofit/afhints.c,
//! src/base/ftoutln.c, src/base/fttrigon.c and src/base/ftcalc.c). What the
//! autohinter measures in a font is constant for this one and is written out
//! in hint.zig. marks.zig is ported from HarfBuzz 11.0.0
//! (src/hb-ot-shape-normalize.cc and src/hb-ot-shape-fallback.cc). The
//! licenses are in LICENSES/FreeType-FTL.txt and LICENSES/HarfBuzz-MIT.txt.
//!
//! The results are identical to those libraries. They were compared for all
//! 515 glyphs at 1254 sizes, hinted and not, bold, italic and plain, before
//! the libraries were removed. personal_font_test.zig keeps digests of the
//! bitmaps, so a change to the font or to this code shows up there.

pub const data = @import("glasstty/data.zig");
pub const fixed = @import("glasstty/fixed.zig");
pub const hint = @import("glasstty/hint.zig");
pub const marks = @import("glasstty/marks.zig");
pub const raster = @import("glasstty/raster.zig");
pub const Outline = @import("glasstty/Outline.zig");

test {
    @import("std").testing.refAllDecls(@This());
}

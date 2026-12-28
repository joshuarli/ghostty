#include <freetype/config/ftoption.h>

/* Only compressed font files need these. The font is embedded and is not one. */
#undef FT_CONFIG_OPTION_USE_LZW
#undef FT_CONFIG_OPTION_USE_ZLIB

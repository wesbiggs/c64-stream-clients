// The colors in which the C64's 16 color numbers are shown, as 0xRRGGBB. The first palette is the default.
// The same as in ios/C64Link/Sources/C64Link/Picture.swift.
#include <stdint.h>

enum { PALETTES = 3 };

static const struct { const char *name; uint32_t color[16]; } palettes[PALETTES] = {
    // The C64 Ultimate's own default
    {"ultimate", {0x000000, 0xF7F7F7, 0x8D2F34, 0x6AD4CD, 0x9835A4, 0x4CB442, 0x2C29B1, 0xEFEF5D,
                  0x984E20, 0x5B3800, 0xD1676D, 0x4A4A4A, 0x7B7B7B, 0x9FEF93, 0x6D6AEF, 0xB2B2B2}},
    // colodore.vpl and pepto-pal.vpl of VICE: https://sourceforge.net/p/vice-emu/code/HEAD/tree/trunk/vice/data/C64/
    {"colodore", {0x000000, 0xFFFFFF, 0x96282E, 0x5BD6CE, 0x9F2DAD, 0x41B936, 0x2724C4, 0xEFF347,
                  0x9F4815, 0x5E3500, 0xDA5F66, 0x474747, 0x787878, 0x91FF84, 0x6864FF, 0xAEAEAE}},
    {"pepto", {0x000000, 0xFFFFFF, 0x68372B, 0x70A4B2, 0x6F3D86, 0x588D43, 0x352879, 0xB8C76F,
               0x6F4F25, 0x433900, 0x9A6759, 0x444444, 0x6C6C6C, 0x9AD284, 0x6C5EB5, 0x959595}},
};

// The C128's 80-column chip has 16 colors of its own, on the pins of an RGBI monitor
__attribute__((unused)) static const uint32_t rgbi[16] = {
    0x000000, 0x555555, 0x0000AA, 0x5555FF, 0x00AA00, 0x55FF55, 0x00AAAA, 0x55FFFF,
    0xAA0000, 0xFF5555, 0xAA00AA, 0xFF55FF, 0xAA5500, 0xFFFF55, 0xAAAAAA, 0xFFFFFF};

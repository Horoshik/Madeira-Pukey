/* SPDX-License-Identifier: LGPL-2.1-or-later
 * Guest layout for the Win64 Shipping build of PUKEY GODDESS SHOT TRICK.
 * Used only on the private mapped image, before Wine protects its sections.
 */
#ifndef MADEIRA_PUKEY_BINNED3_H
#define MADEIRA_PUKEY_BINNED3_H

#define PUKEY_LAYOUT_START 0x11ad000u
#define PUKEY_LAYOUT_BYTES 0x6000u
#define PUKEY_CLASS_COUNT 48u

/* The allocator derives its slot shift with floor(log2(limit)). Keep the
 * constructor, metadata sizing, address lookup, free and realloc paths in
 * agreement. These are the twelve limit operands in the verified region.
 * The unrelated INT_MAX at 0x11b2ab0 must stay unchanged. */
static const unsigned int pukey_limit_rvas[] = {
    0x11ad39c, 0x11ad4f5, 0x11ad783, 0x11ad8e1,
    0x11affc4, 0x11b0051, 0x11b02ad, 0x11b06ff,
    0x11b1967, 0x11b20ed, 0x11b2150, 0x11b2553
};

static const unsigned char pukey_layout_sha256[32] = {
    0x9b,0x38,0x78,0xcf,0x5f,0x5e,0xf1,0x75,0x39,0x1a,0x5b,0xee,0x84,0x58,0xa5,0xc6,
    0x7b,0xe3,0x76,0x1c,0xf2,0xa9,0x0c,0x78,0x8e,0x09,0x59,0x02,0x31,0x6e,0xf6,0x50
};

static int pukey_compact_layout( unsigned char *region, size_t length,
                                 const unsigned char digest[32], unsigned int mb )
{
    size_t i;
    const size_t count = sizeof(pukey_limit_rvas) / sizeof(pukey_limit_rvas[0]);
    if ((mb != 32 && mb != 16) || length != PUKEY_LAYOUT_BYTES ||
        memcmp( digest, pukey_layout_sha256, 32 )) return 0;

    /* Validate the entire set before changing even one byte. */
    for (i = 0; i < count; ++i)
    {
        size_t off = pukey_limit_rvas[i] - PUKEY_LAYOUT_START;
        if (off > length - 4 || memcmp( region + off, "\xff\xff\xff\x7f", 4 )) return 0;
    }
    /* 0x03ffffff -> shift 25 (32 MiB), 0x01ffffff -> shift 24 (16 MiB).
     * All 48 slots are backed by a real reservation of the resulting size. */
    for (i = 0; i < count; ++i)
        region[pukey_limit_rvas[i] - PUKEY_LAYOUT_START + 3] = mb == 32 ? 3 : 1;
    return 1;
}
#endif

/* Test with a synthetic region, or with the matched region on stdin locally.
 * No game code is executed, emitted or required by CI. */
#ifdef NDEBUG
#undef NDEBUG
#endif
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "../../build/ntdll-unix/pukey_binned3.h"

static unsigned char source[PUKEY_LAYOUT_BYTES], image[PUKEY_LAYOUT_BYTES];
static const size_t count = sizeof(pukey_limit_rvas) / sizeof(pukey_limit_rvas[0]);

static void expect_reject(size_t length, const unsigned char *hash, unsigned mb)
{
    memcpy(image, source, sizeof image);
    assert(!pukey_compact_layout(image, length, hash, mb));
    assert(!memcmp(image, source, sizeof image));
}

static void verify(unsigned mb)
{
    unsigned i, changes = 0;
    uint32_t stride = mb << 20;
    memcpy(image, source, sizeof image);
    assert(pukey_compact_layout(image, sizeof image, pukey_layout_sha256, mb));
    for (i = 0; i < sizeof image; ++i) changes += image[i] != source[i];
    assert(changes == 12);
    for (i = 0; i < count; ++i)
    {
        uint32_t limit = 0;
        unsigned shift = 0, pool;
        memcpy(&limit, image + (pukey_limit_rvas[i] - PUKEY_LAYOUT_START), sizeof limit);
        assert(limit == stride * 2 - 1);
        while ((limit >>= 1) != 0) ++shift;
        for (pool = 0; pool < PUKEY_CLASS_COUNT; ++pool)
        {
            uint64_t start = (uint64_t)pool << shift;
            assert(start == (uint64_t)pool * stride);
            assert(((start + stride - 1) >> shift) == pool);
        }
    }
    assert(!pukey_compact_layout(image, sizeof image, pukey_layout_sha256, mb));
}

int main(int argc, char **argv)
{
    unsigned char invalid[32] = {0};
    size_t i;
    assert(count == 12 && PUKEY_CLASS_COUNT == 48);
    if (argc == 2 && !strcmp(argv[1], "--region"))
    {
        char hash[65] = {0}, expected[65] = {0};
        for (i = 0; i < 32; ++i) sprintf(expected + 2*i, "%02x", pukey_layout_sha256[i]);
        assert(scanf("%64s", hash) == 1 && !strcmp(hash, expected));
        for (i = 0; i < sizeof source; ++i) {
            unsigned value;
            assert(scanf("%2x", &value) == 1);
            source[i] = (unsigned char)value;
        }
    }
    else
    {
        for (i = 0; i < count; ++i)
            memcpy(source + (pukey_limit_rvas[i] - PUKEY_LAYOUT_START), "\xff\xff\xff\x7f", 4);
    }
    expect_reject(sizeof image, invalid, 32);
    expect_reject(sizeof image - 1, pukey_layout_sha256, 32);
    expect_reject(sizeof image, pukey_layout_sha256, 0);
    expect_reject(sizeof image, pukey_layout_sha256, 31);
    for (i = 0; i < count; ++i)
    {
        size_t off = pukey_limit_rvas[i] - PUKEY_LAYOUT_START;
        source[off] ^= 1;
        expect_reject(sizeof image, pukey_layout_sha256, 32);
        source[off] ^= 1;
    }
    verify(32);
    verify(16);
    puts("PASS: 48 Binned3 pools, 1536/768 MiB, all slot boundaries, mismatches leave every byte intact");
    return 0;
}

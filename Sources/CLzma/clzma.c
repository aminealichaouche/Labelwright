// Thin wrapper over the public-domain LZMA SDK (Igor Pavlov), configured the
// way the Supvan firmware needs it. See include/clzma.h.

#include "Precomp.h"

#include <stdlib.h>
#include <string.h>

#include "LzmaEnc.h"
#include "LzmaDec.h"
#include "include/clzma.h"

static void *SzAlloc(ISzAllocPtr p, size_t size) { (void)p; return malloc(size); }
static void SzFree(ISzAllocPtr p, void *address) { (void)p; free(address); }
static const ISzAlloc g_Alloc = { SzAlloc, SzFree };

#define DICT_SIZE 8192u

size_t clzma_bound(size_t src_len) {
    // LZMA can expand incompressible data slightly; this is generous.
    return CLZMA_HEADER_LEN + src_len + src_len / 3 + 128;
}

size_t clzma_compress(const uint8_t *src, size_t src_len,
                      uint8_t *dst, size_t dst_cap) {
    if (dst_cap < CLZMA_HEADER_LEN) return 0;

    CLzmaEncProps props;
    LzmaEncProps_Init(&props);
    props.level = 6;
    props.dictSize = DICT_SIZE;
    props.lc = 3;
    props.lp = 0;
    props.pb = 2;
    props.fb = 128;          // nice length
    props.numThreads = 1;
    props.writeEndMark = 0;  // load-bearing: firmware rejects the marker

    Byte encProps[LZMA_PROPS_SIZE];
    SizeT encPropsSize = LZMA_PROPS_SIZE;
    SizeT destLen = dst_cap - CLZMA_HEADER_LEN;

    SRes res = LzmaEncode(dst + CLZMA_HEADER_LEN, &destLen, src, src_len,
                          &props, encProps, &encPropsSize,
                          0 /* writeEndMark */, NULL, &g_Alloc, &g_Alloc);
    if (res != SZ_OK || encPropsSize != LZMA_PROPS_SIZE) return 0;

    // Header: props byte + dict size (as the encoder reports them), then the
    // exact uncompressed length as u64 LE.
    memcpy(dst, encProps, LZMA_PROPS_SIZE);
    uint64_t n = (uint64_t)src_len;
    for (int i = 0; i < 8; i++) dst[LZMA_PROPS_SIZE + i] = (uint8_t)(n >> (8 * i));
    return CLZMA_HEADER_LEN + destLen;
}

size_t clzma_decompress(const uint8_t *src, size_t src_len,
                        uint8_t *dst, size_t dst_cap) {
    if (src_len < CLZMA_HEADER_LEN) return 0;
    uint64_t n = 0;
    for (int i = 0; i < 8; i++) n |= (uint64_t)src[LZMA_PROPS_SIZE + i] << (8 * i);
    if (n > dst_cap) return 0;

    SizeT destLen = (SizeT)n;
    SizeT srcLen = src_len - CLZMA_HEADER_LEN;
    ELzmaStatus status;
    SRes res = LzmaDecode(dst, &destLen, src + CLZMA_HEADER_LEN, &srcLen,
                          src, LZMA_PROPS_SIZE, LZMA_FINISH_ANY, &status, &g_Alloc);
    if (res != SZ_OK || destLen != (SizeT)n) return 0;
    return destLen;
}

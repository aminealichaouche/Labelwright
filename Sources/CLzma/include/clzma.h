#ifndef CLZMA_H
#define CLZMA_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Size of the LZMA "alone" header this wrapper writes:
/// props byte, dictionary size (u32 LE), uncompressed size (u64 LE).
#define CLZMA_HEADER_LEN 13

/// Compress `src` into an LZMA1 "alone" stream the Supvan firmware accepts:
/// a 13-byte header with the exact uncompressed size, followed by a payload
/// with NO end-of-payload marker (the firmware drops the tail of a block when
/// one is present). Parameters match the vendor encoders: lc=3 lp=0 pb=2,
/// dictionary 8192, level 6, nice length 128.
///
/// Returns the number of bytes written to `dst`, or 0 on failure (including
/// `dst_cap` being too small).
size_t clzma_compress(const uint8_t *src, size_t src_len,
                      uint8_t *dst, size_t dst_cap);

/// Decompress a stream produced by `clzma_compress` (header + raw payload,
/// no end marker). Used by the test suite to round-trip. Returns bytes
/// written, or 0 on failure.
size_t clzma_decompress(const uint8_t *src, size_t src_len,
                        uint8_t *dst, size_t dst_cap);

/// Worst-case output size for `clzma_compress`.
size_t clzma_bound(size_t src_len);

#ifdef __cplusplus
}
#endif

#endif

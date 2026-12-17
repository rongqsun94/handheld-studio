#ifndef HANDHELD_STUDIO_ZSTD_DECODER_H
#define HANDHELD_STUDIO_ZSTD_DECODER_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

enum {
    HS_ZSTD_MAX_FRAME_SIZE = 64 * 1024 * 1024,
    HS_ZSTD_MAX_COMPRESSED_FRAME_SIZE = 65 * 1024 * 1024,
};

/* Decode one complete dictionary-free Zstandard data frame. The output must
 * match outputSize exactly. Discard output if decoding returns false. */
bool hs_zstd_decompress_frame(const void *input, size_t inputSize,
                              void *output, size_t outputSize);

typedef struct HSZstdStream HSZstdStream;

/* Incremental dictionary-free decoding, with at most a 128 MiB history window. */
HSZstdStream *hs_zstd_create_stream(void);
void hs_zstd_free_stream(HSZstdStream *stream);
bool hs_zstd_reset_stream(HSZstdStream *stream);

/* Returns -1 on failure, 0 at frame end, and 1 while decoding. The counters
 * report the exact number of bytes read and produced by this call. */
int hs_zstd_decode_stream(HSZstdStream *stream, const void *input, size_t inputSize,
                          size_t *inputUsed, void *output, size_t outputSize, size_t *outputUsed);

/* The low 32 bits of XXH64 with seed zero, as used in Zstandard seek tables. */
uint32_t hs_zstd_seek_checksum(const void *bytes, size_t size);

#endif

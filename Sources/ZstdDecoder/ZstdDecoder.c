#include "ZstdDecoder.h"

#pragma GCC visibility push(hidden)
#define ZSTDLIB_VISIBILITY __attribute__((visibility("hidden")))
#define ZSTDERRORLIB_VISIBILITY ZSTDLIB_VISIBILITY
#define ZSTD_STATIC_LINKING_ONLY
#include "Vendor/zstddeclib.inc"
#pragma GCC visibility pop

bool hs_zstd_decompress_frame(const void *input, size_t inputSize,
                              void *output, size_t outputSize) {
    if (!input || inputSize == 0 || inputSize > HS_ZSTD_MAX_COMPRESSED_FRAME_SIZE ||
        (!output && outputSize != 0) || outputSize > HS_ZSTD_MAX_FRAME_SIZE) {
        return false;
    }

    ZSTD_FrameHeader header;
    if (ZSTD_getFrameHeader(&header, input, inputSize) != 0 ||
        header.frameType != ZSTD_frame || header.dictID != 0 ||
        header.windowSize > HS_ZSTD_MAX_FRAME_SIZE ||
        (header.frameContentSize != ZSTD_CONTENTSIZE_UNKNOWN &&
         header.frameContentSize != outputSize)) {
        return false;
    }
    if (ZSTD_findFrameCompressedSize(input, inputSize) != inputSize) {
        return false;
    }

    unsigned char emptyOutput;
    size_t decodedSize = ZSTD_decompress(outputSize ? output : &emptyOutput,
                                         outputSize, input, inputSize);
    return !ZSTD_isError(decodedSize) && decodedSize == outputSize;
}

HSZstdStream *hs_zstd_create_stream(void) {
    ZSTD_DCtx *context = ZSTD_createDCtx();
    if (!context) return NULL;
    if (ZSTD_isError(ZSTD_DCtx_setParameter(context, ZSTD_d_windowLogMax, 27))) {
        ZSTD_freeDCtx(context);
        return NULL;
    }
    return (HSZstdStream *)context;
}

void hs_zstd_free_stream(HSZstdStream *stream) {
    ZSTD_freeDCtx((ZSTD_DCtx *)stream);
}

bool hs_zstd_reset_stream(HSZstdStream *stream) {
    return stream && !ZSTD_isError(ZSTD_DCtx_reset((ZSTD_DCtx *)stream, ZSTD_reset_session_only));
}

int hs_zstd_decode_stream(HSZstdStream *stream, const void *input, size_t inputSize,
                          size_t *inputUsed, void *output, size_t outputSize, size_t *outputUsed) {
    if (!stream || (!input && inputSize) || !inputUsed || !output || !outputSize || !outputUsed)
        return -1;
    const unsigned char empty = 0;
    ZSTD_inBuffer source = { inputSize ? input : &empty, inputSize, 0 };
    ZSTD_outBuffer destination = { output, outputSize, 0 };
    const size_t result = ZSTD_decompressStream((ZSTD_DCtx *)stream, &destination, &source);
    *inputUsed = source.pos;
    *outputUsed = destination.pos;
    return ZSTD_isError(result) ? -1 : (result == 0 ? 0 : 1);
}

uint32_t hs_zstd_seek_checksum(const void *bytes, size_t size) {
    const unsigned char empty = 0;
    return (uint32_t)XXH64(size ? bytes : &empty, size, 0);
}

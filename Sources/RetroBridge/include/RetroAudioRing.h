#ifndef HANDHELD_STUDIO_RETRO_AUDIO_RING_H
#define HANDHELD_STUDIO_RETRO_AUDIO_RING_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RBAudioRing RBAudioRing;

typedef struct {
    size_t publishedFrames;
    size_t overwrittenFrames;
    size_t resetDroppedFrames;
} RBAudioRingWrite;

typedef struct {
    size_t underrunFrames;
    size_t overrunSilenceFrames;
    size_t resetSilenceFrames;
} RBAudioRingRead;

/* Capacity is stereo frames and must be a non-zero power of two. */
RBAudioRing *rb_audio_ring_create(size_t capacity);
/* Destroy only after the producer, reader and any calls to clear have completed. */
void rb_audio_ring_destroy(RBAudioRing *ring);

/* Audio writes and reads each have one caller. Clear may overlap either or both. */
RBAudioRingWrite rb_audio_ring_write(RBAudioRing *ring, const int16_t *interleaved, size_t frames);
RBAudioRingRead rb_audio_ring_read(RBAudioRing *ring, float *left, float *right, size_t frames);
void rb_audio_ring_clear(RBAudioRing *ring);

#ifdef __cplusplus
}
#endif

#endif

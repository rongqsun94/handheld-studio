#ifndef RETRO_AUDIO_H
#define RETRO_AUDIO_H

#include "RetroBridge.h"
#include "vendor/libretro.h"

/* The session's core thread owns this buffer. It is separate from the output ring. */
struct RBAudioBuffer {
    int16_t *samples;
    size_t capacity;
    size_t frames;
};

enum RBAudioAppendResult {
    RB_AUDIO_APPENDED,
    RB_AUDIO_REJECTED,
    RB_AUDIO_OUT_OF_MEMORY,
};

__attribute__((visibility("hidden"))) enum RBAudioAppendResult rb_audio_buffer_append(
    struct RBAudioBuffer *audio, const int16_t *samples, size_t frames);
__attribute__((visibility("hidden"))) void rb_audio_buffer_clear(struct RBAudioBuffer *audio);
__attribute__((visibility("hidden"))) RBAudio rb_audio_buffer_view(const struct RBAudioBuffer *audio, double sampleRate);
__attribute__((visibility("hidden"))) void rb_audio_buffer_destroy(struct RBAudioBuffer *audio);

__attribute__((visibility("hidden"))) size_t RETRO_CALLCONV rb_audio_batch(const int16_t *samples, size_t frames);
__attribute__((visibility("hidden"))) void RETRO_CALLCONV rb_audio_sample(int16_t left, int16_t right);

#endif

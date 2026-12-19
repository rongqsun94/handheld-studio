#include "RetroAudio.h"
#include "RetroSession.h"

#include <stdlib.h>
#include <string.h>

enum {
    RB_AUDIO_CHANNELS = 2,
    RB_AUDIO_INITIAL_FRAMES = 2048,
    RB_AUDIO_MAX_FRAMES = 262144,
};

enum RBAudioAppendResult rb_audio_buffer_append(struct RBAudioBuffer *audio, const int16_t *samples, size_t frames) {
    if (!samples || !frames || frames > RB_AUDIO_MAX_FRAMES - audio->frames) {
        return RB_AUDIO_REJECTED;
    }

    const size_t required = audio->frames + frames;
    if (required > audio->capacity) {
        size_t capacity = audio->capacity ? audio->capacity : RB_AUDIO_INITIAL_FRAMES;
        while (capacity < required) capacity *= 2;

        int16_t *buffer = realloc(audio->samples, capacity * RB_AUDIO_CHANNELS * sizeof(*samples));
        if (!buffer) return RB_AUDIO_OUT_OF_MEMORY;
        audio->samples = buffer;
        audio->capacity = capacity;
    }

    memcpy(audio->samples + audio->frames * RB_AUDIO_CHANNELS, samples, frames * RB_AUDIO_CHANNELS * sizeof(*samples));
    audio->frames = required;
    return RB_AUDIO_APPENDED;
}

void rb_audio_buffer_clear(struct RBAudioBuffer *audio) {
    audio->frames = 0;
}

RBAudio rb_audio_buffer_view(const struct RBAudioBuffer *audio, double sampleRate) {
    return (RBAudio){audio->samples, audio->frames, sampleRate};
}

void rb_audio_buffer_destroy(struct RBAudioBuffer *audio) {
    free(audio->samples);
}

size_t RETRO_CALLCONV rb_audio_batch(const int16_t *samples, size_t frames) {
    RBSession *session = rb_session_calling();
    if (!session || session->failed) return 0;
    const enum RBAudioAppendResult result = rb_audio_buffer_append(&session->audio, samples, frames);
    if (result == RB_AUDIO_OUT_OF_MEMORY) {
        session->failed = true;
        rb_session_set_error(session, "Could not allocate the audio buffer.");
    }
    return result == RB_AUDIO_APPENDED ? frames : 0;
}

void RETRO_CALLCONV rb_audio_sample(int16_t left, int16_t right) {
    const int16_t frame[2] = {left, right};
    rb_audio_batch(frame, 1);
}

RBAudio rb_audio(const RBSession *session) {
    return session ? rb_audio_buffer_view(&session->audio, session->environment.av.timing.sample_rate) : (RBAudio){0};
}

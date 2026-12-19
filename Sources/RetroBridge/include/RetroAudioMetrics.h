#ifndef HANDHELD_STUDIO_RETRO_AUDIO_METRICS_H
#define HANDHELD_STUDIO_RETRO_AUDIO_METRICS_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "RetroAudioRing.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RBAudioMetrics RBAudioMetrics;

typedef struct {
    uint64_t enqueuedFrames;
    uint64_t overwrittenFrames;
    uint64_t producerLockMisses;
    uint64_t producerDroppedFrames;
    uint64_t requestedFrames;
    uint64_t underrunFrames;
    uint64_t renderLockMisses;
    uint64_t contentionSilenceFrames;
    uint64_t overrunSilenceFrames;
    uint64_t resetSilenceFrames;
    uint64_t resetDroppedFrames;
} RBAudioMetricsSnapshot;

RBAudioMetrics *rb_audio_metrics_create(void);
void rb_audio_metrics_destroy(RBAudioMetrics *metrics);
/* Reset between playback sessions, after the producer and renderer have stopped. */
void rb_audio_metrics_reset(RBAudioMetrics *metrics);
RBAudioMetricsSnapshot rb_audio_metrics_snapshot(const RBAudioMetrics *metrics);
/* These updates are lock-free and do not allocate. Metrics may be null. */
void rb_audio_metrics_enqueue(RBAudioMetrics *metrics, RBAudioRingWrite result);
void rb_audio_metrics_render(RBAudioMetrics *metrics, size_t requested, RBAudioRingRead result);

#ifdef __cplusplus
}
#endif

#endif

#include "RetroAudioMetrics.h"

#include <stdatomic.h>
#include <stdlib.h>

_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "Audio metrics require lock-free 64-bit counters");

struct RBAudioMetrics {
    atomic_ullong enqueuedFrames;
    atomic_ullong overwrittenFrames;
    atomic_ullong requestedFrames;
    atomic_ullong underrunFrames;
    atomic_ullong overrunSilenceFrames;
    atomic_ullong resetSilenceFrames;
    atomic_ullong resetDroppedFrames;
};

RBAudioMetrics *rb_audio_metrics_create(void) {
    RBAudioMetrics *metrics = malloc(sizeof(*metrics));
    if (metrics) {
        atomic_init(&metrics->enqueuedFrames, 0);
        atomic_init(&metrics->overwrittenFrames, 0);
        atomic_init(&metrics->requestedFrames, 0);
        atomic_init(&metrics->underrunFrames, 0);
        atomic_init(&metrics->overrunSilenceFrames, 0);
        atomic_init(&metrics->resetSilenceFrames, 0);
        atomic_init(&metrics->resetDroppedFrames, 0);
    }
    return metrics;
}

void rb_audio_metrics_destroy(RBAudioMetrics *metrics) {
    free(metrics);
}

void rb_audio_metrics_reset(RBAudioMetrics *metrics) {
    if (!metrics) return;
    atomic_store_explicit(&metrics->enqueuedFrames, 0, memory_order_relaxed);
    atomic_store_explicit(&metrics->overwrittenFrames, 0, memory_order_relaxed);
    atomic_store_explicit(&metrics->requestedFrames, 0, memory_order_relaxed);
    atomic_store_explicit(&metrics->underrunFrames, 0, memory_order_relaxed);
    atomic_store_explicit(&metrics->overrunSilenceFrames, 0, memory_order_relaxed);
    atomic_store_explicit(&metrics->resetSilenceFrames, 0, memory_order_relaxed);
    atomic_store_explicit(&metrics->resetDroppedFrames, 0, memory_order_relaxed);
}

RBAudioMetricsSnapshot rb_audio_metrics_snapshot(const RBAudioMetrics *metrics) {
    if (!metrics) return (RBAudioMetricsSnapshot){0};
    return (RBAudioMetricsSnapshot){
        .enqueuedFrames = atomic_load_explicit(&metrics->enqueuedFrames, memory_order_relaxed),
        .overwrittenFrames = atomic_load_explicit(&metrics->overwrittenFrames, memory_order_relaxed),
        // Lock-contention fields are retained as zero for report compatibility.
        .requestedFrames = atomic_load_explicit(&metrics->requestedFrames, memory_order_relaxed),
        .underrunFrames = atomic_load_explicit(&metrics->underrunFrames, memory_order_relaxed),
        .overrunSilenceFrames = atomic_load_explicit(&metrics->overrunSilenceFrames, memory_order_relaxed),
        .resetSilenceFrames = atomic_load_explicit(&metrics->resetSilenceFrames, memory_order_relaxed),
        .resetDroppedFrames = atomic_load_explicit(&metrics->resetDroppedFrames, memory_order_relaxed),
    };
}

void rb_audio_metrics_enqueue(RBAudioMetrics *metrics, RBAudioRingWrite result) {
    if (!metrics) return;
    atomic_fetch_add_explicit(&metrics->enqueuedFrames, result.publishedFrames, memory_order_relaxed);
    atomic_fetch_add_explicit(&metrics->overwrittenFrames, result.overwrittenFrames, memory_order_relaxed);
    atomic_fetch_add_explicit(&metrics->resetDroppedFrames, result.resetDroppedFrames, memory_order_relaxed);
}

void rb_audio_metrics_render(RBAudioMetrics *metrics, size_t requested, RBAudioRingRead result) {
    if (!metrics) return;
    atomic_fetch_add_explicit(&metrics->requestedFrames, requested, memory_order_relaxed);
    atomic_fetch_add_explicit(&metrics->underrunFrames, result.underrunFrames, memory_order_relaxed);
    atomic_fetch_add_explicit(&metrics->overrunSilenceFrames, result.overrunSilenceFrames, memory_order_relaxed);
    atomic_fetch_add_explicit(&metrics->resetSilenceFrames, result.resetSilenceFrames, memory_order_relaxed);
}

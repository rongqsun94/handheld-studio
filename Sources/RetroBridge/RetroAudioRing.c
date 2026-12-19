#include "RetroAudioRing.h"

#include <stdatomic.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2 && ATOMIC_INT_LOCK_FREE == 2,
               "Audio ring requires lock-free 32-bit and 64-bit atomics");

struct Slot {
    atomic_ullong sequence;
    atomic_uint samples;
};

struct RBAudioRing {
    size_t capacity;
    atomic_ullong generation;
    atomic_ullong publishedGeneration;
    atomic_ullong firstPublished;
    atomic_ullong endPublished;
    atomic_ullong consumed;
    /* The audio producer alone accesses these cursors. */
    uint64_t writePosition;
    uint64_t writeGeneration;
    uint64_t writeGenerationStart;
    struct Slot slots[];
};

RBAudioRing *rb_audio_ring_create(size_t capacity) {
    if (!capacity || (capacity & (capacity - 1)) || capacity > (SIZE_MAX - sizeof(RBAudioRing)) / sizeof(struct Slot)) {
        return NULL;
    }
    RBAudioRing *ring = malloc(sizeof(*ring) + capacity * sizeof(struct Slot));
    if (!ring) return NULL;
    ring->capacity = capacity;
    ring->writePosition = 0;
    ring->writeGeneration = 0;
    ring->writeGenerationStart = 0;
    atomic_init(&ring->generation, 0);
    atomic_init(&ring->publishedGeneration, 0);
    atomic_init(&ring->firstPublished, 0);
    atomic_init(&ring->endPublished, 0);
    atomic_init(&ring->consumed, 0);
    for (size_t index = 0; index < capacity; ++index) {
        atomic_init(&ring->slots[index].sequence, UINT64_MAX);
        atomic_init(&ring->slots[index].samples, 0);
    }
    return ring;
}

void rb_audio_ring_destroy(RBAudioRing *ring) {
    free(ring);
}

void rb_audio_ring_clear(RBAudioRing *ring) {
    atomic_fetch_add(&ring->generation, 1);
}

static uint64_t maximum(uint64_t a, uint64_t b) { return a > b ? a : b; }

static uint64_t overflow(uint64_t position, uint64_t consumed, size_t capacity) {
    const uint64_t unread = position - consumed;
    return unread > capacity ? unread - capacity : 0;
}

RBAudioRingWrite rb_audio_ring_write(RBAudioRing *ring, const int16_t *interleaved, size_t frames) {
    if (!frames || frames > SIZE_MAX / 2 || frames > UINT64_MAX - ring->writePosition) {
        return (RBAudioRingWrite){0};
    }
    const uint64_t generation = atomic_load(&ring->generation);
    const uint64_t start = ring->writePosition;
    const uint64_t end = start + frames;
    if (ring->writeGeneration != generation) {
        ring->writeGeneration = generation;
        ring->writeGenerationStart = start;
    }
    const uint64_t consumed = maximum(ring->writeGenerationStart,
                                      atomic_load_explicit(&ring->consumed, memory_order_acquire));
    const uint64_t overwritten = overflow(end, consumed, ring->capacity) - overflow(start, consumed, ring->capacity);
    // If the caller supplies more than the ring can hold, write only the newest part.
    const size_t first = frames > ring->capacity ? frames - ring->capacity : 0;
    for (size_t index = first; index < frames; ++index) {
        const uint64_t position = start + index;
        struct Slot *slot = &ring->slots[position & (ring->capacity - 1)];
        const uint32_t stereo = (uint16_t)interleaved[index * 2] |
            (uint32_t)(uint16_t)interleaved[index * 2 + 1] << 16;
        // Tag invalidation, the payload, and tag publication share one sequentially
        // consistent order. A reader cannot see a replaced payload under the old tag.
        atomic_store(&slot->sequence, UINT64_MAX);
        atomic_store(&slot->samples, stereo);
        atomic_store(&slot->sequence, position);
    }
    ring->writePosition = end;
    if (atomic_load(&ring->generation) != generation) {
        return (RBAudioRingWrite){.resetDroppedFrames = frames};
    }
    atomic_store_explicit(&ring->firstPublished, ring->writeGenerationStart, memory_order_relaxed);
    atomic_store_explicit(&ring->endPublished, end, memory_order_release);
    atomic_store_explicit(&ring->publishedGeneration, generation, memory_order_release);
    return (RBAudioRingWrite){.publishedFrames = frames, .overwrittenFrames = (size_t)overwritten};
}

static bool read_frame(const struct Slot *slot, uint64_t position, uint32_t *stereo) {
    if (atomic_load(&slot->sequence) != position) return false;
    *stereo = atomic_load(&slot->samples);
    return atomic_load(&slot->sequence) == position;
}

static float normalized(uint32_t sample) {
    const int32_t value = (int32_t)(sample & UINT16_MAX);
    return (float)(value <= INT16_MAX ? value : value - 65536) / 32768.0f;
}

static void silence(float *left, float *right, size_t frames) {
    memset(left, 0, frames * sizeof(*left));
    memset(right, 0, frames * sizeof(*right));
}

RBAudioRingRead rb_audio_ring_read(RBAudioRing *ring, float *left, float *right, size_t frames) {
    if (!frames) return (RBAudioRingRead){0};
    const uint64_t generation = atomic_load(&ring->generation);
    if (atomic_load_explicit(&ring->publishedGeneration, memory_order_acquire) != generation) {
        silence(left, right, frames);
        return (RBAudioRingRead){.underrunFrames = frames};
    }
    const uint64_t end = atomic_load_explicit(&ring->endPublished, memory_order_acquire);
    const uint64_t start = atomic_load_explicit(&ring->firstPublished, memory_order_relaxed);
    const uint64_t oldestRetained = end > ring->capacity ? end - ring->capacity : 0;
    const uint64_t consumed = atomic_load_explicit(&ring->consumed, memory_order_relaxed);
    const uint64_t first = maximum(start, maximum(oldestRetained, consumed));
    uint64_t available = first < end ? end - first : 0;
    if (available > frames) available = frames;
    RBAudioRingRead result = {.underrunFrames = frames - (size_t)available};
    for (size_t index = 0; index < available; ++index) {
        const uint64_t position = first + index;
        uint32_t stereo;
        if (read_frame(&ring->slots[position & (ring->capacity - 1)], position, &stereo)) {
            left[index] = normalized(stereo);
            right[index] = normalized(stereo >> 16);
        } else {
            left[index] = 0;
            right[index] = 0;
            ++result.overrunSilenceFrames;
        }
    }
    silence(left + available, right + available, result.underrunFrames);

    // A clear overlapping this callback cancels the whole block, even if its first
    // samples were valid. This check linearizes a successful read before a later clear.
    if (atomic_load(&ring->generation) != generation) {
        silence(left, right, frames);
        return (RBAudioRingRead){.resetSilenceFrames = frames};
    }
    if (available) atomic_store_explicit(&ring->consumed, first + available, memory_order_release);
    return result;
}

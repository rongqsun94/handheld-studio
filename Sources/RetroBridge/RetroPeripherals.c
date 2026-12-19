#include "RetroPeripherals.h"
#include "RetroSession.h"

#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define RB_DS_MIC_MAX_SAMPLES (10U * RB_DS_MIC_RATE)
#define RB_PRINTER_WIDTH 160U
#define RB_PRINTER_LINE_ROWS 16U
#define RB_PRINTER_MAX_ROWS 2048U

retro_microphone_t *rb_mic_open(retro_microphone_t *mic) {
    if (mic->open) return NULL;
    mic->open = true;
    return mic;
}

static void RETRO_CALLCONV microphone_close(retro_microphone_t *mic) {
    if (mic) {
        mic->active = false;
        mic->open = false;
        mic->live = false;
        mic->liveCount = 0;
    }
}

static bool RETRO_CALLCONV microphone_params(const retro_microphone_t *mic, retro_microphone_params_t *params) {
    if (!mic || !mic->open || !params) {
        return false;
    }
    params->rate = RB_DS_MIC_RATE;
    return true;
}

static bool RETRO_CALLCONV microphone_set_state(retro_microphone_t *mic, bool active) {
    if (!mic || !mic->open) {
        return false;
    }
    if (active && !mic->active) {
        mic->offset = 0;
        mic->noiseState = UINT32_C(0x84d2a641);
        mic->filteredNoise = 0;
    }
    mic->active = active;
    return true;
}

static bool RETRO_CALLCONV microphone_get_state(const retro_microphone_t *mic) {
    return mic && mic->open && mic->active;
}

static int RETRO_CALLCONV microphone_read(retro_microphone_t *mic, int16_t *output, size_t count) {
    if (!microphone_get_state(mic) || !output || count > INT_MAX) {
        return -1;
    }
    if (mic->live) {
        const size_t copied = count < mic->liveCount ? count : mic->liveCount;
        memcpy(output, mic->liveSamples, copied * sizeof(*output));
        memset(output + copied, 0, (count - copied) * sizeof(*output));
        mic->liveCount -= copied;
        memmove(mic->liveSamples, mic->liveSamples + copied, mic->liveCount * sizeof(*output));
    } else if (mic->clip) {
        size_t available = mic->clipLength - mic->offset;
        size_t copied = count < available ? count : available;
        memcpy(output, mic->clip + mic->offset, copied * sizeof(*output));
        memset(output + copied, 0, (count - copied) * sizeof(*output));
        mic->offset += copied;
    } else {
        for (size_t index = 0; index < count; ++index) {
            mic->noiseState ^= mic->noiseState << 13;
            mic->noiseState ^= mic->noiseState >> 17;
            mic->noiseState ^= mic->noiseState << 5;
            const int32_t noise = (int32_t)(mic->noiseState >> 16) - 32768;
            mic->filteredNoise = (3 * mic->filteredNoise + noise) / 4;
            output[index] = (int16_t)mic->filteredNoise;
        }
    }
    return (int)count;
}

bool rb_mic_get_interface(struct retro_microphone_interface *interface, retro_open_mic_t open) {
    if (interface->interface_version != RETRO_MICROPHONE_INTERFACE_VERSION) return false;
    *interface = (struct retro_microphone_interface){
        .interface_version = RETRO_MICROPHONE_INTERFACE_VERSION,
        .open_mic = open,
        .close_mic = microphone_close,
        .get_params = microphone_params,
        .set_mic_state = microphone_set_state,
        .get_mic_state = microphone_get_state,
        .read_mic = microphone_read,
    };
    return true;
}

void rb_mic_destroy(retro_microphone_t *mic) {
    free(mic->clip);
}

unsigned rb_mic_rate(const retro_microphone_t *mic) {
    return mic->open ? RB_DS_MIC_RATE : 0;
}

bool rb_mic_set_clip(retro_microphone_t *mic, const int16_t *samples, size_t count) {
    if (!mic->open || count > RB_DS_MIC_MAX_SAMPLES || (count && !samples)) {
        return false;
    }
    int16_t *replacement = NULL;
    if (count) {
        replacement = malloc(count * sizeof(*replacement));
        if (!replacement) {
            return false;
        }
        memcpy(replacement, samples, count * sizeof(*replacement));
    }
    free(mic->clip);
    mic->clip = replacement;
    mic->clipLength = count;
    mic->offset = 0;
    return true;
}

void rb_mic_set_pressed(retro_microphone_t *mic, bool pressed) {
    if (mic->open) {
        mic->pressed = pressed;
    }
}

bool rb_mic_set_live(retro_microphone_t *mic, bool enabled) {
    if (!mic->open) {
        return false;
    }
    if (mic->live != enabled) {
        mic->live = enabled;
        mic->liveCount = 0;
        mic->pressed = false;
    }
    return true;
}

bool rb_mic_push_live(retro_microphone_t *mic, const int16_t *samples, size_t count) {
    if (!mic->open || !mic->live || !samples || !count || count > RB_DS_MIC_MAX_SAMPLES) {
        return false;
    }
    if (count > RB_DS_MIC_LIVE_CAPACITY) {
        samples += count - RB_DS_MIC_LIVE_CAPACITY;
        count = RB_DS_MIC_LIVE_CAPACITY;
    }
    const size_t freeCount = RB_DS_MIC_LIVE_CAPACITY - mic->liveCount;
    if (count > freeCount) {
        const size_t discard = count - freeCount;
        mic->liveCount -= discard;
        memmove(mic->liveSamples, mic->liveSamples + discard, mic->liveCount * sizeof(*samples));
    }
    memcpy(mic->liveSamples + mic->liveCount, samples, count * sizeof(*samples));
    mic->liveCount += count;
    return true;
}

void rb_printer_enqueue(struct RBPrinterQueue *queue, const uint32_t *rgb, unsigned height,
                        unsigned top, unsigned bottom) {
    if (!rgb || height > RB_PRINTER_MAX_ROWS || top > 15 || bottom > 15 ||
        (!height && !top && !bottom) || queue->count == RB_PRINTER_PENDING) {
        return;
    }

    const size_t size = (size_t)height * RB_PRINTER_WIDTH;
    // Margins-only strips also have a nonnull pointer so callers can distinguish them from an empty queue.
    uint8_t *pixels = malloc(size ? size : 1);
    if (!pixels) return;
    // SameBoy supplies an XRGB8888 grayscale palette. Each RGB channel has the same value.
    for (size_t index = 0; index < size; ++index) pixels[index] = (uint8_t)rgb[index];

    const unsigned tail = (queue->head + queue->count) % RB_PRINTER_PENDING;
    // A Pocket Printer line feed is one 16-dot thermal head height (2.64 mm).
    queue->strips[tail] = (RBPrinterStrip){pixels, RB_PRINTER_WIDTH, height,
                                          top * RB_PRINTER_LINE_ROWS, bottom * RB_PRINTER_LINE_ROWS};
    ++queue->count;
}

RBPrinterStrip rb_printer_peek(const struct RBPrinterQueue *queue) {
    return queue->count ? queue->strips[queue->head] : (RBPrinterStrip){0};
}

void rb_printer_consume(struct RBPrinterQueue *queue) {
    if (!queue->count) return;
    free((void *)queue->strips[queue->head].pixels);
    queue->strips[queue->head] = (RBPrinterStrip){0};
    queue->head = (queue->head + 1) % RB_PRINTER_PENDING;
    --queue->count;
}

void rb_printer_destroy(struct RBPrinterQueue *queue) {
    while (queue->count) rb_printer_consume(queue);
}

unsigned rb_microphone_rate(const RBSession *session) {
    return session && session->core.loaded ? rb_mic_rate(&session->microphone) : 0;
}

bool rb_set_microphone_clip(RBSession *session, const int16_t *samples, size_t count) {
    return session && session->core.loaded && rb_mic_set_clip(&session->microphone, samples, count);
}

void rb_set_microphone_pressed(RBSession *session, bool pressed) {
    if (session && session->core.loaded) rb_mic_set_pressed(&session->microphone, pressed);
}

bool rb_set_microphone_live(RBSession *session, bool enabled) {
    return session && session->core.loaded && rb_mic_set_live(&session->microphone, enabled);
}

bool rb_push_microphone_live(RBSession *session, const int16_t *samples, size_t count) {
    return session && session->core.loaded && rb_mic_push_live(&session->microphone, samples, count);
}

bool rb_set_ds_host_clock(RBSession *session, bool enabled) {
    if (!session || !session->core.loaded || !rb_core_supports_ds_host_clock(&session->core)) return false;
    rb_session_set_calling(session);
    const bool result = session->core.melonds_set_host_clock(enabled);
    rb_session_set_calling(NULL);
    return result;
}

bool rb_game_boy_printer_supported(const RBSession *session) {
    return session && session->core.loaded && session->environment.link == RB_LINK_NONE &&
        rb_core_supports_game_boy_printer(&session->core);
}

static void receive_printer_strip(const uint32_t *rgb, unsigned height, unsigned top, unsigned bottom) {
    RBSession *session = rb_session_calling();
    if (session) {
        rb_printer_enqueue(&session->printer, rgb, height, top, bottom);
    }
}

bool rb_set_game_boy_printer(RBSession *session, bool connected) {
    if (!rb_game_boy_printer_supported(session)) return false;
    rb_session_set_calling(session);
    const bool result = session->core.studio_set_gb_printer(connected ? receive_printer_strip : NULL);
    rb_session_set_calling(NULL);
    return result;
}

RBPrinterStrip rb_game_boy_printer_strip(const RBSession *session) {
    return session ? rb_printer_peek(&session->printer) : (RBPrinterStrip){0};
}

void rb_consume_game_boy_printer_strip(RBSession *session) {
    if (session) rb_printer_consume(&session->printer);
}

int rb_ereader_pending(RBSession *session, unsigned player) {
    if (!session || !session->core.loaded || !session->core.studio_ereader_pending ||
        player >= (session->environment.link == RB_LINK_NONE ? 1U : 2U) ||
        !rb_core_allows_gba_ereader(&session->core)) {
        return -1;
    }
    rb_session_set_calling(session);
    const int result = session->core.studio_ereader_pending(player);
    rb_session_set_calling(NULL);
    return result;
}

bool rb_ereader_queue(RBSession *session, unsigned player, const uint8_t *bytes, size_t byteCount,
                      const size_t *stripSizes, size_t stripCount) {
    if (!bytes || !byteCount || !stripSizes || !stripCount || rb_ereader_pending(session, player) < 0 ||
        !session->core.studio_ereader_queue) {
        return false;
    }
    rb_session_set_calling(session);
    const bool result = session->core.studio_ereader_queue(player, bytes, byteCount, stripSizes, stripCount);
    rb_session_set_calling(NULL);
    return result;
}

bool rb_3ds_camera_supported(const RBSession *session) {
    return session && session->core.loaded && session->core.studio_set_3ds_camera_frame &&
        rb_core_supports_capability(&session->core, STUDIO_CORE_CAP_3DS_CAMERA, true);
}

bool rb_3ds_motion_supported(const RBSession *session) {
    return session && session->core.loaded && session->input.motionSupported;
}

bool rb_set_3ds_motion(RBSession *session, RB3DSMotion motion) {
    return rb_3ds_motion_supported(session) && rb_input_set_motion(&session->input, motion);
}

bool rb_set_3ds_camera_frame(RBSession *session, const uint8_t *rgba, unsigned width,
                             unsigned height, size_t stride) {
    enum { maxDimension = 4096, maxCameraPixels = 4194304 };
    if (!rb_3ds_camera_supported(session) ||
        (rgba && (!width || !height || width > maxDimension || height > maxDimension ||
                  (size_t)width * height > maxCameraPixels ||
                  stride < (size_t)width * 4 || stride > maxDimension * 4)) ||
        (!rgba && (width || height || stride))) {
        return false;
    }
    rb_session_set_calling(session);
    const bool result = session->core.studio_set_3ds_camera_frame(rgba, width, height, stride);
    if (result) session->snapshots.preparedSize = 0;
    rb_session_set_calling(NULL);
    return result;
}

bool rb_3ds_stereo_supported(const RBSession *session) {
    return session && session->core.loaded && session->core.stereoSupported;
}

bool rb_set_3ds_stereo(RBSession *session, RB3DSStereoMode mode, unsigned depth) {
    if (!rb_3ds_stereo_supported(session) || mode < RB_3DS_STEREO_OFF || mode > RB_3DS_STEREO_SIDE_BY_SIDE ||
        depth > 100 || depth % 10 != 0) {
        return false;
    }
    session->environment.threeDSStereoMode = mode;
    snprintf(session->environment.threeDSStereoDepth, sizeof(session->environment.threeDSStereoDepth), "%u", depth);
    session->environment.optionsChanged = true;
    session->snapshots.preparedSize = 0;
    return true;
}

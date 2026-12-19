#ifndef RETRO_PERIPHERALS_H
#define RETRO_PERIPHERALS_H

#include "RetroBridge.h"
#include "vendor/libretro.h"

#define RB_DS_MIC_RATE (33513982U / 704U)
#define RB_DS_MIC_LIVE_CAPACITY (RB_DS_MIC_RATE / 4U)

struct retro_microphone {
    int16_t *clip;
    size_t clipLength;
    size_t offset;
    uint32_t noiseState;
    int32_t filteredNoise;
    int16_t liveSamples[RB_DS_MIC_LIVE_CAPACITY];
    size_t liveCount;
    bool open;
    bool active;
    bool pressed;
    bool live;
};

bool rb_mic_get_interface(struct retro_microphone_interface *interface, retro_open_mic_t open);
retro_microphone_t *rb_mic_open(retro_microphone_t *mic);
void rb_mic_destroy(retro_microphone_t *mic);
unsigned rb_mic_rate(const retro_microphone_t *mic);
bool rb_mic_set_clip(retro_microphone_t *mic, const int16_t *samples, size_t count);
void rb_mic_set_pressed(retro_microphone_t *mic, bool pressed);
bool rb_mic_set_live(retro_microphone_t *mic, bool enabled);
bool rb_mic_push_live(retro_microphone_t *mic, const int16_t *samples, size_t count);

static inline bool rb_mic_input_active(const retro_microphone_t *mic) {
    return mic->pressed || mic->live;
}

#define RB_PRINTER_PENDING 8U

struct RBPrinterQueue {
    RBPrinterStrip strips[RB_PRINTER_PENDING];
    unsigned head;
    unsigned count;
};

void rb_printer_enqueue(struct RBPrinterQueue *queue, const uint32_t *rgb, unsigned height,
                        unsigned top, unsigned bottom);
RBPrinterStrip rb_printer_peek(const struct RBPrinterQueue *queue);
void rb_printer_consume(struct RBPrinterQueue *queue);
void rb_printer_destroy(struct RBPrinterQueue *queue);

#endif

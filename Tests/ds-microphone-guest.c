// SPDX-License-Identifier: CC0-1.0
#include <nds.h>
#include <stdio.h>

enum { sampleRate = 8000, bufferSamples = 512 };

typedef struct {
    unsigned batches;
    int minimum, maximum;
    unsigned meanMagnitude;
} Reading;

static uint16_t audioBuffer[bufferSamples] __attribute__((aligned(32)));
static volatile Reading latest;

// Keep the host-readable result in a separate, aligned ARM9 cache line.
static volatile struct {
    char signature[16];
    Reading reading;
} measurement __attribute__((aligned(32))) = { "DS MIC METER v1", {0} };

static void receiveAudio(void *completed, int bytes) {
    const int16_t *samples = memUncached(completed);
    const unsigned count = (unsigned)bytes / sizeof(*samples);
    if (count == 0) return;

    int minimum = samples[0], maximum = samples[0];
    unsigned totalMagnitude = 0;
    for (unsigned index = 0; index < count; ++index) {
        const int value = samples[index];
        if (value < minimum) minimum = value;
        if (value > maximum) maximum = value;
        totalMagnitude += (unsigned)(value < 0 ? -value : value);
    }
    latest = (Reading){latest.batches + 1, minimum, maximum, totalMagnitude / count};
}

int main(void) {
    consoleDemoInit();
    soundEnable();
    DC_FlushRange(audioBuffer, sizeof(audioBuffer));
    soundMicRecord(audioBuffer, sizeof(audioBuffer), MicFormat_12Bit, sampleRate, receiveAudio);

    while (1) {
        swiWaitForVBlank();
        const int interrupts = enterCriticalSection();
        const Reading reading = latest;
        leaveCriticalSection(interrupts);
        if (reading.batches == measurement.reading.batches) continue;

        measurement.reading = reading;
        DC_FlushRange((void *)&measurement, sizeof(measurement));
        printf("\x1b[0;0HDS microphone meter\n\n");
        printf("Packets: %8u\n", reading.batches);
        printf("Minimum: %8d\n", reading.minimum);
        printf("Maximum: %8d\n", reading.maximum);
        printf("Level:   %8u\n\n", reading.meanMagnitude);
        printf("[%-20.*s]\n", (int)(reading.meanMagnitude * 20 / 32768), "####################");
    }
}

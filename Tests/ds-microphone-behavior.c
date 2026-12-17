#include "RetroBridge.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    uint32_t batches;
    int32_t minimum, maximum;
    uint32_t meanMagnitude;
} Reading;

static void require(bool condition, const char *message) {
    if (!condition) {
        fprintf(stderr, "%s\n", message);
        exit(EXIT_FAILURE);
    }
}

static void run_frames(RBSession *session, unsigned count) {
    for (unsigned frame = 0; frame < count; ++frame) {
        require(rb_run(session), rb_error(session));
    }
}

static Reading measure(RBSession *session, const char *label, unsigned previous) {
    static const char signature[] = "DS MIC METER v1";
    const size_t bytes = rb_memory_size(session, 2);
    uint8_t *memory = malloc(bytes);
    require(memory && rb_read_memory(session, 2, memory, bytes), "Cannot read Nintendo DS RAM.");

    Reading reading = {0};
    for (size_t offset = 0; offset + sizeof(signature) + sizeof(reading) <= bytes; offset += 4) {
        if (!memcmp(memory + offset, signature, sizeof(signature))) {
            memcpy(&reading, memory + offset + sizeof(signature), sizeof(reading));
            break;
        }
    }
    free(memory);
    printf("%s: packet=%u, min=%d, max=%d, mean abs=%u\n",
           label, reading.batches, reading.minimum, reading.maximum, reading.meanMagnitude);
    require(reading.batches > previous, "The guest did not receive a fresh ARM7 sample buffer.");
    return reading;
}

static void verify_silence(Reading reading) {
    require(reading.minimum >= -128 && reading.maximum <= 128 && reading.meanMagnitude <= 32,
            "The DS guest measured a signal while the simulated mic was idle.");
}

static void verify_clip(Reading reading) {
    require(reading.minimum >= -13000 && reading.minimum <= -11000 &&
            reading.maximum >= 11000 && reading.maximum <= 13000 && reading.meanMagnitude >= 10000,
            "The DS guest did not receive both polarities and the expected level of the square wave.");
}

static void run_live_frames(RBSession *session, unsigned rate, int16_t level, unsigned frames) {
    const size_t count = (size_t)rate / 59;
    int16_t *samples = malloc(count * sizeof(*samples));
    require(samples != NULL, "Could not allocate the live source waveform.");
    for (size_t index = 0; index < count; ++index) {
        samples[index] = ((index / 32) % 2 == 0) ? level : -level;
    }
    for (unsigned frame = 0; frame < frames; ++frame) {
        require(rb_push_microphone_live(session, samples, count), "The live stream rejected a PCM buffer.");
        require(rb_run(session), rb_error(session));
    }
    free(samples);
}

int main(int argc, char **argv) {
    if (argc != 6) {
        fprintf(stderr, "usage: %s CORE NDS_ROM GBA_ROM_OR_DASH SYSTEM_DIRECTORY SAVE_DIRECTORY\n", argv[0]);
        return EXIT_FAILURE;
    }
    char error[512] = {0};
    RBSession *session = strcmp(argv[3], "-") == 0
        ? rb_create(argv[1], argv[2], argv[4], argv[5], error, sizeof(error))
        : rb_create_with_gba_slot(argv[1], argv[2], argv[3], NULL, argv[4], argv[5], error, sizeof(error));
    require(session != NULL, error);
    const unsigned rate = rb_microphone_rate(session);
    require(rate > 0, "The Nintendo DS core did not advertise a microphone sample rate.");
    printf("Frontend microphone rate: %u Hz\n", rate);

    run_frames(session, 90);
    Reading reading = measure(session, "Idle", 0);
    verify_silence(reading);

    rb_set_microphone_pressed(session, true);
    run_frames(session, 25);
    reading = measure(session, "Simulated blow", reading.batches);
    require(reading.minimum < -250 && reading.maximum > 250 && reading.meanMagnitude > 100,
            "Simulated blow did not reach the DS guest.");
    rb_set_microphone_pressed(session, false);
    run_frames(session, 20);
    reading = measure(session, "Released after blow", reading.batches);
    verify_silence(reading);

    int16_t *clip = malloc((size_t)rate * sizeof(*clip));
    require(clip != NULL, "Could not allocate the microphone test waveform.");
    for (unsigned index = 0; index < rate; ++index) {
        clip[index] = ((index * 640 / rate) % 2 == 0) ? 12000 : -12000;
    }
    require(rb_set_microphone_clip(session, clip, rate), "The copied PCM input was rejected.");
    for (unsigned index = 0; index < rate; ++index) {
        ((volatile int16_t *)clip)[index] = 0;
    }
    free(clip);

    run_frames(session, 15);
    reading = measure(session, "Clip selected, button idle", reading.batches);
    verify_silence(reading);
    rb_set_microphone_pressed(session, true);
    run_frames(session, 25);
    reading = measure(session, "PCM clip", reading.batches);
    verify_clip(reading);

    run_frames(session, 60);
    reading = measure(session, "Clip finished, button held", reading.batches);
    verify_silence(reading);
    rb_set_microphone_pressed(session, false);
    run_frames(session, 15);
    rb_set_microphone_pressed(session, true);
    run_frames(session, 25);
    reading = measure(session, "Clip replayed after a new press", reading.batches);
    verify_clip(reading);
    rb_set_microphone_pressed(session, false);
    run_frames(session, 20);
    reading = measure(session, "Released during clip", reading.batches);
    verify_silence(reading);

    const int16_t probe = 1234;
    require(!rb_push_microphone_live(session, &probe, 1), "Live input accepted PCM before explicit opt-in.");
    require(rb_set_microphone_live(session, true), "Cannot enable live input on the DS core.");
    run_frames(session, 20);
    reading = measure(session, "Live underflow with clip still selected", reading.batches);
    verify_silence(reading);

    run_live_frames(session, rate, 6900, 25);
    reading = measure(session, "Live PCM stream", reading.batches);
    require(reading.minimum >= -7100 && reading.minimum <= -6600 && reading.maximum >= 6600 &&
            reading.maximum <= 7100 && reading.meanMagnitude >= 6200,
            "The guest did not receive both polarities of the live PCM source.");

    int16_t *burst = malloc((size_t)rate * sizeof(*burst));
    require(burst != NULL, "Could not allocate the live stream burst.");
    for (size_t index = 0; index < rate; ++index) {
        burst[index] = index >= rate - rate / 4 ? -4600 : 14000;
    }
    require(rb_push_microphone_live(session, burst, rate), "The live stream rejected a bounded burst.");
    free(burst);
    run_frames(session, 8);
    reading = measure(session, "Live burst retained newest samples", reading.batches);
    require(reading.minimum >= -4750 && reading.maximum <= -4450 && reading.meanMagnitude >= 4400,
            "The live stream retained stale samples ahead of the new burst.");

    require(rb_set_microphone_live(session, false), "Cannot stop live input.");
    require(!rb_push_microphone_live(session, &probe, 1), "Live input accepted PCM after stop.");
    run_frames(session, 20);
    reading = measure(session, "Released after live", reading.batches);
    verify_silence(reading);

    require(rb_set_microphone_live(session, true), "Cannot re-enable live input.");
    run_frames(session, 20);
    reading = measure(session, "Live restarted with an empty queue", reading.batches);
    verify_silence(reading);
    require(rb_set_microphone_live(session, false), "Cannot stop the re-enabled live input.");

    rb_set_microphone_pressed(session, true);
    run_frames(session, 25);
    reading = measure(session, "Original clip still available after live", reading.batches);
    verify_clip(reading);

    rb_destroy(session);
    puts("PASS DS guest sampled simulated blow, a copied waveform, live PCM, and silence through ARM7.");
    return EXIT_SUCCESS;
}

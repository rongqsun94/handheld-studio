// SPDX-License-Identifier: CC0-1.0
#include "RetroBridge.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { width = 400, height = 480, eyeHeight = 240, channels = 4, stride = width * channels };
static uint8_t legacyPixels[stride * height];
static uint8_t composed[stride * height];
static RBSession *activeSession;

static void require(bool valid, const char *message) {
    if (!valid) {
        fprintf(stderr, "%s\n", message);
        rb_destroy(activeSession);
        exit(EXIT_FAILURE);
    }
}

static RBSession *open_core(const char *core, char *argv[]) {
    char error[1024];
    RBSession *session = activeSession = rb_create(core, argv[3], argv[4], argv[5], error, sizeof(error));
    require(session != NULL, error);
    rb_enable_software_frame_leases(session);
    require(rb_set_3ds_stereo(session, RB_3DS_STEREO_ANAGLYPH, 80), "The core did not accept red/cyan mode.");
    return session;
}

static void close_core(void) {
    rb_destroy(activeSession);
    activeSession = NULL;
}

static void next_frame(RBSession *session) {
    const uint64_t previous = rb_frame_sequence(session);
    for (unsigned step = 0; step < 120; ++step) {
        require(rb_run(session), rb_error(session));
        if (rb_frame_sequence(session) != previous) return;
    }
    require(false, "No new presentation frame.");
}

static RBFrame wait_idle(RBSession *session) {
    for (unsigned step = 0; step < 180; ++step) {
        next_frame(session);
        const RBFrame frame = rb_frame(session);
        if (!frame.pixels || frame.width != width || frame.height != height || frame.stride != stride) continue;
        const uint8_t *slider = frame.pixels + 20 * stride + 23 * channels;
        const uint8_t *touch = frame.pixels + (eyeHeight + 20) * stride + 64 * channels;
        if (slider[0] == 204 && slider[1] == 204 && slider[2] == 204 &&
            touch[0] == 211 && touch[1] == 153 && touch[2] == 67) return frame;
    }
    require(false, "The guest slider or touch marker did not settle.");
    return (RBFrame){0};
}

static RBSoftwareFrameLease *require_atlas(RBSession *session) {
    RBSoftwareFrameLease *lease = rb_acquire_software_frame(session);
    require(lease != NULL, "The opted-in candidate did not return a software lease.");
    const RB3DSAnaglyphLayout layout = rb_software_frame_3ds_anaglyph(lease);
    const RBFrame atlas = rb_software_frame(lease);
    require(layout.active && layout.width == width && layout.height == height &&
            layout.left.x == 0 && layout.left.y == 0 && layout.left.width == width && layout.left.height == eyeHeight &&
            layout.right.x == 0 && layout.right.y == eyeHeight && layout.right.width == width && layout.right.height == eyeHeight &&
            layout.touch.x == 40 && layout.touch.y == eyeHeight * 2 && layout.touch.width == 320 && layout.touch.height == eyeHeight &&
            atlas.width == width && atlas.height == eyeHeight * 3 && atlas.sequence == rb_frame_sequence(session),
            "Unexpected software stereo layout or sequence.");
    require(rb_copy_software_3ds_anaglyph(atlas, layout, composed, sizeof composed), "Could not compose the exact retained atlas.");
    return lease;
}

int main(int argc, char *argv[]) {
    require(argc == 6, "Usage: azahar-anaglyph-atlas NEW_CORE OLD_CORE STEREO_ROM SYSTEM SAVES");
    RBSession *session = open_core(argv[2], argv);
    require(rb_set_software_3ds_anaglyph_atlas(session, true), "The bridge did not allow opt-in with a legacy core.");
    RBFrame frame = wait_idle(session);
    RBSoftwareFrameLease *legacy = rb_acquire_software_frame(session);
    require(legacy && !rb_software_frame_3ds_anaglyph(legacy).active, "Legacy core output should keep its canonical layout.");
    rb_release_software_frame(legacy);
    memcpy(legacyPixels, frame.pixels, sizeof legacyPixels);
    const size_t oldSize = rb_state_size(session);
    void *oldState = oldSize ? malloc(oldSize) : NULL;
    require(oldState && rb_save_state(session, oldState, oldSize), "Could not capture the previous core's state.");
    close_core();

    session = open_core(argv[1], argv);
    (void)wait_idle(session);
    require(rb_load_state(session, oldState, oldSize), "Candidate could not restore the previous core's state.");
    free(oldState);
    require(rb_set_software_3ds_anaglyph_atlas(session, true), "The bridge did not allow candidate atlas delivery.");
    frame = wait_idle(session);
    RBSoftwareFrameLease *leases[4] = {require_atlas(session)};
    require(memcmp(composed, legacyPixels, sizeof composed) == 0 && memcmp(composed, frame.pixels, sizeof composed) == 0,
            "The full canonical frame differs between the eye atlas and the legacy core.");
    for (unsigned slot = 1; slot < 4; ++slot) {
        next_frame(session);
        leases[slot] = require_atlas(session);
    }
    next_frame(session);
    frame = rb_frame(session);
    require(frame.pixels && frame.height == height && !rb_acquire_software_frame(session),
            "Exhausting the atlas pool did not keep the latest canonical frame.");
    rb_release_software_frame(leases[3]);
    RBSoftwareFrameLease *overflow = rb_acquire_software_frame(session);
    require(overflow && !rb_software_frame_3ds_anaglyph(overflow).active && rb_software_frame(overflow).sequence == frame.sequence,
            "Releasing a held slot did not recover the latest pool overflow frame.");
    rb_release_software_frame(overflow);
    rb_release_software_frame(leases[1]);
    rb_release_software_frame(leases[2]);

    require(rb_set_software_3ds_anaglyph_atlas(session, false), "Could not disable atlas for recording.");
    next_frame(session);
    legacy = rb_acquire_software_frame(session);
    require(legacy && !rb_software_frame_3ds_anaglyph(legacy).active && rb_software_frame(legacy).height == height,
            "Disabling atlas did not supply canonical video to the recorder.");
    rb_release_software_frame(legacy);
    require(rb_set_software_3ds_anaglyph_atlas(session, true), "Could not re-enable atlas after recording.");
    next_frame(session);
    rb_release_software_frame(require_atlas(session));

    const size_t newSize = rb_state_size(session);
    void *newState = newSize ? malloc(newSize) : NULL;
    require(newState && rb_save_state(session, newState, newSize), "Could not capture a state after atlas presentation.");

    /* The old XRGB software cursor is a frame overlay. It must be presented
     * through the normal pixels while enabled and visible. */
    rb_set_analog(session, 0, 0, 22000, 16000);
    bool cursorFallback = false;
    for (unsigned step = 0; step < 8; ++step) {
        next_frame(session);
        legacy = rb_acquire_software_frame(session);
        cursorFallback |= legacy && !rb_software_frame_3ds_anaglyph(legacy).active && rb_software_frame(legacy).height == height;
        rb_release_software_frame(legacy);
    }
    require(cursorFallback, "Visible software cursor did not preserve the canonical pixel path.");
    close_core();
    const RBFrame firstAtlas = rb_software_frame(leases[0]);
    const RB3DSAnaglyphLayout firstLayout = rb_software_frame_3ds_anaglyph(leases[0]);
    RB3DSAnaglyphLayout invalid = firstLayout;
    ++invalid.right.y;
    require(!rb_copy_software_3ds_anaglyph(firstAtlas, firstLayout, composed, sizeof composed - 1) &&
            !rb_copy_software_3ds_anaglyph(firstAtlas, invalid, composed, sizeof composed),
            "Canonical copy accepted an invalid layout or short destination.");
    require(rb_copy_software_3ds_anaglyph(firstAtlas, firstLayout, composed, sizeof composed) &&
            memcmp(composed, legacyPixels, sizeof composed) == 0,
            "The retained frame changed after pool overflow, capture, and core close.");
    rb_release_software_frame(leases[0]);

    session = open_core(argv[2], argv);
    (void)wait_idle(session);
    require(rb_load_state(session, newState, newSize), "The previous core could not restore the candidate's state.");
    free(newState);
    require(memcmp(wait_idle(session).pixels, legacyPixels, sizeof legacyPixels) == 0, "The restored guest frame changed.");
    close_core();
    puts("PASS software 3DS atlas canonical equality, backpressure, capture toggle, retained lease, and bidirectional old states.");
    return EXIT_SUCCESS;
}

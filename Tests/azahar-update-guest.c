// SPDX-License-Identifier: CC0-1.0
#include <3ds.h>
#include <stdio.h>

#ifndef HH_UPDATE_REVISION
#error Define the compiled update revision from 0 to 2.
#endif

static void draw(void) {
    printf("\x1b[2J\x1b[HHandheld Studio\n\n3DS game update probe\n\n"
           "Running program 1.0.%d\n\nSTART: exit\n", HH_UPDATE_REVISION);
    u16 width, height;
    u8 *pixel = gfxGetFramebuffer(GFX_BOTTOM, GFX_LEFT, &width, &height);
    for (size_t index = 0; index < (size_t)width * height; ++index) {
        *pixel++ = 32;
        *pixel++ = 48 + 64 * HH_UPDATE_REVISION;
        *pixel++ = 160;
    }
    gfxFlushBuffers();
}

int main(void) {
    gfxInitDefault();
    consoleInit(GFX_TOP, NULL);
    gfxSetDoubleBuffering(GFX_BOTTOM, false);
    draw();
    while (aptMainLoop()) {
        hidScanInput();
        if (hidKeysDown() & KEY_START) break;
        gspWaitForVBlank();
    }
    gfxExit();
    return 0;
}

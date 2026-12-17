// SPDX-License-Identifier: CC0-1.0
#include <3ds.h>
#include <stdio.h>

enum { initialReward = 20, initialBadge = 36, initialScene = 52, alternateScene = 222 };

// The host reads the addresses of these symbols from the ELF used to build this cartridge.
volatile u32 diagnostic_reward = initialReward;
volatile u32 diagnostic_badge = initialBadge;
static u8 scene = initialScene;

static void paint_status(u8 reward, u8 badge) {
    u16 height, width;
    u8 *pixel = gfxGetFramebuffer(GFX_BOTTOM, GFX_LEFT, &height, &width);
    for (u16 x = 0; x < width; ++x) {
        const bool rewardPanel = x < width / 3;
        const bool badgePanel = x >= width / 3 && x < width * 2 / 3;
        const u8 red = rewardPanel ? reward : (badgePanel ? 58 : 78);
        const u8 green = rewardPanel ? 72 : (badgePanel ? badge : 106);
        const u8 blue = rewardPanel ? 128 : (badgePanel ? 90 : scene);
        for (u16 y = 0; y < height; ++y) {
            *pixel++ = blue;
            *pixel++ = green;
            *pixel++ = red;
        }
    }
    gfxFlushBuffers();
}

int main(void) {
    gfxInitDefault();
    consoleInit(GFX_TOP, NULL);
    gfxSetDoubleBuffering(GFX_BOTTOM, false);
    u32 previousReward = ~0U;
    u32 previousBadge = ~0U;
    u8 previousScene = 0;
    while (aptMainLoop()) {
        hidScanInput();
        const u32 keys = hidKeysDown();
        if (keys & KEY_START) break;
        if (keys & KEY_B) {
            diagnostic_reward = initialReward;
            diagnostic_badge = initialBadge;
        }
        if (keys & KEY_X) scene = scene == initialScene ? alternateScene : initialScene;

        const u32 reward = diagnostic_reward;
        const u32 badge = diagnostic_badge;
        if (reward != previousReward || badge != previousBadge || scene != previousScene) {
            printf("\x1b[2J\x1b[HGateway cheat diagnostic\n\n"
                   "Reward  %3lu\nBadge   %3lu\nScene   %3u\n\n"
                   "B: restore reward and badge\nX: switch scene\nSTART: quit\n",
                   (unsigned long)reward, (unsigned long)badge, (unsigned)scene);
            paint_status((u8)reward, (u8)badge);
            previousReward = reward;
            previousBadge = badge;
            previousScene = scene;
        }
        gspWaitForVBlank();
    }
    gfxExit();
    return 0;
}

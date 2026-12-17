// SPDX-License-Identifier: CC0-1.0

#include <nds.h>

static void rectangle(volatile u16 *pixels, int left, int top,
                      int right, int bottom, u16 color)
{
    for (int y = top; y < bottom; ++y) {
        for (int x = left; x < right; ++x) pixels[y * SCREEN_WIDTH + x] = color;
    }
}

static void draw_subscreen(volatile u16 *pixels, const touchPosition *touch)
{
    const u16 navy = BIT(15) | RGB15(3, 6, 13);
    const u16 purple = BIT(15) | RGB15(24, 3, 25);
    const u16 yellow = BIT(15) | RGB15(31, 31, 2);
    rectangle(pixels, 0, 0, SCREEN_WIDTH, SCREEN_HEIGHT, navy);
    rectangle(pixels, 16, 15, 43, 26, purple);
    rectangle(pixels, 16, 42, 235, 43, BIT(15) | RGB15(7, 14, 19));
    rectangle(pixels, 16, 149, 235, 150, BIT(15) | RGB15(7, 14, 19));
    for (int y = 50; y < 143; y += 12) {
        for (int x = 24; x < 235; x += 12) {
            pixels[y * SCREEN_WIDTH + x] = BIT(15) | RGB15(7, 14, 19);
        }
    }
    if (!touch) return;

    int x = touch->px;
    int y = touch->py;
    for (int delta = -4; delta <= 4; ++delta) {
        if (x + delta >= 0 && x + delta < SCREEN_WIDTH) pixels[y * SCREEN_WIDTH + x + delta] = yellow;
        if (y + delta >= 0 && y + delta < SCREEN_HEIGHT) pixels[(y + delta) * SCREEN_WIDTH + x] = yellow;
    }
}

static void triangle(void)
{
    glMatrixMode(GL_MODELVIEW);
    glLoadIdentity();
    glPolyFmt(POLY_ALPHA(31) | POLY_ID(1) | POLY_CULL_NONE);
    glBegin(GL_TRIANGLES);
    glColor(RGB15(31, 4, 6));
    glVertex3v16(floattov16(-0.79f), floattov16(-0.72f), 0);
    glVertex3v16(floattov16(0.86f), floattov16(-0.39f), 0);
    glVertex3v16(floattov16(-0.16f), floattov16(0.76f), 0);
    glEnd();
    glFlush(0);
}

int main(void)
{
    lcdMainOnTop();
    videoSetMode(MODE_5_3D);
    videoSetModeSub(MODE_5_2D);
    vramSetBankA(VRAM_A_MAIN_BG);
    vramSetBankC(VRAM_C_SUB_BG);

    const int overlay = bgInit(2, BgType_Bmp16, BgSize_B16_256x256, 0, 0);
    const int bottom = bgInitSub(2, BgType_Bmp16, BgSize_B16_256x256, 0, 0);
    bgSetPriority(overlay, 0);
    REG_BG0CNT = BG_PRIORITY(1);
    volatile u16 *overlay_pixels = bgGetGfxPtr(overlay);
    volatile u16 *bottom_pixels = bgGetGfxPtr(bottom);
    rectangle(overlay_pixels, 0, 0, SCREEN_WIDTH, SCREEN_HEIGHT, 0);
    rectangle(overlay_pixels, 16, 16, 45, 27, BIT(15) | RGB15(0, 25, 31));
    draw_subscreen(bottom_pixels, NULL);

    glInit();
    glDisable(GL_ANTIALIAS);
    glClearColor(2, 4, 9, 31);
    glClearPolyID(63);
    glClearDepth(0x7fff);
    glViewport(0, 0, 255, 191);
    glMatrixMode(GL_PROJECTION);
    glLoadIdentity();

    touchPosition last = {0};
    bool marked = false;
    while (1) {
        swiWaitForVBlank();
        scanKeys();
        if (keysHeld() & KEY_TOUCH) {
            touchPosition touch;
            touchRead(&touch);
            if (touch.px < SCREEN_WIDTH && touch.py < SCREEN_HEIGHT &&
                (!marked || touch.px != last.px || touch.py != last.py)) {
                last = touch;
                marked = true;
                draw_subscreen(bottom_pixels, &last);
            }
        }
        if (keysDown() & KEY_B) {
            marked = false;
            draw_subscreen(bottom_pixels, NULL);
        }
        triangle();
    }
}

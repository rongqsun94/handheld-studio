// SPDX-License-Identifier: CC0-1.0
#include <3ds.h>
#include <citro2d.h>

static void draw_eye(C3D_RenderTarget *target, float eye, float depth) {
    const u32 grid = C2D_Color32(46, 46, 46, 255);
    const u32 silhouette = C2D_Color32(115, 115, 115, 255);
    const u32 midground = C2D_Color32(178, 178, 178, 255);
    const u32 foreground = C2D_Color32(242, 242, 242, 255);
    const u32 background = C2D_Color32(20, 20, 20, 255);
    C2D_TargetClear(target, background);
    C2D_SceneBegin(target);

    // The horizon and grid are fixed. The three objects have different disparities.
    for (unsigned x = 40; x <= 360; x += 40) {
        C2D_DrawRectSolid((float)x, 180, 0.1f, 1, 60, grid);
    }
    for (unsigned y = 180; y <= 220; y += 20) {
        C2D_DrawRectSolid(0, (float)y, 0.1f, 400, 1, grid);
    }
    C2D_DrawCircleSolid(200 + eye * depth * 12, 58, 0.4f, 21, silhouette);
    C2D_DrawRectSolid(250 + eye * depth * 28, 131, 0.5f, 57, 34, midground);
    C2D_DrawRectSolid(185 + eye * depth * 54, 90, 0.6f, 30, 30, foreground);

    // Encode the slider state independently of the visible geometric disparity.
    const u8 depthByte = (u8)(255 * depth + 0.5f);
    C2D_DrawRectSolid(16, 16, 0.7f, 22, 12, C2D_Color32(depthByte, depthByte, depthByte, 255));
}

static void draw_touch_screen(C3D_RenderTarget *target, bool touched, touchPosition point) {
    const u32 guide = C2D_Color32(52, 71, 84, 255);
    const u32 marker = C2D_Color32(80, 217, 150, 255);
    C2D_TargetClear(target, C2D_Color32(24, 32, 39, 255));
    C2D_SceneBegin(target);

    for (unsigned x = 40; x <= 280; x += 40) {
        C2D_DrawRectSolid((float)x, 42, 0.1f, 1, 166, guide);
    }
    for (unsigned y = 48; y <= 204; y += 26) {
        C2D_DrawRectSolid(32, (float)y, 0.1f, 256, 1, guide);
    }
    C2D_DrawRectSolid(18, 16, 0.3f, 22, 12, touched ? marker : C2D_Color32(211, 153, 67, 255));
    if (touched) {
        C2D_DrawRectSolid(point.px - 4.0f, point.py - 4.0f, 0.4f, 9, 9, marker);
    }
}

int main(void) {
    gfxInitDefault();
    gfxSet3D(true);
    if (!C3D_Init(C3D_DEFAULT_CMDBUF_SIZE)) {
        gfxExit();
        return 1;
    }
    if (!C2D_Init(C2D_DEFAULT_MAX_OBJECTS)) {
        C3D_Fini();
        gfxExit();
        return 1;
    }
    C2D_Prepare();
    C3D_RenderTarget *left = C2D_CreateScreenTarget(GFX_TOP, GFX_LEFT);
    C3D_RenderTarget *right = C2D_CreateScreenTarget(GFX_TOP, GFX_RIGHT);
    C3D_RenderTarget *bottom = C2D_CreateScreenTarget(GFX_BOTTOM, GFX_LEFT);
    touchPosition lastTouch = {0};
    bool touched = false;
    while (left && right && bottom && aptMainLoop()) {
        hidScanInput();
        const u32 pressed = hidKeysDown();
        if (pressed & KEY_START) break;
        if (pressed & KEY_B) touched = false;
        if (hidKeysHeld() & KEY_TOUCH) {
            hidTouchRead(&lastTouch);
            touched = true;
        }
        const float slider = osGet3DSliderState();
        const float depth = slider <= 0 ? 0 : (slider >= 1 ? 1 : slider);
        if (C3D_FrameBegin(C3D_FRAME_SYNCDRAW)) {
            draw_eye(left, -1, depth);
            draw_eye(right, 1, depth);
            draw_touch_screen(bottom, touched, lastTouch);
            C3D_FrameEnd(0);
        }
    }
    const bool ready = left && right && bottom;
    C2D_Fini();
    C3D_Fini();
    gfxExit();
    return ready ? 0 : 1;
}

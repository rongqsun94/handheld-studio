// SPDX-License-Identifier: CC0-1.0
#include <3ds.h>
#include <stdio.h>
#include <string.h>

enum { width = 320, height = 240, centerX = 160, centerY = 120 };

static void rectangle(u8 *screen, int x, int y, int w, int h, u8 r, u8 g, u8 b) {
    for (int column = x; column < x + w; ++column) {
        for (int row = y; row < y + h; ++row) {
            u8 *pixel = screen + (column * height + height - 1 - row) * 3;
            pixel[0] = b;
            pixel[1] = g;
            pixel[2] = r;
        }
    }
}

static int limit(int value, int low, int high) {
    return value < low ? low : (value > high ? high : value);
}

static void draw(u8 *screen, accelVector acceleration, bool rotating) {
    rectangle(screen, 0, 0, width, height, 17, 29, 47);
    for (int x = 40; x <= 280; x += 40) rectangle(screen, x, 30, 1, 180, 43, 63, 89);
    for (int y = 40; y <= 200; y += 40) rectangle(screen, 30, y, 260, 1, 43, 63, 89);
    rectangle(screen, centerX - 3, centerY - 3, 7, 7, 245, 193, 91);
    const int x = centerX + limit(acceleration.x, -512, 512) * 104 / 512;
    const int y = centerY - limit(acceleration.y, -512, 512) * 78 / 512;
    rectangle(screen, x - 10, y - 10, 21, 21, 53, 244, 142);
    rectangle(screen, 130, 219, 60, 9, rotating ? 240 : 43, rotating ? 102 : 63, 89);
}

int main(void) {
    gfxInitDefault();
    consoleInit(GFX_TOP, NULL);
    gfxSetDoubleBuffering(GFX_BOTTOM, false);
    const Result accelResult = HIDUSER_EnableAccelerometer();
    const Result gyroResult = HIDUSER_EnableGyroscope();
    FILE *trace = fopen("sdmc:/handheld-3ds-motion.csv", "w");
    if (trace) {
        fputs("frame,accel_x,accel_y,accel_z,gyro_roll,gyro_pitch,gyro_yaw,keys\n", trace);
        fflush(trace);
    }
    unsigned frame = 0;
    s16 previous[6] = {0};
    u32 previousKeys = 0;
    while (aptMainLoop()) {
        hidScanInput();
        const u32 keys = hidKeysHeld();
        if (hidKeysDown() & KEY_START) break;
        accelVector acceleration = {0};
        angularRate rotation = {0};
        hidAccelRead(&acceleration);
        hidGyroRead(&rotation);
        const s16 values[] = { acceleration.x, acceleration.y, acceleration.z, rotation.x, rotation.y, rotation.z };
        if (frame == 0 || memcmp(previous, values, sizeof(values)) != 0 || previousKeys != keys) {
            if (trace) {
                fprintf(trace, "%u,%d,%d,%d,%d,%d,%d,%lu\n", frame, values[0], values[1], values[2],
                        values[3], values[4], values[5], (unsigned long)keys);
                fflush(trace);
            }
            memcpy(previous, values, sizeof(values));
            previousKeys = keys;
            printf("\x1b[HHandheld Studio / 3DS Motion Probe\n\n"
                   "Accelerometer X:%+6d Y:%+6d Z:%+6d\n\n"
                   "Gyroscope roll: %+6d\nPitch: %+6d   Yaw: %+6d\n\n"
                   "HID accel %08lX / gyro %08lX\n"
                   "Guest SD trace: %s\n\nSTART quits.\n",
                   values[0], values[1], values[2], values[3], values[4], values[5],
                   (unsigned long)accelResult, (unsigned long)gyroResult, trace ? "ready" : "unavailable");
            draw(gfxGetFramebuffer(GFX_BOTTOM, GFX_LEFT, NULL, NULL), acceleration,
                 rotation.x != 0 || rotation.y != 0 || rotation.z != 0);
            gfxFlushBuffers();
            gfxSwapBuffers();
        }
        ++frame;
        gspWaitForVBlank();
    }
    if (trace) fclose(trace);
    if (R_SUCCEEDED(gyroResult)) HIDUSER_DisableGyroscope();
    if (R_SUCCEEDED(accelResult)) HIDUSER_DisableAccelerometer();
    gfxExit();
    return 0;
}

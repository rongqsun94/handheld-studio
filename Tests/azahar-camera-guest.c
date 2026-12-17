// SPDX-License-Identifier: CC0-1.0
#include <3ds.h>
#include <quirc.h>

#include <stdio.h>
#include <string.h>

enum { width = 320, height = 240 };
enum FrameResult { noQR, qrAlpha, qrBeta, anotherQR, cameraError, cameraStopped };
static const u32 selectors[] = {SELECT_OUT1, SELECT_IN1, SELECT_OUT2};
static const char *names[] = {"Outer 1", "Inner", "Outer 2"};
static u16 capture[width * height] __attribute__((aligned(32)));

static u32 camera_port(unsigned camera) {
    return camera == 2 ? PORT_CAM2 : PORT_CAM1;
}

static Result start(unsigned camera, CAMU_OutputFormat format, CAMU_Flip flip) {
    const u32 selected = selectors[camera];
    const u32 port = camera_port(camera);
    u32 transfer = 0;
    Result result = CAMU_Activate(selected);
    if (R_SUCCEEDED(result)) result = CAMU_SetSize(selected, SIZE_QVGA, CONTEXT_A);
    if (R_SUCCEEDED(result)) result = CAMU_SetOutputFormat(selected, format, CONTEXT_A);
    if (R_SUCCEEDED(result)) result = CAMU_FlipImage(selected, flip, CONTEXT_A);
    if (R_SUCCEEDED(result)) result = CAMU_SetFrameRate(selected, FRAME_RATE_15);
    if (R_SUCCEEDED(result)) result = CAMU_GetMaxBytes(&transfer, width, height);
    if (R_SUCCEEDED(result)) result = CAMU_SetTransferBytes(port, transfer, width, height);
    if (R_SUCCEEDED(result)) result = CAMU_ClearBuffer(port);
    if (R_SUCCEEDED(result)) result = CAMU_StartCapture(port);
    return result;
}

static Result read_camera(unsigned camera) {
    const u32 port = camera_port(camera);
    u32 transfer = 0;
    Result result = CAMU_GetMaxBytes(&transfer, width, height);
    if (R_FAILED(result)) return result;
    Handle event;
    result = CAMU_SetReceiving(&event, capture, port, sizeof(capture), (s16)transfer);
    if (R_FAILED(result)) return result;
    result = svcWaitSynchronization(event, 500000000);
    svcCloseHandle(event);
    return result;
}

static u8 clamp(int value) {
    return value < 0 ? 0 : (value > 255 ? 255 : (u8)value);
}

static void rgb565(u16 pixel, u8 *red, u8 *green, u8 *blue) {
    const unsigned r = pixel >> 11;
    const unsigned g = (pixel >> 5) & 63;
    const unsigned b = pixel & 31;
    *red = (r << 3) | (r >> 2);
    *green = (g << 2) | (g >> 4);
    *blue = (b << 3) | (b >> 2);
}

static void yuv422(unsigned index, u8 *red, u8 *green, u8 *blue) {
    const int y = (capture[index] & 255) - 16;
    const int u = (capture[index & ~1U] >> 8) - 128;
    const int v = (capture[index | 1U] >> 8) - 128;
    *red = clamp((298 * y + 409 * v + 128) >> 8);
    *green = clamp((298 * y - 100 * u - 208 * v + 128) >> 8);
    *blue = clamp((298 * y + 516 * u + 128) >> 8);
}

static void put_pixel(u8 *preview, unsigned x, unsigned y, u8 r, u8 g, u8 b) {
    u8 *destination = preview + ((height - 1 - y) + x * height) * 3;
    destination[0] = b;
    destination[1] = g;
    destination[2] = r;
}

static enum FrameResult analyze(struct quirc *decoder, CAMU_OutputFormat format, u8 *preview) {
    u8 *gray = quirc_begin(decoder, NULL, NULL);
    for (unsigned y = 0; y < height; ++y) {
        for (unsigned x = 0; x < width; ++x) {
            const unsigned index = y * width + x;
            u8 r, g, b;
            if (format == OUTPUT_RGB_565) {
                rgb565(capture[index], &r, &g, &b);
                gray[index] = (77 * r + 150 * g + 29 * b) >> 8;
            } else {
                yuv422(index, &r, &g, &b);
                gray[index] = capture[index] & 255;
            }
            put_pixel(preview, x, y, r, g, b);
        }
    }
    quirc_end(decoder);
    enum FrameResult found = noQR;
    for (int index = 0; index < quirc_count(decoder); ++index) {
        struct quirc_code code;
        struct quirc_data data;
        quirc_extract(decoder, index, &code);
        if (quirc_decode(&code, &data) != QUIRC_SUCCESS) {
            quirc_flip(&code);
            if (quirc_decode(&code, &data) != QUIRC_SUCCESS) continue;
        }
        if (data.payload_len == 8 && memcmp(data.payload, "HHSCAM-A", 8) == 0) return qrAlpha;
        if (data.payload_len == 8 && memcmp(data.payload, "HHSCAM-B", 8) == 0) return qrBeta;
        found = anotherQR;
    }
    return found;
}

static void draw_status(u8 *preview, enum FrameResult state, unsigned camera, CAMU_OutputFormat format,
                        CAMU_Flip flip, Result result) {
    static const char *messages[] = {
        "No QR code", "Decoded: HHSCAM-A", "Decoded: HHSCAM-B", "Decoded another QR code",
        "Camera service error", "Capture stopped"
    };
    static const u8 shades[][3] = {
        {105, 105, 105}, {30, 220, 80}, {40, 130, 230}, {196, 110, 35}, {240, 25, 45}, {59, 62, 115}
    };
    printf("\x1b[HHandheld Studio 3DS camera test\n\n%-29s\n%s / %s / flip %u   \n",
           messages[state], names[camera], format == OUTPUT_RGB_565 ? "RGB565" : "YUV422", flip);
    printf("Status: %08lX               \n\nA: start/stop  B: format\nY: camera      X: flip\nSTART: quit\n",
           (unsigned long)result);
    for (unsigned y = 0; y < 10; ++y) {
        for (unsigned x = 0; x < 10; ++x) {
            put_pixel(preview, x, y, shades[state][0], shades[state][1], shades[state][2]);
            put_pixel(preview, x + 10, y, camera * 70 + 40, format * 95 + 40, flip * 55 + 40);
        }
    }
}

int main(void) {
    gfxInitDefault();
    consoleInit(GFX_TOP, NULL);
    gfxSetDoubleBuffering(GFX_BOTTOM, false);
    u8 *preview = gfxGetFramebuffer(GFX_BOTTOM, GFX_LEFT, NULL, NULL);
    memset(preview, 0, width * height * 3);
    struct quirc *decoder = quirc_new();
    const Result initialized = camInit();
    Result result = initialized;
    unsigned camera = 0;
    CAMU_OutputFormat format = OUTPUT_YUV_422;
    CAMU_Flip flip = FLIP_NONE;
    const bool available = decoder && quirc_resize(decoder, width, height) == 0 && R_SUCCEEDED(initialized);
    bool capturing = available;
    if (capturing) result = start(camera, format, flip);
    draw_status(preview, available && R_SUCCEEDED(result) ? noQR : cameraError, camera, format, flip, result);
    gfxFlushBuffers();
    gfxSwapBuffers();
    while (aptMainLoop()) {
        hidScanInput();
        const u32 keys = hidKeysDown();
        if (keys & KEY_START) break;
        if (available && (keys & (KEY_A | KEY_B | KEY_X | KEY_Y))) {
            if (capturing) CAMU_StopCapture(camera_port(camera));
            CAMU_Activate(SELECT_NONE);
            if (keys & KEY_A) capturing = !capturing;
            if (keys & KEY_B) format = format == OUTPUT_RGB_565 ? OUTPUT_YUV_422 : OUTPUT_RGB_565;
            if (keys & KEY_X) flip = (flip + 1) % 4;
            if (keys & KEY_Y) camera = (camera + 1) % 3;
            result = capturing ? start(camera, format, flip) : 0;
        }
        enum FrameResult state = cameraError;
        if (available && R_SUCCEEDED(result)) {
            state = cameraStopped;
            if (capturing) {
                result = read_camera(camera);
                state = R_SUCCEEDED(result) ? analyze(decoder, format, preview) : cameraError;
            }
        }
        draw_status(preview, state, camera, format, flip, result);
        gfxFlushBuffers();
        gfxSwapBuffers();
        gspWaitForVBlank();
    }
    if (R_SUCCEEDED(initialized)) {
        if (capturing) CAMU_StopCapture(camera_port(camera));
        CAMU_Activate(SELECT_NONE);
        camExit();
    }
    if (decoder) quirc_destroy(decoder);
    gfxExit();
    return 0;
}

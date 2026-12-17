#include "RetroBridge.h"

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { ScreenWidth = 256, ScreenHeight = 192, FrameBytes = ScreenWidth * ScreenHeight * 2 * 4 };

typedef bool (*PixelTest)(const uint8_t *);

static void require(bool condition, const char *error)
{
    if (!condition) {
        fprintf(stderr, "%s\n", error);
        exit(EXIT_FAILURE);
    }
}

static RBSession *open_game(const char *core, const char *rom, const char *directory, unsigned scale)
{
    char error[1024] = {0};
    RBSession *session = scale == 1 ? rb_create(core, rom, directory, directory, error, sizeof(error))
        : rb_create_ds_high_resolution(core, rom, NULL, NULL, directory, directory, false, scale, error, sizeof(error));
    require(session != NULL, error);
    return session;
}

static RBFrame run_frames(RBSession *session, unsigned count, unsigned scale)
{
    for (unsigned i = 0; i < count; ++i) require(rb_run(session), rb_error(session));
    RBFrame frame = rb_frame(session);
    require(frame.pixels && frame.width == ScreenWidth * scale && frame.height == ScreenHeight * 2 * scale,
            "Unexpected native or scaled dual-screen frame geometry.");
    require(frame.stride >= frame.width * 4 && frame.sequence > 0, "The core did not deliver a valid frame.");
    return frame;
}

static const uint8_t *pixel(RBFrame frame, unsigned x, unsigned y)
{
    return frame.pixels + y * frame.stride + x * 4;
}

static bool red(const uint8_t *p) { return p[0] > 230 && p[1] < 80 && p[2] < 100; }
static bool cyan(const uint8_t *p) { return p[0] < 45 && p[1] > 175 && p[2] > 215; }
static bool yellow(const uint8_t *p) { return p[0] > 220 && p[1] > 220 && p[2] < 45; }

static unsigned count_pixels(RBFrame frame, unsigned start, unsigned end, PixelTest matches)
{
    unsigned count = 0;
    for (unsigned y = start; y < end; ++y)
        for (unsigned x = 0; x < frame.width; ++x)
            if (matches(pixel(frame, x, y))) ++count;
    return count;
}

static unsigned mixed_triangle_blocks(RBFrame frame, unsigned scale)
{
    unsigned mixed = 0;
    for (unsigned y = 0; y < ScreenHeight; ++y) {
        for (unsigned x = 0; x < ScreenWidth; ++x) {
            unsigned area = 0;
            for (unsigned dy = 0; dy < scale; ++dy)
                for (unsigned dx = 0; dx < scale; ++dx)
                    if (red(pixel(frame, x * scale + dx, y * scale + dy))) ++area;
            if (area > 0 && area < scale * scale) ++mixed;
        }
    }
    return mixed;
}

static void check_2d(RBFrame native, RBFrame frame, unsigned scale)
{
    for (unsigned y = 0; y < ScreenHeight * 2; ++y) {
        for (unsigned x = 0; x < ScreenWidth; ++x) {
            const uint8_t *reference = pixel(native, x, y);
            for (unsigned dy = 0; dy < scale; ++dy) {
                for (unsigned dx = 0; dx < scale; ++dx) {
                    const uint8_t *p = pixel(frame, x * scale + dx, y * scale + dy);
                    if (y < ScreenHeight) {
                        require(cyan(p) == cyan(reference), "The top-screen native 2D overlay moved or was filtered.");
                    } else {
                        // The software and hardware compositors expand 5-bit channels differently.
                        for (unsigned channel = 0; channel < 3; ++channel)
                            require(abs(p[channel] - reference[channel]) <= 4,
                                    "The scaled lower screen disagrees with the native 2D reference.");
                    }
                }
            }
        }
    }
}

static RBFrame trigger_touch(RBSession *session, unsigned scale)
{
    // Match the app's normalized pointer coordinates for (194,117) on the lower screen.
    rb_set_input(session, 0, 16894, 19986, true);
    run_frames(session, 8, scale);
    rb_set_input(session, 0, 0, 0, false);
    return run_frames(session, 4, scale);
}

static void dump_frame(const char *directory, const char *name, RBFrame frame)
{
    char path[1024];
    require(snprintf(path, sizeof(path), "%s/%s.ppm", directory, name) < (int)sizeof(path), "Output path too long.");
    FILE *file = fopen(path, "wb");
    require(file != NULL, "Could not write frame evidence.");
    require(fprintf(file, "P6\n%u %u\n255\n", frame.width, frame.height) > 0, "Could not write PPM header.");
    for (unsigned y = 0; y < frame.height; ++y)
        for (unsigned x = 0; x < frame.width; ++x)
            require(fwrite(pixel(frame, x, y), 1, 3, file) == 3, "Could not write PPM pixels.");
    require(fclose(file) == 0, "Could not close PPM frame.");
}

static void *capture_state(RBSession *session, size_t *length)
{
    require(rb_snapshots_supported(session), "The high-resolution session did not support snapshots.");
    *length = rb_state_size(session);
    require(*length > 0, "The core returned an empty state.");
    void *state = malloc(*length);
    require(state != NULL, "Could not allocate test save state.");
    require(rb_save_state(session, state, *length), "Could not save a state.");
    return state;
}

static void check_state(RBSession *session, RBFrame native_touch, unsigned scale)
{
    size_t length;
    void *state = capture_state(session, &length);
    rb_set_input(session, 1u, 0, 0, false); // RetroPad B clears the guest's latched marker.
    RBFrame cleared = run_frames(session, 6, scale);
    require(count_pixels(cleared, ScreenHeight * scale, cleared.height, yellow) == 0,
            "The guest did not clear the touch marker before state restore.");
    rb_set_input(session, 0, 0, 0, false);
    require(rb_load_state(session, state, length), "Could not load a high-resolution state.");
    free(state);
    check_2d(native_touch, run_frames(session, 12, scale), scale);
}

static void public_example(const char *core, const char *path, const char *directory)
{
    RBSession *session = open_game(core, path, directory, 3);
    RBFrame first = run_frames(session, 60, 3);
    unsigned visible = 0;
    for (unsigned y = 0; y < ScreenHeight * 3; ++y)
        for (unsigned x = 0; x < first.width; ++x) {
            const uint8_t *p = pixel(first, x, y);
            if (p[0] > 50 || p[1] > 50 || p[2] > 50) ++visible;
        }
    require(visible > 12000, "The public 3D example did not draw visible geometry.");
    const char *name = strrchr(path, '/');
    printf("Public DS 3D sample %s at 3x: %u colored upper-screen pixels\n", name ? name + 1 : path, visible);
    rb_destroy(session);
}

int main(int argc, char **argv)
{
    if (argc < 5 || argc > 7) {
        fprintf(stderr, "Usage: %s SOFTWARE_CORE OPENGL_CORE TEST_ROM OUTPUT_DIRECTORY [PUBLIC_ROM [PUBLIC_ROM]]\n", argv[0]);
        return EXIT_FAILURE;
    }
    const char *directory = argv[4];
    uint8_t *idle_copy = malloc(FrameBytes);
    uint8_t *touch_copy = malloc(FrameBytes);
    require(idle_copy != NULL && touch_copy != NULL, "Could not allocate native frame references.");
    RBSession *native = open_game(argv[1], argv[3], directory, 1);
    RBFrame idle = run_frames(native, 45, 1);
    require(idle.stride == ScreenWidth * 4, "Native reference frame does not have packed rows.");
    const unsigned native_red = count_pixels(idle, 0, ScreenHeight, red);
    require(native_red > 12000 && native_red < 16000, "The native red 3D triangle is missing or malformed.");
    require(count_pixels(idle, 0, ScreenHeight, cyan) == 319, "The native top-screen 2D overlay is missing.");
    require(count_pixels(idle, ScreenHeight, idle.height, yellow) == 0, "The native frame unexpectedly has a touch marker.");
    memcpy(idle_copy, idle.pixels, FrameBytes);
    idle.pixels = idle_copy;
    RBFrame touch = trigger_touch(native, 1);
    require(count_pixels(touch, ScreenHeight, touch.height, yellow) == 17, "The native guest did not detect the touch.");
    memcpy(touch_copy, touch.pixels, FrameBytes);
    touch.pixels = touch_copy;
    dump_frame(directory, "diagnostic-1x", touch);
    size_t native_length;
    void *native_state = capture_state(native, &native_length);
    rb_destroy(native);
    printf("Software 1x reference: %u red 3D pixels, 319 upper 2D pixels, 17 lower touch pixels\n", native_red);

    size_t hardware_length;
    void *hardware_state = NULL;
    for (unsigned scale = 2; scale <= 4; ++scale) {
        RBSession *session = open_game(argv[2], argv[3], directory, scale);
        RBFrame frame = run_frames(session, 45, scale);
        check_2d(idle, frame, scale);
        const unsigned subpixel = mixed_triangle_blocks(frame, scale);
        require(subpixel > 200, "The GPU triangle does not contain sufficient subpixel variation for true 3D upscaling.");
        const unsigned rendered = count_pixels(frame, 0, ScreenHeight * scale, red);
        require(rendered > (native_red - 250) * scale * scale && rendered < (native_red + 250) * scale * scale,
                "The 3D coverage is too different from the native output.");
        frame = trigger_touch(session, scale);
        check_2d(touch, frame, scale);
        check_state(session, touch, scale);
        if (scale == 3) {
            require(rb_load_state(session, native_state, native_length), "The OpenGL core rejected a software state.");
            check_2d(touch, run_frames(session, 12, scale), scale);
            hardware_state = capture_state(session, &hardware_length);
        }
        frame = run_frames(session, 1, scale);
        char filename[32];
        snprintf(filename, sizeof(filename), "diagnostic-%ux", scale);
        dump_frame(directory, filename, frame);
        printf("OpenGL %ux %ux%u: %u native cells with subpixel 3D variation, exact 2D placement and touch, state restored\n",
               scale, frame.width, frame.height, subpixel);
        rb_destroy(session);
    }
    RBSession *fresh = open_game(argv[2], argv[3], directory, 3);
    require(rb_load_state(fresh, native_state, native_length), "The OpenGL console rejected a software state before its first frame.");
    check_2d(touch, run_frames(fresh, 12, 3), 3);
    rb_destroy(fresh);
    printf("OpenGL 3x preserved the saved guest state restored before its first frame\n");

    native = open_game(argv[1], argv[3], directory, 1);
    run_frames(native, 45, 1);
    require(hardware_state && rb_load_state(native, hardware_state, hardware_length),
            "The native software core rejected an OpenGL state.");
    check_2d(touch, run_frames(native, 12, 1), 1);
    rb_destroy(native);
    free(hardware_state);
    free(native_state);
    printf("Software and OpenGL 3x restored the same guest state in both directions\n");

    for (int i = 5; i < argc; ++i) public_example(argv[2], argv[i], directory);
    free(touch_copy);
    free(idle_copy);
    return EXIT_SUCCESS;
}

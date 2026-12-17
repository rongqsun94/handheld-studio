#include "RetroBridge.h"

#include <stdio.h>
#include <stdlib.h>

int main(int argc, char **argv) {
    if (argc != 6 || argv[5][0] < '0' || argv[5][0] > '2' || argv[5][1]) {
        fprintf(stderr, "Usage: %s CORE ROM SYSTEM SAVES REVISION\n", argv[0]);
        return EXIT_FAILURE;
    }
    const unsigned revision = (unsigned)(argv[5][0] - '0');
    char error[512] = {0};
    RBSession *session = rb_create(argv[1], argv[2], argv[3], argv[4], error, sizeof(error));
    if (!session) {
        fprintf(stderr, "%s\n", error);
        return EXIT_FAILURE;
    }
    for (unsigned frame = 0; frame < 90; ++frame) {
        if (!rb_run(session)) {
            fprintf(stderr, "%s\n", rb_error(session));
            rb_destroy(session);
            return EXIT_FAILURE;
        }
    }
    const RBFrame frame = rb_frame(session);
    const bool expected_layout = frame.pixels && frame.width == 400 && frame.height == 480;
    const uint8_t *pixel = expected_layout ? frame.pixels + 360 * frame.stride + 200 * 4 : NULL;
    const bool matched = pixel && pixel[0] == 160 && pixel[1] == 48 + 64 * revision && pixel[2] == 32;
    if (!matched) {
        if (pixel) fprintf(stderr, "Observed bottom-screen RGB %u %u %u\n", pixel[0], pixel[1], pixel[2]);
        fprintf(stderr, "Expected the running 1.0.%u guest.\n", revision);
    } else {
        printf("Verified the running 1.0.%u guest from its lower screen.\n", revision);
    }
    rb_destroy(session);
    return matched ? EXIT_SUCCESS : EXIT_FAILURE;
}

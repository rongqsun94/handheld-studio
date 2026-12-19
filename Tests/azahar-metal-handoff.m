// SPDX-License-Identifier: CC0-1.0
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include "RetroBridge.h"

static void require(bool condition, const char *message) {
    if (!condition) {
        fprintf(stderr, "%s\n", message ? message : "Expected success.");
        exit(EXIT_FAILURE);
    }
}

static RBMetalFrame next_metal(RBSession *session, uint64_t sequence) {
    for (unsigned attempt = 0; attempt < 120; ++attempt) {
        require(rb_run(session), rb_error(session));
        RBMetalFrame frame = rb_acquire_metal_frame(session);
        if (frame.lease && frame.sequence != sequence) return frame;
        rb_release_metal_frame(frame.lease);
    }
    require(false, "The 3DS guest did not deliver a Metal frame.");
    return (RBMetalFrame){0};
}

static NSData *copy_with_metal(RBMetalFrame frame) {
    id<MTLTexture> source = (__bridge id<MTLTexture>)frame.texture;
    id<MTLSharedEvent> ready = (__bridge id<MTLSharedEvent>)frame.readyEvent;
    require(source.width == frame.width && source.height == frame.height && ready, "Missing exported Metal objects.");
    MTLTextureDescriptor *descriptor = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:source.pixelFormat
        width:source.width height:source.height mipmapped:NO];
    descriptor.storageMode = MTLStorageModeShared;
    id<MTLTexture> result = [source.device newTextureWithDescriptor:descriptor];
    id<MTLCommandQueue> queue = [source.device newCommandQueue];
    id<MTLCommandBuffer> command = [queue commandBuffer];
    require(result && command, "Could not stage the exported Metal frame for comparison.");
    [command encodeWaitForEvent:ready value:frame.readyValue];
    id<MTLBlitCommandEncoder> blit = [command blitCommandEncoder];
    require(blit != nil, "Could not encode the Metal-side texture read.");
    [blit copyFromTexture:source sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0)
               sourceSize:MTLSizeMake(source.width, source.height, 1) toTexture:result destinationSlice:0
         destinationLevel:0 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [blit endEncoding];
    [command commit];
    [command waitUntilCompleted];
    require(command.status == MTLCommandBufferStatusCompleted, "Metal did not consume the exported texture.");

    const size_t stride = frame.width * 4;
    NSMutableData *bytes = [NSMutableData dataWithLength:stride * frame.height];
    [result getBytes:bytes.mutableBytes bytesPerRow:stride fromRegion:MTLRegionMake2D(0, 0, source.width, source.height)
           mipmapLevel:0];
    if (source.pixelFormat == MTLPixelFormatBGRA8Unorm) {
        uint8_t *rgba = bytes.mutableBytes;
        for (size_t index = 0; index < bytes.length; index += 4) {
            const uint8_t blue = rgba[index];
            rgba[index] = rgba[index + 2];
            rgba[index + 2] = blue;
        }
    } else require(source.pixelFormat == MTLPixelFormatRGBA8Unorm, "Unexpected exported pixel format.");
    if (frame.bottomLeftOrigin) {
        NSMutableData *flipped = [NSMutableData dataWithLength:bytes.length];
        for (unsigned y = 0; y < frame.height; ++y) {
            memcpy((uint8_t *)flipped.mutableBytes + y * stride,
                   (const uint8_t *)bytes.bytes + (frame.height - 1 - y) * stride, stride);
        }
        return flipped;
    }
    return bytes;
}

static void check_raster_launch(RBSession *session, const char *error, unsigned width, unsigned height) {
    require(session != NULL, error);
    require(!rb_set_vulkan_metal_delivery(session, true), "A raster launch unexpectedly negotiated Metal delivery.");
    RBFrame frame = {0};
    for (unsigned attempt = 0; attempt < 120 && !frame.pixels; ++attempt) {
        require(rb_run(session), rb_error(session));
        frame = rb_frame(session);
    }
    require(frame.pixels && frame.width == width && frame.height == height && !rb_acquire_metal_frame(session).lease,
            "The raster launch did not deliver a correctly sized CPU frame.");
    rb_destroy(session);
}

static void check_launch_policy(char *argv[], RBMetalFrame foreign) {
    char error[1024];
    RBSession *session = rb_create_3ds_with_textures(argv[1], argv[3], argv[4], argv[5], argv[2], 1,
                                                     true, false, error, sizeof error);
    check_raster_launch(session, error, 400, 480);

    require(setenv("HANDHELD_METAL_DISPLAY", "1", 1) == 0, "Could not set the legacy Metal opt-in.");
    session = rb_create_3ds_with_presentation(argv[1], argv[3], argv[4], argv[5], argv[2], 3,
                                               false, false, false, error, sizeof error);
    check_raster_launch(session, error, 1200, 1440);

    session = rb_create_3ds_high_resolution(argv[1], argv[3], argv[4], argv[5], argv[2], 3, error, sizeof error);
    require(session != NULL, error);
    require(rb_set_vulkan_metal_delivery(session, true), "The legacy environment opt-in lost Metal negotiation.");
    RBMetalFrame frame = next_metal(session, 0);
    NSMutableData *pixels = [NSMutableData dataWithLength:(size_t)foreign.width * foreign.height * 4];
    require(!rb_read_retained_metal_frame(session, foreign.lease, pixels.mutableBytes, pixels.length),
            "A new session accepted a retained frame from a closed session.");
    rb_release_metal_frame(frame.lease);
    rb_destroy(session);
    puts("PASS explicit raster overrides legacy opt-in, while legacy launch preserves 1× raster and opt-in sharing.");
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        require(argc == 6, "Usage: check CORE MOLTENVK STEREO_ROM SYSTEM SAVES");
        require(unsetenv("HANDHELD_METAL_DISPLAY") == 0, "Could not clear the legacy Metal opt-in.");
        char error[1024];
        RBSession *session = rb_create_3ds_with_presentation(argv[1], argv[3], argv[4], argv[5], argv[2], 3,
                                                            false, false, true, error, sizeof error);
        require(session != NULL, error);
        require(rb_set_vulkan_metal_delivery(session, true), "Vulkan did not negotiate Metal objects and timeline events.");

        RBMetalFrame first = next_metal(session, 0);
        require(first.width == 1200 && first.height == 1440, "Unexpected guest frame size.");
        NSData *firstImage = copy_with_metal(first);
        RBFrame firstCPU = rb_frame(session);
        require(firstCPU.pixels && firstCPU.sequence == first.sequence &&
                [firstImage isEqualToData:[NSData dataWithBytes:firstCPU.pixels length:firstCPU.stride * firstCPU.height]],
                "Lazy CPU pixels did not match the consumer Metal texture.");

        const unsigned markerX = 67, markerY = 77;
        rb_set_input(session, 0, (int16_t)(((markerX + 0.5) / 320.0 * 2 - 1) * 32764 * 320.0 / 400),
                     (int16_t)(50 + (markerY + 0.5) / 240.0 * 32714), true);
        RBMetalFrame second = next_metal(session, first.sequence);
        RBMetalFrame third = next_metal(session, second.sequence);
        require(first.texture != second.texture && first.texture != third.texture && second.texture != third.texture,
                "A leased texture was reused.");
        NSMutableData *heldCPU = [NSMutableData dataWithLength:firstImage.length];
        uint8_t *heldPixels = heldCPU.mutableBytes;
        memset(heldPixels, 0xD5, heldCPU.length);
        require(!rb_read_retained_metal_frame(session, first.lease, heldPixels, heldCPU.length - 1) &&
                heldPixels[0] == 0xD5 && heldPixels[heldCPU.length - 1] == 0xD5,
                "An undersized held-frame readback modified the destination.");
        const char invalidLease = 0;
        require(!rb_read_retained_metal_frame(session, &invalidLease, heldPixels, heldCPU.length),
                "An unknown lease was accepted.");
        require(rb_read_retained_metal_frame(session, first.lease, heldPixels, heldCPU.length) &&
                [firstImage isEqualToData:heldCPU], "Held RGBA readback changed after a newer frame.");
        require(rb_run(session), rb_error(session));
        RBMetalFrame overflow = rb_acquire_metal_frame(session);
        require(!overflow.lease && rb_frame(session).pixels, "An exhausted Metal ring did not deliver a CPU fallback.");
        require([firstImage isEqualToData:copy_with_metal(first)], "A leased texture was overwritten by ring fallback.");
        rb_release_metal_frame(second.lease);
        rb_release_metal_frame(third.lease);

        RBMetalFrame resumed = next_metal(session, third.sequence);
        NSData *retained = copy_with_metal(resumed);
        const size_t marker = (((240 + markerY) * 3 + 1) * resumed.width + (40 + markerX) * 3 + 1) * 4;
        const uint8_t *pixels = retained.bytes;
        require(abs(pixels[marker] - 80) <= 3 && abs(pixels[marker + 1] - 217) <= 3 && abs(pixels[marker + 2] - 150) <= 3,
                "The real guest touch marker did not reach the Metal texture.");
        require(![firstImage isEqualToData:retained], "The newer touch frame should differ from the initial picture.");
        require(rb_read_retained_metal_frame(session, first.lease, heldPixels, heldCPU.length) &&
                [firstImage isEqualToData:heldCPU], "Held RGBA readback returned the newer touch frame.");
        rb_release_metal_frame(first.lease);
        RBMetalFrame companion = next_metal(session, resumed.sequence);
        require(companion.texture != resumed.texture, "The two retained textures must occupy separate slots.");
        NSData *companionImage = copy_with_metal(companion);
        require(rb_set_vulkan_metal_delivery(session, false), "Switching to CPU delivery failed.");
        RBFrame disabledCPU = {0};
        for (unsigned index = 0; index < 24; ++index) {
            require(rb_run(session), rb_error(session));
            disabledCPU = rb_frame(session);
            require(!rb_acquire_metal_frame(session).lease && disabledCPU.pixels,
                    "The capture simulation did not deliver CPU pixels.");
        }
        require(disabledCPU.sequence > companion.sequence,
                "A CPU-only consumer did not advance after disabling Metal delivery.");
        require(rb_read_retained_metal_frame(session, resumed.lease, heldPixels, heldCPU.length) &&
                [retained isEqualToData:heldCPU], "Held RGBA readback failed after switching to CPU delivery.");
        require(rb_set_vulkan_metal_delivery(session, true), "Could not restore Metal delivery after capture.");
        RBMetalFrame recovered = next_metal(session, disabledCPU.sequence);
        require(recovered.texture != resumed.texture && recovered.texture != companion.texture,
                "Resuming Metal delivery overwrote a retained texture.");
        require([retained isEqualToData:copy_with_metal(resumed)] &&
                [companionImage isEqualToData:copy_with_metal(companion)],
                "Capture recovery changed a retained frame.");
        rb_release_metal_frame(recovered.lease);
        rb_release_metal_frame(companion.lease);
        puts("PASS Metal delivery resumed after 24 CPU frames with two older slots still retained.");
        rb_destroy(session);
        require([retained isEqualToData:copy_with_metal(resumed)], "A leased texture became invalid after closing its session.");
        puts("PASS exact RGBA readback of held textures after newer frames and CPU fallback, with buffer bounds checked.");
        check_launch_policy(argv, resumed);
        rb_release_metal_frame(resumed.lease);
        puts("PASS Vulkan 3× guest Metal handoff, lazy CPU equality, ring fallback, touch, CPU switch and retained teardown.");
    }
    return EXIT_SUCCESS;
}

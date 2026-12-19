#ifndef HANDHELD_STUDIO_RETRO_VK_H
#define HANDHELD_STUDIO_RETRO_VK_H

#include "vendor/libretro.h"
#include "RetroBridge.h"

typedef struct RBVK RBVK;

/* The owner keeps the core loaded until after the negotiated device is destroyed. */
RBVK *rb_vk_create(const char *libraryPath, bool preferMetal, char *error, size_t capacity);
void rb_vk_destroy(RBVK *vk);
bool rb_vk_negotiate(RBVK *vk, const struct retro_hw_render_context_negotiation_interface *negotiation);
bool rb_vk_initialize(RBVK *vk);
const struct retro_hw_render_interface *rb_vk_interface(RBVK *vk);
retro_proc_address_t rb_vk_proc_address(RBVK *vk, const char *symbol);
const char *rb_vk_error(const RBVK *vk);

bool rb_vk_set_metal_delivery(RBVK *vk, bool enabled);
/* Called from video_refresh while the core's image is valid. CPU rows are top-down RGBA. */
bool rb_vk_submit_frame(RBVK *vk, unsigned width, unsigned height, bool bottomLeftOrigin, uint8_t *rgba,
                        bool *metal);
RBMetalFrame rb_vk_acquire_metal_frame(RBVK *vk, uint64_t sequence);
void rb_vk_release_metal_frame(void *lease);
bool rb_vk_read_metal_frame(RBVK *vk, uint8_t *rgba, size_t capacity);
bool rb_vk_read_retained_metal_frame(RBVK *vk, const void *lease, uint8_t *rgba, size_t capacity);

#endif

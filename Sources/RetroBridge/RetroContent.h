#ifndef RETRO_CONTENT_H
#define RETRO_CONTENT_H

#include "vendor/libretro.h"

enum RBContentSlot {
    RB_CONTENT_PRIMARY,
    RB_CONTENT_SECONDARY,
    RB_CONTENT_GBA_SAVE,
    RB_CONTENT_SLOT_COUNT,
};

/* The paths and mapped data stay valid while libretro can use this contiguous array. */
struct RBContent {
    struct retro_game_info games[RB_CONTENT_SLOT_COUNT];
};

enum RBContentPreparation {
    RB_CONTENT_READY,
    RB_CONTENT_OPEN_FAILED,
    RB_CONTENT_INVALID_FILE,
    RB_CONTENT_MAP_FAILED,
};

enum RBGameBoyHeader {
    RB_GB_HEADER_INCOMPLETE,
    RB_GB_HEADER_MONOCHROME,
    RB_GB_HEADER_COLOR_COMPATIBLE,
    RB_GB_HEADER_COLOR_ONLY,
};

__attribute__((visibility("hidden"))) bool rb_content_copy_paths(
    struct RBContent *content, const char *primary, const char *secondary, const char *gbaSave);
__attribute__((visibility("hidden"))) enum RBContentPreparation rb_content_prepare(
    struct RBContent *content, enum RBContentSlot slot, bool needFullpath, int *systemError);
__attribute__((visibility("hidden"))) enum RBGameBoyHeader rb_content_game_boy_header(
    const struct RBContent *content, enum RBContentSlot slot);
__attribute__((visibility("hidden"))) void rb_content_release(struct RBContent *content);

#endif

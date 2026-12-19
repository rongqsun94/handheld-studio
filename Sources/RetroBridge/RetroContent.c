#include "RetroContent.h"

#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

bool rb_content_copy_paths(struct RBContent *content, const char *primary, const char *secondary,
                           const char *gbaSave) {
    content->games[RB_CONTENT_PRIMARY].path = strdup(primary);
    content->games[RB_CONTENT_SECONDARY].path = secondary ? strdup(secondary) : NULL;
    content->games[RB_CONTENT_GBA_SAVE].path = gbaSave ? strdup(gbaSave) : NULL;
    return content->games[RB_CONTENT_PRIMARY].path &&
        (!secondary || content->games[RB_CONTENT_SECONDARY].path) &&
        (!gbaSave || content->games[RB_CONTENT_GBA_SAVE].path);
}

enum RBContentPreparation rb_content_prepare(struct RBContent *content, enum RBContentSlot slot,
                                              bool needFullpath, int *systemError) {
    struct retro_game_info *game = &content->games[slot];
    *systemError = 0;
    const int file = open(game->path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    if (file < 0) {
        *systemError = errno;
        return RB_CONTENT_OPEN_FAILED;
    }

    struct stat metadata;
    const int statResult = fstat(file, &metadata);
    if (statResult < 0 || !S_ISREG(metadata.st_mode) || metadata.st_size <= 0 ||
        (uintmax_t)metadata.st_size > SIZE_MAX) {
        *systemError = statResult < 0 ? errno : 0;
        close(file);
        return RB_CONTENT_INVALID_FILE;
    }

    // Linked and Slot-2 cartridges use mapped ROMs. Their optional working save stays path-only.
    const bool pathOnly = slot == RB_CONTENT_GBA_SAVE ||
        (slot == RB_CONTENT_PRIMARY && needFullpath && !content->games[RB_CONTENT_SECONDARY].path);
    if (!pathOnly) {
        const size_t size = (size_t)metadata.st_size;
        void *mapping = mmap(NULL, size, PROT_READ, MAP_PRIVATE, file, 0);
        if (mapping == MAP_FAILED) {
            *systemError = errno;
            close(file);
            return RB_CONTENT_MAP_FAILED;
        }
        game->data = mapping;
        game->size = size;
    }
    close(file);
    return RB_CONTENT_READY;
}

enum RBGameBoyHeader rb_content_game_boy_header(const struct RBContent *content, enum RBContentSlot slot) {
    const struct retro_game_info *game = &content->games[slot];
    const uint8_t *rom = game->data;
    if (!rom || game->size < 0x150) return RB_GB_HEADER_INCOMPLETE;
    switch (rom[0x143]) {
        case 0x80: return RB_GB_HEADER_COLOR_COMPATIBLE;
        case 0xc0: return RB_GB_HEADER_COLOR_ONLY;
        default: return RB_GB_HEADER_MONOCHROME;
    }
}

void rb_content_release(struct RBContent *content) {
    for (size_t slot = 0; slot < RB_CONTENT_SLOT_COUNT; ++slot) {
        struct retro_game_info *game = &content->games[slot];
        if (game->data) munmap((void *)game->data, game->size);
        free((void *)game->path);
    }
    *content = (struct RBContent){0};
}

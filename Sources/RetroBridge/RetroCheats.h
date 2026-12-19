#ifndef HANDHELD_RETRO_CHEATS_H
#define HANDHELD_RETRO_CHEATS_H

#include <stdbool.h>

struct RBSession;

#define RB_MAX_CHEAT_LENGTH 4096
#define RB_NORMALIZED_CHEAT_CAPACITY (2 * RB_MAX_CHEAT_LENGTH + 1)

enum RBCheatFormat {
    RB_CHEAT_NONE,
    RB_CHEAT_GB,
    RB_CHEAT_GBA,
    RB_CHEAT_DS,
    RB_CHEAT_3DS,
};

bool rb_normalize_cheat(enum RBCheatFormat format, const char *code, char *normalized);
__attribute__((visibility("hidden"))) enum RBCheatFormat rb_session_cheat_format(const struct RBSession *session,
    const char *coreName);

#endif

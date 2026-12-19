#include "RetroCheats.h"
#include "RetroSession.h"

#include <string.h>

/* Normalize GB/GBA/DS codes and the text passed to Azahar's Gateway validator. */
static const char cheatSeparators[] = " \t\r\n\v\f+";
static const char cheatHexDigits[] = "0123456789abcdefABCDEF";

static bool valid_gb_cheat(const char *start, size_t length) {
    if (length == 8) {
        return strspn(start, cheatHexDigits) == 8;
    }
    if (length != 7 && length != 11) {
        return false;
    }
    return strspn(start, cheatHexDigits) == 3 && start[3] == '-' &&
           strspn(start + 4, cheatHexDigits) == 3 &&
           (length == 7 || (start[7] == '-' && strspn(start + 8, cheatHexDigits) == 3));
}

bool rb_normalize_cheat(enum RBCheatFormat format, const char *code, char *normalized) {
    if (!code || strnlen(code, RB_MAX_CHEAT_LENGTH + 1) > RB_MAX_CHEAT_LENGTH) {
        return false;
    }
    const bool gateway = format == RB_CHEAT_3DS;
    char *output = normalized;
    code += strspn(code, cheatSeparators);
    while (*code) {
        if (output != normalized) {
            *output++ = gateway ? '\n' : '+';
        }
        size_t length = strcspn(code, cheatSeparators);
        if (format == RB_CHEAT_GB) {
            if (!valid_gb_cheat(code, length)) {
                return false;
            }
            memcpy(output, code, length);
            output += length;
            code += length;
        } else {
            if (length < 8 || strspn(code, cheatHexDigits) != length) {
                return false;
            }
            const char *value = code + 8;
            size_t valueLength = length - 8;
            if (!valueLength) {
                value += strspn(value, cheatSeparators);
                valueLength = strcspn(value, cheatSeparators);
                if (strspn(value, cheatHexDigits) != valueLength) {
                    return false;
                }
            }
            if (valueLength != 8 && (format != RB_CHEAT_GBA || valueLength != 4)) {
                return false;
            }
            memcpy(output, code, 8);
            output += 8;
            *output++ = ' ';
            memcpy(output, value, valueLength);
            output += valueLength;
            code = value + valueLength;
        }
        code += strspn(code, cheatSeparators);
    }
    *output = '\0';
    return output != normalized;
}

enum RBCheatFormat rb_session_cheat_format(const RBSession *session, const char *coreName) {
    if (!coreName || !session->core.cheat_reset || !session->core.cheat_set ||
        session->environment.link != RB_LINK_NONE || session->environment.hasGBASave) {
        return RB_CHEAT_NONE;
    }
    /* Older Azahar builds export the libretro cheat functions as no-ops. */
    if (strcmp(coreName, "Azahar") == 0) {
        const bool supportsCheats = rb_core_supports_capability(&session->core, STUDIO_CORE_CAP_3DS_CHEATS,
            rb_core_version_has_feature(session->libraryVersion, "+cheats1"));
        return supportsCheats && session->core.azahar_valid_cheat ? RB_CHEAT_3DS : RB_CHEAT_NONE;
    }
    if (strcmp(coreName, "mGBA") == 0) {
        /* The stock libretro reset drops Game Genie and GameShark ROM patch metadata without restoring bytes. */
        const bool reversible = session->core.hasManifest
            ? session->core.manifest && (session->core.manifest->capabilities & STUDIO_CORE_CAP_CHEAT_RESET)
            : rb_core_version_has_feature(session->libraryVersion, "+cheat-reset1");
        if (!reversible) {
            return RB_CHEAT_NONE;
        }
        const struct retro_game_geometry geometry = session->environment.av.geometry;
        return geometry.base_width == 240 && geometry.base_height == 160 ? RB_CHEAT_GBA : RB_CHEAT_GB;
    }
    return strcmp(coreName, "melonDS DS") == 0 ? RB_CHEAT_DS : RB_CHEAT_NONE;
}

bool rb_cheats_supported(const RBSession *session) {
    return session && session->core.loaded && !session->failed && !session->environment.shutdown && session->cheatFormat != RB_CHEAT_NONE;
}

static bool normalize_cheat(const RBSession *session, const char *code, char *normalized) {
    return rb_normalize_cheat(session->cheatFormat, code, normalized) &&
           (session->cheatFormat != RB_CHEAT_3DS || session->core.azahar_valid_cheat(normalized));
}

bool rb_cheat_code_is_valid(const RBSession *session, const char *code) {
    char normalized[RB_NORMALIZED_CHEAT_CAPACITY];
    return rb_cheats_supported(session) && normalize_cheat(session, code, normalized);
}

bool rb_clear_cheats(RBSession *session) {
    if (!rb_cheats_supported(session)) {
        return false;
    }
    rb_session_set_calling(session);
    session->core.cheat_reset();
    rb_session_set_calling(NULL);
    return true;
}

bool rb_set_cheat(RBSession *session, unsigned index, bool enabled, const char *code) {
    if (!rb_cheats_supported(session)) {
        return false;
    }
    char normalized[RB_NORMALIZED_CHEAT_CAPACITY];
    const bool remove = !enabled && session->cheatFormat == RB_CHEAT_3DS;
    if (!remove && ((!enabled && session->cheatFormat != RB_CHEAT_DS) || !normalize_cheat(session, code, normalized))) {
        return false;
    }
    rb_session_set_calling(session);
    session->core.cheat_set(index, enabled, remove ? NULL : normalized);
    rb_session_set_calling(NULL);
    return true;
}

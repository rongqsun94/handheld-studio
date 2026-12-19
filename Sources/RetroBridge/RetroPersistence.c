#include "RetroPersistence.h"
#include "RetroCore.h"
#include "RetroEnvironment.h"

#include <string.h>
#include <time.h>

void rb_initialize_mgba_rtc(const struct RBCore *core, const char *coreName) {
    /* mGBA reads this erased buffer on its first frame, after the frontend can load a real save. */
    enum { timestampOffset = 40, rtcSize = 48 };
    if (!coreName || strcmp(coreName, "mGBA") != 0 || core->get_memory_size(RETRO_MEMORY_RTC) != rtcSize) {
        return;
    }
    uint8_t *rtc = core->get_memory_data(RETRO_MEMORY_RTC);
    if (!rtc) {
        return;
    }
    for (size_t index = 0; index < rtcSize; index++) {
        if (rtc[index] != UINT8_MAX) {
            return;
        }
    }
    const time_t currentTime = time(NULL);
    if (currentTime < 0) {
        return;
    }
    memset(rtc, 0, timestampOffset);
    uint64_t timestamp = (uint64_t)currentTime;
    for (size_t index = timestampOffset; index < rtcSize; index++) {
        rtc[index] = (uint8_t)timestamp;
        timestamp >>= 8;
    }
}

static size_t state_size(RBSession *session, const struct RBPersistence *storage) {
    struct RBStateCache *snapshots = storage->snapshots;
    if (snapshots->sizePreparesSnapshot && snapshots->preparedSize) {
        return snapshots->preparedSize;
    }
    void *previous;
    if (!rb_session_enter_graphics(session, &previous)) return 0;
    rb_session_set_calling(session);
    const size_t size = storage->core->serialize_size();
    rb_session_set_calling(NULL);
    rb_session_leave_graphics(session, previous);
    if (snapshots->sizePreparesSnapshot) {
        snapshots->preparedSize = size;
    }
    return size;
}

size_t rb_state_size(RBSession *session) {
    struct RBPersistence storage;
    if (!rb_session_persistence(session, &storage) || !storage.snapshots->supported) {
        return 0;
    }
    return state_size(session, &storage);
}

bool rb_save_state(RBSession *session, void *buffer, size_t size) {
    struct RBPersistence storage;
    if (!buffer || !size || !rb_session_persistence(session, &storage) || !storage.snapshots->supported) {
        return false;
    }
    const size_t required = state_size(session, &storage);
    if (!required || size < required) {
        return false;
    }
    void *previous;
    if (!rb_session_enter_graphics(session, &previous)) return false;
    rb_session_set_calling(session);
    const bool result = storage.core->serialize(buffer, size);
    rb_session_set_calling(NULL);
    rb_session_leave_graphics(session, previous);
    storage.snapshots->preparedSize = 0;
    return result;
}

bool rb_load_state(RBSession *session, const void *buffer, size_t size) {
    struct RBPersistence storage;
    if (!buffer || !size || !rb_session_persistence(session, &storage) || !storage.snapshots->supported) {
        return false;
    }
    void *previous;
    if (!rb_session_enter_graphics(session, &previous)) return false;
    storage.snapshots->preparedSize = 0;
    const uint64_t previousSequence = rb_session_prepare_snapshot_restore(session);
    rb_session_set_calling(session);
    const bool result = storage.core->unserialize(buffer, size);
    rb_session_set_calling(NULL);
    rb_session_leave_graphics(session, previous);
    rb_session_finish_snapshot_restore(session, previousSequence, result);
    return result;
}

static bool core_memory_id(const struct RBEnvironment *environment, unsigned id, unsigned *coreID) {
    /* SameBoy assigns separate subsystem IDs for both carts. Its RTC IDs are
     * implemented even though the subsystem advertises only the SRAM entries. */
    if (is_game_boy_pair(environment->link)) {
        static const unsigned sameBoyMemoryIDs[] = {0x100, 0x201, 0, 0x300, 0x401};
        if (id >= sizeof(sameBoyMemoryIDs) / sizeof(sameBoyMemoryIDs[0]) || !sameBoyMemoryIDs[id]) {
            return false;
        }
        *coreID = sameBoyMemoryIDs[id];
        return true;
    }
    if (id <= RETRO_MEMORY_SYSTEM_RAM) {
        *coreID = id;
        return true;
    }
    if (id == 3 && environment->hasSecondSaveMemory) {
        *coreID = environment->secondSaveMemory;
        return true;
    }
    return false;
}

static size_t core_memory_size(RBSession *session, const struct RBCore *core, unsigned coreID) {
    rb_session_set_calling(session);
    const size_t size = core->get_memory_size(coreID);
    const void *memory = size > 0 ? core->get_memory_data(coreID) : NULL;
    rb_session_set_calling(NULL);
    return memory ? size : 0;
}

size_t rb_memory_size(RBSession *session, unsigned id) {
    struct RBPersistence storage;
    unsigned coreID;
    if (!rb_session_persistence(session, &storage) || !core_memory_id(storage.environment, id, &coreID)) {
        return 0;
    }
    return core_memory_size(session, storage.core, coreID);
}

bool rb_read_memory(RBSession *session, unsigned id, void *buffer, size_t size) {
    struct RBPersistence storage;
    unsigned coreID;
    if (!buffer || !size || !rb_session_persistence(session, &storage) ||
        !core_memory_id(storage.environment, id, &coreID) || size != core_memory_size(session, storage.core, coreID)) {
        return false;
    }
    rb_session_set_calling(session);
    const void *memory = storage.core->get_memory_data(coreID);
    if (memory) {
        memcpy(buffer, memory, size);
    }
    rb_session_set_calling(NULL);
    return memory != NULL;
}

bool rb_write_memory(RBSession *session, unsigned id, const void *buffer, size_t size) {
    struct RBPersistence storage;
    unsigned coreID;
    if (id == RETRO_MEMORY_SYSTEM_RAM || !buffer || !size || !rb_session_persistence(session, &storage) ||
        !core_memory_id(storage.environment, id, &coreID) || size != core_memory_size(session, storage.core, coreID)) {
        return false;
    }
    rb_session_set_calling(session);
    void *memory = storage.core->get_memory_data(coreID);
    if (memory) {
        memcpy(memory, buffer, size);
        storage.snapshots->preparedSize = 0;
    }
    rb_session_set_calling(NULL);
    return memory != NULL;
}

bool rb_load_gba_rtc(RBSession *session, const uint8_t *bytes, size_t size) {
    return rb_load_gba_rtc_for_player(session, 0, bytes, size);
}

bool rb_load_gba_rtc_for_player(RBSession *session, unsigned player, const uint8_t *bytes, size_t size) {
    struct RBPersistence storage;
    if (player > 1 || !rb_session_persistence(session, &storage)) {
        return false;
    }
    const bool paired = is_game_boy_advance_pair(storage.environment->link);
    if (paired && !rb_core_allows_gba_link_rtc(storage.core)) return false;
    rb_session_set_calling(session);
    bool loaded = false;
    if (paired && storage.core->mgba_load_gba_link_rtc) {
        loaded = storage.core->mgba_load_gba_link_rtc(player, bytes, size);
    } else if (player == 0 && storage.core->mgba_load_gba_rtc) {
        loaded = storage.core->mgba_load_gba_rtc(bytes, size);
    }
    if (loaded) {
        storage.snapshots->preparedSize = 0;
    }
    rb_session_set_calling(NULL);
    return loaded;
}

bool rb_save_gba_rtc(RBSession *session, void *bytes, size_t size) {
    return rb_save_gba_rtc_for_player(session, 0, bytes, size);
}

bool rb_save_gba_rtc_for_player(RBSession *session, unsigned player, void *bytes, size_t size) {
    struct RBPersistence storage;
    if (player > 1 || !bytes || !rb_session_persistence(session, &storage)) {
        return false;
    }
    const bool paired = is_game_boy_advance_pair(storage.environment->link);
    if (paired && !rb_core_allows_gba_link_rtc(storage.core)) return false;
    rb_session_set_calling(session);
    bool saved = false;
    if (paired && storage.core->mgba_save_gba_link_rtc) {
        saved = storage.core->mgba_save_gba_link_rtc(player, bytes, size);
    } else if (player == 0 && storage.core->mgba_save_gba_rtc) {
        saved = storage.core->mgba_save_gba_rtc(bytes, size);
    }
    rb_session_set_calling(NULL);
    return saved;
}

#ifndef RETRO_PERSISTENCE_H
#define RETRO_PERSISTENCE_H

#include "RetroBridge.h"

struct RBCore;
struct RBEnvironment;

struct RBStateCache {
    bool supported;
    bool sizePreparesSnapshot;
    size_t preparedSize;
};

struct RBPersistence {
    const struct RBCore *core;
    const struct RBEnvironment *environment;
    struct RBStateCache *snapshots;
};

/* Borrow the loaded core and its storage settings on the session's owning thread. */
__attribute__((visibility("hidden"))) bool rb_session_persistence(RBSession *session, struct RBPersistence *storage);
__attribute__((visibility("hidden"))) void rb_session_set_calling(RBSession *session);
__attribute__((visibility("hidden"))) bool rb_session_enter_graphics(RBSession *session, void **previous);
__attribute__((visibility("hidden"))) void rb_session_leave_graphics(RBSession *session, void *previous);
__attribute__((visibility("hidden"))) uint64_t rb_session_prepare_snapshot_restore(RBSession *session);
__attribute__((visibility("hidden"))) void rb_session_finish_snapshot_restore(RBSession *session, uint64_t sequence, bool restored);

/* May be called during launch while the core is already selected for callbacks. */
__attribute__((visibility("hidden"))) void rb_initialize_mgba_rtc(const struct RBCore *core, const char *coreName);

#endif

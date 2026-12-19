#if defined(HAVE_OPENGL) || defined(HAVE_OPENGLES) || defined(ENABLE_JIT) || defined(HAVE_JIT)
#error "The legacy melonDS Slot-2 build must use the software renderer and interpreter."
#endif

#define STUDIO_LEGACY_DS_EXTRA_CAPABILITIES STUDIO_CORE_CAP_DS_SLOT2_SRAM
#define STUDIO_LEGACY_DS_STATE_FORMAT NULL
#include "melonds-legacy.h"

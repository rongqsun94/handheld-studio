#if !defined(HAVE_OPENGL) || defined(HAVE_OPENGLES) || defined(ENABLE_JIT) || defined(HAVE_JIT)
#error "The legacy melonDS OpenGL build must use desktop OpenGL and the interpreter."
#endif

#define STUDIO_LEGACY_DS_EXTRA_CAPABILITIES \
    (STUDIO_CORE_CAP_DS_SLOT2_SRAM | STUDIO_CORE_CAP_DS_OPENGL | STUDIO_CORE_CAP_DS_OPENGL_STATE)
#define STUDIO_LEGACY_DS_STATE_FORMAT "melonds-16f127d/v1"
#include "melonds-legacy.h"

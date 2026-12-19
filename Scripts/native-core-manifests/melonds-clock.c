#if !defined(HAVE_OPENGL) || defined(HAVE_OPENGLES) || !defined(ENABLE_JIT)
#error "The legacy melonDS clock build must retain its original renderer and JIT settings."
#endif

/* This build lacks the OpenGL restore patch required by Studio's HD mode. */
#define STUDIO_LEGACY_DS_EXTRA_CAPABILITIES STUDIO_CORE_CAP_DS_JIT
#define STUDIO_LEGACY_DS_STATE_FORMAT "melonds-16f127d/v1"
#include "melonds-legacy.h"

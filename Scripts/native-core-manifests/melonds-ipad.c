#if defined(HAVE_OPENGL) || defined(HAVE_OPENGLES) || defined(ENABLE_JIT) || defined(HAVE_JIT)
#error "The iPad melonDS manifest describes a software-rendered interpreter build."
#endif

#define STUDIO_IPAD_CAPABILITIES (STUDIO_CORE_CAP_DS_HOST_CLOCK | STUDIO_CORE_CAP_DS_SECURE_AREA)
#define STUDIO_IPAD_STATE_FORMAT "melonds-16f127d-ipad/v1"
#include "ipad-manifest.h"

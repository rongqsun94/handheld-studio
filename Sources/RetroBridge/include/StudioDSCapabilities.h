#ifndef HANDHELD_STUDIO_CORE_DS_CAPABILITIES_H
#define HANDHELD_STUDIO_CORE_DS_CAPABILITIES_H

#include <stdint.h>

/* Continue the capability bit assignments after StudioGBACapabilities.h. */
#define STUDIO_CORE_CAP_DS_LOCAL_LINK  (UINT64_C(1) << 25)
#define STUDIO_CORE_CAP_DS_INFRARED    (UINT64_C(1) << 26)
#define STUDIO_CORE_CAP_DS_NATIVE_MENU (UINT64_C(1) << 27)

#endif

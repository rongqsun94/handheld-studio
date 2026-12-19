#include "RetroEnvironment.h"
#include "RetroSession.h"
#include "Studio3DSFrameAtlas.h"
#include "RetroCore.h"
#include "RetroDSWiFi.h"
#include "RetroInput.h"
#include "RetroPeripherals.h"
#ifdef HANDHELD_NATIVE_VULKAN
#include "RetroVK.h"
#endif
#ifdef __APPLE__
#include <TargetConditionals.h>
#endif
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static struct RBOption *find_option(struct RBEnvironment *environment, const char *key) {
    if (!key) {
        return NULL;
    }
    for (size_t index = 0; index < environment->optionCount; index++) {
        if (strcmp(environment->options[index].key, key) == 0) {
            return &environment->options[index];
        }
    }
    return NULL;
}

static bool set_option(struct RBEnvironment *environment, const char *key, const char *value, size_t length, bool overwrite) {
    if (!key || !value || length == 0) {
        return false;
    }
    struct RBOption *option = find_option(environment, key);
    if (option && !overwrite) {
        return true;
    }
    if (!option && environment->optionCount == RB_MAX_OPTIONS) {
        return false;
    }
    char *newValue = strndup(value, length);
    if (!newValue) {
        return false;
    }
    if (!option) {
        char *newKey = strdup(key);
        if (!newKey) {
            free(newValue);
            return false;
        }
        option = &environment->options[environment->optionCount++];
        option->key = newKey;
    }
    free(option->value);
    option->value = newValue;
    return true;
}

bool rb_environment_seed_option(struct RBEnvironment *environment, const char *key, const char *value) {
    return set_option(environment, key, value, strlen(value), false);
}

void rb_environment_destroy_options(struct RBEnvironment *environment) {
    for (size_t index = 0; index < environment->optionCount; index++) {
        free(environment->options[index].key);
        free(environment->options[index].value);
    }
}

static void register_legacy_options(struct RBEnvironment *environment, const struct retro_variable *variables) {
    for (const struct retro_variable *option = variables; option && option->key; option++) {
        const char *values = option->value ? strchr(option->value, ';') : NULL;
        if (!values) {
            continue;
        }
        values += 1;
        values += strspn(values, " \t");
        set_option(environment, option->key, values, strcspn(values, "|"), false);
    }
}

static void register_v1_options(struct RBEnvironment *environment, const struct retro_core_option_definition *definitions) {
    for (const struct retro_core_option_definition *option = definitions; option && option->key; option++) {
        const char *value = option->default_value ? option->default_value : option->values[0].value;
        if (value) {
            set_option(environment, option->key, value, strlen(value), false);
        }
    }
}

static void register_v2_options(struct RBEnvironment *environment, const struct retro_core_options_v2 *options) {
    if (!options) {
        return;
    }
    for (const struct retro_core_option_v2_definition *option = options->definitions; option && option->key; option++) {
        const char *value = option->default_value ? option->default_value : option->values[0].value;
        if (value) {
            set_option(environment, option->key, value, strlen(value), false);
        }
    }
}

static retro_microphone_t *RETRO_CALLCONV microphone_open(const retro_microphone_params_t *params) {
    (void)params;
    struct RBEnvironment *environment = rb_current_environment();
    return environment && environment->melonDS ? rb_mic_open(environment->microphone) : NULL;
}

static const char *option_value(struct RBEnvironment *environment, const char *key) {
    if (strcmp(key, "citra_graphics_api") == 0) {
        return environment->threeDSResolution ? "Vulkan" : "Software";
    }
    if (environment->threeDSResolution) {
        static const char *const resolutions[] = {"", "1", "2", "3"};
        if (strcmp(key, "citra_resolution_factor") == 0) return resolutions[environment->threeDSResolution];
        if (strcmp(key, "citra_layout_option") == 0) return "default";
        if (strcmp(key, "citra_custom_textures") == 0) return environment->threeDSReplaceTextures ? "enabled" : "disabled";
        if (strcmp(key, "citra_dump_textures") == 0) return environment->threeDSDumpTextures ? "enabled" : "disabled";
    }
    if (environment->core->stereoSupported) {
        if (strcmp(key, "citra_render_3d") == 0) {
            switch (environment->threeDSStereoMode) {
                case RB_3DS_STEREO_ANAGLYPH: return "anaglyph";
                case RB_3DS_STEREO_SIDE_BY_SIDE: return "side-by-side-full";
                case RB_3DS_STEREO_OFF: return "off";
            }
        }
        if (strcmp(key, "citra_factor_3d") == 0) {
            return environment->threeDSStereoMode == RB_3DS_STEREO_OFF ? "0" : environment->threeDSStereoDepth;
        }
    }
    if (environment->dsBoot != RB_DS_BOOT_DEFAULT) {
        const bool receiver = environment->dsBoot == RB_DS_BOOT_TRANSFER_RECEIVER;
        if (strcmp(key, "melonds_console_mode") == 0) return "ds";
        if (strcmp(key, "melonds_boot_mode") == 0) return receiver ? "native" : "direct";
        if (receiver && strcmp(key, "melonds_sysfile_mode") == 0) return "native";
        if (receiver && strcmp(key, "handheld_studio_ds_menu_required") == 0) return "enabled";
    }
    if (strcmp(key, "melonds_screen_layout1") == 0) {
        return environment->horizontal ? "left-right" : "top-bottom";
    }
    if (strcmp(key, "melonds_touch_mode") == 0) {
        return "touch";
    }
    if (strcmp(key, "melonds_mic_input") == 0) {
        return "microphone";
    }
    if (strcmp(key, "melonds_mic_input_active") == 0) {
        return "hold";
    }
    if (environment->dsInterpreter && strcmp(key, "melonds_jit_enable") == 0) {
        return "disabled";
    }
#if defined(TARGET_OS_IOS) && TARGET_OS_IOS
    if (environment->melonDS && strcmp(key, "melonds_network_mode") == 0) {
        return "disabled";
    }
#endif
    if (environment->dsWiFi->socket >= 0) {
        if (strcmp(key, "melonds_mac_address_mode") == 0) {
            return environment->dsWiFi->player == 0 ? "00:08:BF:48:53:01" : "00:08:BF:48:53:02";
        }
        if (strcmp(key, "melonds_network_mode") == 0) {
            return "disabled";
        }
    }
    if (environment->hasSecondaryROM && environment->link == RB_LINK_NONE && strcmp(key, "melonds_console_mode") == 0) {
        return "ds";
    }
    if (is_game_boy_advance_pair(environment->link)) {
        if (strcmp(key, "splitscreen_audio") == 0) {
            return "mixed";
        }
        if (strcmp(key, "splitscreen_link_mode") == 0) {
            return environment->link == RB_LINK_GBA_WIRELESS ? "wireless" : "cable";
        }
    }
    if (is_game_boy_pair(environment->link)) {
        if (strcmp(key, "sameboy_link") == 0) {
            return environment->link == RB_LINK_GBC_INFRARED ? "infrared" : "enabled";
        }
        if (strcmp(key, "sameboy_screen_layout") == 0) {
            return "left-right";
        }
        if (strcmp(key, "sameboy_audio_output") == 0) {
            return "Mix Both";
        }
    }
    if (strcmp(key, "melonds_render_mode") == 0) {
        return environment->dsResolution > 1 ? "opengl" : "software";
    }
    if (environment->dsResolution > 1) {
        static const char *const resolutions[] = {"", "1", "2", "3", "4"};
        if (strcmp(key, "melonds_opengl_resolution") == 0) return resolutions[environment->dsResolution];
        if (strcmp(key, "melonds_opengl_filtering") == 0) return "nearest";
    }
    if (strcmp(key, "melonds_screen_gap") == 0) {
        return "0";
    }
    if (strcmp(key, "melonds_show_cursor") == 0) {
        return "disabled";
    }
    struct RBOption *option = find_option(environment, key);
    return option ? option->value : NULL;
}

static bool RETRO_CALLCONV set_sensor_state(unsigned port, enum retro_sensor_action action, unsigned rate) {
    (void)rate;
    struct RBEnvironment *environment = rb_current_environment();
    return environment && rb_input_set_sensor_state(environment->input, port, action);
}

static float RETRO_CALLCONV get_sensor_input(unsigned port, unsigned id) {
    struct RBEnvironment *environment = rb_current_environment();
    return environment ? rb_input_read_sensor(environment->input, port, id) : 0;
}

bool RETRO_CALLCONV rb_environment_dispatch(unsigned command, void *data) {
    struct RBEnvironment *environment = rb_current_environment();
    if (!environment) {
        return false;
    }
    switch (command) {
        case STUDIO_ENVIRONMENT_SUBMIT_3DS_ANAGLYPH:
            return rb_video_submit_3ds_anaglyph(data);
        case RETRO_ENVIRONMENT_SHUTDOWN:
            environment->shutdown = true;
            return true;
        case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS:
            return true;
        case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
        case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
        case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO:
        case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY:
            return true;
        case RETRO_ENVIRONMENT_SET_HW_RENDER:
            return rb_environment_request_hardware(data);
        case RETRO_ENVIRONMENT_GET_VFS_INTERFACE:
            return false;
        default:
            break;
    }
    if (!data) {
        return false;
    }
    switch (command) {
#if defined(HANDHELD_NATIVE_OPENGL) || defined(HANDHELD_NATIVE_VULKAN)
        case RETRO_ENVIRONMENT_GET_PREFERRED_HW_RENDER:
#ifdef HANDHELD_NATIVE_VULKAN
            if (rb_environment_vulkan()) {
                *(enum retro_hw_context_type *)data = RETRO_HW_CONTEXT_VULKAN;
                return true;
            }
#endif
#ifdef HANDHELD_NATIVE_OPENGL
            if (environment->dsResolution > 1) {
                *(enum retro_hw_context_type *)data = RETRO_HW_CONTEXT_OPENGL_CORE;
                return true;
            }
#endif
            return false;
#endif
#ifdef HANDHELD_NATIVE_VULKAN
        case RETRO_ENVIRONMENT_GET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_SUPPORT: {
            if (!rb_environment_vulkan()) return false;
            struct retro_hw_render_context_negotiation_interface *negotiation = data;
            negotiation->interface_version =
                negotiation->interface_type == RETRO_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE_VULKAN ? 2 : 0;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE: {
            RBVK *vulkan = rb_environment_vulkan();
            return vulkan && rb_vk_negotiate(vulkan, data);
        }
        case RETRO_ENVIRONMENT_GET_HW_RENDER_INTERFACE: {
            RBVK *vulkan = rb_environment_vulkan();
            if (!vulkan) return false;
            const struct retro_hw_render_interface *interface = rb_vk_interface(vulkan);
            *(const struct retro_hw_render_interface **)data = interface;
            return interface != NULL;
        }
#endif
        case RETRO_ENVIRONMENT_GET_SENSOR_INTERFACE:
            if (!environment->input->motionSupported) return false;
            *(struct retro_sensor_interface *)data = (struct retro_sensor_interface){
                .set_sensor_state = set_sensor_state,
                .get_sensor_input = get_sensor_input,
            };
            return true;
        case RETRO_ENVIRONMENT_GET_MICROPHONE_INTERFACE:
            return environment->melonDS && rb_mic_get_interface(data, microphone_open);
        case RETRO_ENVIRONMENT_SET_NETPACKET_INTERFACE: {
            const struct retro_netpacket_callback *interface = data;
            if (environment->dsWiFi->socket < 0 || !interface->start || !interface->receive || !interface->stop) {
                return false;
            }
            environment->dsWiFi->callbacks = *interface;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_FASTFORWARDING_OVERRIDE:
            return environment->dsWiFi->socket >= 0;
        case RETRO_ENVIRONMENT_SET_SUBSYSTEM_INFO: {
            if (environment->hasSecondaryROM) {
                const char *wanted;
                switch (environment->link) {
                    case RB_LINK_GB:
                    case RB_LINK_GBC_INFRARED: wanted = "gb_link_2p"; break;
                    case RB_LINK_GBA:
                    case RB_LINK_GBA_WIRELESS: wanted = "gba_link_2p"; break;
                    default: wanted = environment->hasGBASave ? "gba" : "gbanosav"; break;
                }
                const unsigned count = environment->hasGBASave ? 3 : 2;
                for (const struct retro_subsystem_info *subsystem = data; subsystem->desc; subsystem++) {
                    if (subsystem->ident && strcmp(subsystem->ident, wanted) == 0 && subsystem->num_roms == count) {
                        environment->contentSubsystem = subsystem->id;
                        environment->hasContentSubsystem = true;
                        if (is_game_boy_advance_pair(environment->link) && subsystem->roms && subsystem->roms[1].memory) {
                            const struct retro_subsystem_rom_info *playerTwo = &subsystem->roms[1];
                            for (unsigned index = 0; index < playerTwo->num_memory; index++) {
                                const struct retro_subsystem_memory_info *memory = &playerTwo->memory[index];
                                if (memory->extension && strcmp(memory->extension, "sav2") == 0) {
                                    environment->secondSaveMemory = memory->type;
                                    environment->hasSecondSaveMemory = true;
                                    break;
                                }
                            }
                        }
                        break;
                    }
                }
            }
            return true;
        }
        case RETRO_ENVIRONMENT_GET_CAN_DUPE:
            *(bool *)data = true;
            return true;
        case RETRO_ENVIRONMENT_GET_OVERSCAN:
        case RETRO_ENVIRONMENT_GET_JIT_CAPABLE:
            *(bool *)data = false;
            return true;
        case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
        case RETRO_ENVIRONMENT_GET_CORE_ASSETS_DIRECTORY:
            *(const char **)data = environment->systemDirectory;
            return true;
        case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
            *(const char **)data = environment->saveDirectory;
            return true;
        case RETRO_ENVIRONMENT_GET_LIBRETRO_PATH:
            *(const char **)data = environment->corePath;
            return true;
        case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
            enum retro_pixel_format format = *(enum retro_pixel_format *)data;
            switch (format) {
                case RETRO_PIXEL_FORMAT_0RGB1555:
                case RETRO_PIXEL_FORMAT_RGB565:
                case RETRO_PIXEL_FORMAT_XRGB8888:
                    environment->pixelFormat = format;
                    return true;
                default:
                    return false;
            }
        }
        case RETRO_ENVIRONMENT_GET_VARIABLE: {
            struct retro_variable *variable = data;
            variable->value = variable->key ? option_value(environment, variable->key) : NULL;
            return variable->value != NULL;
        }
        case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
            *(bool *)data = environment->optionsChanged;
            environment->optionsChanged = false;
            return true;
        case RETRO_ENVIRONMENT_SET_VARIABLE: {
            const struct retro_variable *variable = data;
            if (!variable->value || !set_option(environment, variable->key, variable->value, strlen(variable->value), true)) {
                return false;
            }
            environment->optionsChanged = true;
            return true;
        }
        case RETRO_ENVIRONMENT_SET_VARIABLES:
            register_legacy_options(environment, data);
            return true;
        case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION:
            *(unsigned *)data = 2;
            return true;
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS:
            register_v1_options(environment, data);
            return true;
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL:
            register_v1_options(environment, ((const struct retro_core_options_intl *)data)->us);
            return true;
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2:
            register_v2_options(environment, data);
            return true;
        case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL:
            register_v2_options(environment, ((const struct retro_core_options_v2_intl *)data)->us);
            return true;
        case RETRO_ENVIRONMENT_GET_LANGUAGE:
            *(unsigned *)data = RETRO_LANGUAGE_ENGLISH;
            return true;
        case RETRO_ENVIRONMENT_GET_MESSAGE_INTERFACE_VERSION:
            *(unsigned *)data = 1;
            return true;
        case RETRO_ENVIRONMENT_SET_MESSAGE: {
            const struct retro_message *message = data;
            if (message->msg) {
                snprintf(environment->diagnostic, sizeof(environment->diagnostic), "%s", message->msg);
            }
            return true;
        }
        case RETRO_ENVIRONMENT_SET_MESSAGE_EXT: {
            const struct retro_message_ext *message = data;
            if (message->level >= RETRO_LOG_ERROR && message->msg) {
                snprintf(environment->diagnostic, sizeof(environment->diagnostic), "%s", message->msg);
            }
            return true;
        }
        case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
            ((struct retro_log_callback *)data)->log = rb_environment_log;
            return true;
        case RETRO_ENVIRONMENT_GET_INPUT_MAX_USERS:
            *(unsigned *)data = environment->link == RB_LINK_NONE ? 1 : 2;
            return true;
        case RETRO_ENVIRONMENT_GET_TARGET_SAMPLE_RATE:
            if (!is_game_boy_pair(environment->link) && !rb_core_supports_game_boy_printer(environment->core)) {
                return false;
            }
            *(unsigned *)data = 48000;
            return true;
        case RETRO_ENVIRONMENT_GET_INPUT_DEVICE_CAPABILITIES:
            *(uint64_t *)data = (UINT64_C(1) << RETRO_DEVICE_JOYPAD) |
                (UINT64_C(1) << RETRO_DEVICE_POINTER) | (UINT64_C(1) << RETRO_DEVICE_ANALOG);
            return true;
        case RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE:
            *(int *)data = RETRO_AV_ENABLE_VIDEO | RETRO_AV_ENABLE_AUDIO;
            return true;
        case RETRO_ENVIRONMENT_GET_FASTFORWARDING:
            *(bool *)data = environment->fastForward;
            return true;
        case RETRO_ENVIRONMENT_GET_TARGET_REFRESH_RATE:
            *(float *)data = 60.0f;
            return true;
        case RETRO_ENVIRONMENT_GET_SAVESTATE_CONTEXT:
            *(enum retro_savestate_context *)data = RETRO_SAVESTATE_CONTEXT_NORMAL;
            return true;
        case RETRO_ENVIRONMENT_SET_FRAME_TIME_CALLBACK:
            environment->frameTime = *(const struct retro_frame_time_callback *)data;
            return true;
        case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO:
            environment->av = *(const struct retro_system_av_info *)data;
            return true;
        case RETRO_ENVIRONMENT_SET_GEOMETRY:
            environment->av.geometry = *(const struct retro_game_geometry *)data;
            return true;
        default:
            return false;
    }
}

void RETRO_CALLCONV rb_environment_log(enum retro_log_level level, const char *format, ...) {
    RBSession *session = rb_session_calling();
    if (!session || level < RETRO_LOG_ERROR || !format) {
        return;
    }
    char message[sizeof(session->environment.diagnostic)];
    va_list arguments;
    va_start(arguments, format);
    vsnprintf(message, sizeof(message), format, arguments);
    va_end(arguments);
    message[strcspn(message, "\r\n")] = '\0';
    /* melonDS DS reports its error screen as a successful load. Its preceding
       diagnostic explains why, including the native BIOS requirement. */
    if (session->environment.melonDS && strcmp(message, "Error screen initialized") == 0) {
        rb_session_set_error(session, "%s", session->environment.diagnostic[0] ? session->environment.diagnostic : "melonDS could not start the game.");
        session->failed = true;
        return;
    }
    snprintf(session->environment.diagnostic, sizeof(session->environment.diagnostic), "%s", message);
}

void rb_set_ds_layout(RBSession *session, bool horizontal) {
    if (session && session->environment.horizontal != horizontal) {
        session->environment.horizontal = horizontal;
        session->environment.optionsChanged = true;
    }
}

void rb_set_fast_forward(RBSession *session, bool enabled) {
    if (session) {
        session->environment.fastForward = enabled && session->dsWiFi.socket < 0;
    }
}

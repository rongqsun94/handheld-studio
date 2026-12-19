#!/bin/bash

verify_ipad_core_manifest() {
    local name=$1 binary=$2 capabilities=$3 format=$4 manifest expected_format
    manifest="$(xcrun otool -arch arm64 -s __DATA_CONST __studio_core "$binary" | awk '
        /^Contents of \(__DATA_CONST,__studio_core\) section$/ { section = 1; next }
        section && $1 ~ /^[[:xdigit:]]+$/ {
            # otool displays ARM64 contents as groups of little-endian words.
            for (column = 2; column <= NF; ++column) {
                if (length($column) != 8 || $column !~ /^[[:xdigit:]]+$/) exit 1
                for (offset = 7; offset > 0; offset -= 2) printf "%s", tolower(substr($column, offset, 2))
            }
        }
        END { if (!section) exit 1 }
    ')" || {
        printf '%s (%s) is missing its native manifest section.\n' "$name" "$binary" >&2
        return 1
    }
    expected_format="$(printf '%s\0' "$format" | xxd -p -c 256)" || return 1
    # The 24-byte ABI starts with schema 1, size 24 and the exact capabilities.
    # Skip the state pointer itself. dyld encodes relocations differently between SDKs.
    if [[ "${manifest:0:32}" != "0100000018000000$capabilities" ||
          "${manifest:48:${#expected_format}}" != "$expected_format" ]]; then
        printf '%s (%s) has the wrong native manifest schema, capabilities or state format (expected %s).\n' \
            "$name" "$binary" "$format" >&2
        return 1
    fi
}

# Shared by the iPad core builder and the app's framework embedding phase.
verify_ipad_core_binary() {
    local sdk=$1 name=$2 binary=$3 expected_platform platform exports symbol capabilities state_format
    case "$sdk" in
        iphoneos) expected_platform=IOS ;;
        iphonesimulator) expected_platform=IOSSIMULATOR ;;
        *) printf 'Unsupported iPad SDK: %s\n' "$sdk" >&2; return 2 ;;
    esac

    # Common dynamic exports required by the RetroBridge loader.
    local required_exports=(
        retro_api_version retro_set_environment retro_set_video_refresh
        retro_set_audio_sample retro_set_audio_sample_batch retro_set_input_poll retro_set_input_state
        retro_set_controller_port_device retro_init retro_deinit retro_get_system_info retro_get_system_av_info
        retro_load_game retro_unload_game retro_run retro_reset retro_serialize_size
        retro_serialize retro_unserialize retro_get_memory_size retro_get_memory_data
        retro_cheat_reset retro_cheat_set studio_core_manifest
    )
    case "$name" in
        MGBA)
            required_exports+=(retro_mgba_load_gba_rtc retro_mgba_save_gba_rtc)
            capabilities=0700000000000000
            state_format=mgba-0756cfb-ipad/v1
            ;;
        MelonDS)
            required_exports+=(retro_melonds_set_host_clock)
            capabilities=4800000000000000
            state_format=melonds-16f127d-ipad/v1
            ;;
        *) printf 'Unsupported iPad core: %s\n' "$name" >&2; return 2 ;;
    esac

    xcrun lipo -verify_arch arm64 "$binary" || return 1
    platform="$(xcrun vtool -arch arm64 -show-build "$binary" | awk '$1 == "platform" { print $2 }')" || return 1
    if [[ "$platform" != "$expected_platform" ]]; then
        printf '%s (%s) has Mach-O platform %s. The %s build requires %s.\n' \
            "$name" "$binary" "${platform:-unknown}" "$sdk" "$expected_platform" >&2
        return 1
    fi

    exports="$(xcrun nm -arch arm64 -gUj "$binary")" || return 1
    for symbol in "${required_exports[@]}"; do
        if ! grep -Fxq "_$symbol" <<< "$exports"; then
            printf '%s (%s) is missing required libretro export %s.\n' "$name" "$binary" "$symbol" >&2
            return 1
        fi
    done
    verify_ipad_core_manifest "$name" "$binary" "$capabilities" "$state_format"
}

verify_ipad_core_framework() {
    local sdk=$1 name=$2 framework=$3 install_name
    local binary="$framework/$name" expected_install_name="@rpath/$name.framework/$name"
    local build_id
    verify_ipad_core_binary "$sdk" "$name" "$binary" || return 1
    install_name="$(xcrun otool -arch arm64 -D "$binary" | sed -n '2p')" || return 1
    if [[ "$install_name" != "$expected_install_name" ]]; then
        printf '%s (%s) has install name %s. Expected %s.\n' \
            "$name" "$binary" "${install_name:-unknown}" "$expected_install_name" >&2
        return 1
    fi
    build_id="$(/usr/libexec/PlistBuddy -c 'Print :HandheldCoreBuildID' "$framework/Info.plist")" || return 1
    if [[ ! "$build_id" =~ ^[0-9a-f]{64}$ ]]; then
        printf '%s (%s) is missing its raw core build digest.\n' "$name" "$framework" >&2
        return 1
    fi
    codesign --verify --strict "$framework"
}

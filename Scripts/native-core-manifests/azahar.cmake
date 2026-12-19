# Included by Azahar's top-level project() before it creates the libretro target.
function(handheld_azahar_manifest)
    set(manifest "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/azahar.c")
    target_sources(citra_libretro PRIVATE "${manifest}")
    set_property(SOURCE "${manifest}" TARGET_DIRECTORY citra_libretro APPEND PROPERTY
                 COMPILE_DEFINITIONS "STUDIO_AZAHAR_VULKAN=$<BOOL:${ENABLE_VULKAN}>")
    get_target_property(libretro_source citra_libretro SOURCE_DIR)
    set_property(SOURCE "${libretro_source}/emu_window/libretro_window.cpp" "${libretro_source}/environment.cpp"
                 TARGET_DIRECTORY citra_libretro APPEND PROPERTY
                 INCLUDE_DIRECTORIES "${CMAKE_CURRENT_FUNCTION_LIST_DIR}/../../Sources/RetroBridge")
    # Apple ld adds this symbol to Azahar's existing libretro.osx.def export list.
    target_link_options(citra_libretro PRIVATE "LINKER:-exported_symbol,_studio_core_manifest")
endfunction()

cmake_language(DEFER CALL handheld_azahar_manifest)

set(obj "${CMAKE_CURRENT_BINARY_DIR}/objects.o")
add_custom_command(OUTPUT "${obj}"
    COMMAND "${CMAKE_COMMAND}" -DELITE=$<TARGET_FILE:elite_cli> -DLLC=${ELITE_LLC}
            -P "${CMAKE_CURRENT_SOURCE_DIR}/compile.cmake"
    DEPENDS elite_cli src/objects.e ../std/templates/HashMap.e compile.cmake VERBATIM)
add_library(elite_oo SHARED "${obj}")
set_target_properties(elite_oo PROPERTIES LINKER_LANGUAGE CXX)
target_link_libraries(elite_oo PRIVATE runtime)
target_link_options(elite_oo PRIVATE
    "LINKER:--version-script=${CMAKE_CURRENT_SOURCE_DIR}/src/exports.map" "LINKER:-z,defs")
set_property(TARGET elite_oo APPEND PROPERTY LINK_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/src/exports.map")

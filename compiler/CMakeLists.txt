# The driver is a regular Elite package. A previous native compiler can
# replace the in-tree Stage 0 without changing the package or CLI tests.
set(ELITE_BOOTSTRAP_SEED "" CACHE FILEPATH "Optional native Elite compiler for building the bootstrap driver")
if(ELITE_BOOTSTRAP_SEED)
    set(seed "${ELITE_BOOTSTRAP_SEED}")
    set(seed_dependency "${seed}")
else()
    set(seed "$<TARGET_FILE:elite_cli>")
    set(seed_dependency elite_cli runtime)
endif()

file(GLOB_RECURSE sources CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/*.e")
set(driver "${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap")
add_custom_command(OUTPUT "${driver}"
    COMMAND "${CMAKE_COMMAND}" -E make_directory "${CMAKE_RUNTIME_OUTPUT_DIRECTORY}"
    COMMAND "${seed}" --build "${CMAKE_CURRENT_SOURCE_DIR}" -o "${driver}"
    DEPENDS ${seed_dependency} ${sources} "${PROJECT_SOURCE_DIR}/library/compiler/loader.e" "${PROJECT_SOURCE_DIR}/library/inference/rules.e"
    COMMENT "Building the Elite bootstrap driver"
    VERBATIM)
add_custom_target(elite_bootstrap ALL DEPENDS "${driver}")

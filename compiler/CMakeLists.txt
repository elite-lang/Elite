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
add_custom_command(OUTPUT driver.o BYPRODUCTS driver.ll
    COMMAND "${seed}" --emit-llvm "${CMAKE_CURRENT_SOURCE_DIR}" > driver.ll
    COMMAND "${ELITE_LLC}" -filetype=obj -relocation-model=pic driver.ll -o driver.o
    DEPENDS ${seed_dependency} ${sources} "${PROJECT_SOURCE_DIR}/library/compiler/flow.e" "${PROJECT_SOURCE_DIR}/library/compiler/loader.e" "${PROJECT_SOURCE_DIR}/library/inference/rules.e"
    COMMENT "Building the Elite bootstrap driver"
    VERBATIM)
add_executable(elite_bootstrap driver.o Run.cpp)
target_include_directories(elite_bootstrap PRIVATE "${PROJECT_SOURCE_DIR}/runtime/src")
target_include_directories(elite_bootstrap SYSTEM PRIVATE ${LLVM_INCLUDE_DIRS})
if(NOT TARGET LLVM)
    llvm_map_components_to_libnames(bootstrap_jit_libs OrcJIT native)
    target_link_libraries(elite_bootstrap PRIVATE ${bootstrap_jit_libs})
endif()
# The native linker passes the compiler library path even with an external seed.
add_dependencies(elite_bootstrap EliteCompiler)
set_target_properties(elite_bootstrap PROPERTIES OUTPUT_NAME elite-bootstrap LINKER_LANGUAGE CXX)
# Let ORC resolve the runtime calls emitted by the textual string lowering.
target_link_options(elite_bootstrap PRIVATE "LINKER:--wrap=main"
    "LINKER:--export-dynamic-symbol=elite_bootstrap_concat"
    "LINKER:--export-dynamic-symbol=elite_bootstrap_slice")
target_link_libraries(elite_bootstrap PRIVATE runtime ${llvm_libs})

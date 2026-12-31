include(FetchContent)
FetchContent_Declare(zeroerr
    GIT_REPOSITORY https://github.com/sunxfancy/zeroerr.git
    GIT_TAG 7f3aa7d09560220ac93a554cbd17e030a5244346
)
FetchContent_MakeAvailable(zeroerr)

add_executable(all_test apptest.cpp SdfTest.cpp ImploderTest.cpp ast.cpp elite_nodes.cpp ir.cpp ir_translate.cpp)
target_compile_definitions(all_test PRIVATE SDF_CASES="${PROJECT_SOURCE_DIR}/doc/design/grammar-cases/sdf3")
target_link_libraries(all_test PRIVATE Elite zeroerr)
add_test(NAME AllTest COMMAND all_test)

add_executable(parser_e2e ParserE2E.cpp)
target_compile_definitions(parser_e2e PRIVATE ELITE_FIXTURES="${CMAKE_CURRENT_SOURCE_DIR}/fixtures")
target_link_libraries(parser_e2e PRIVATE Elite zeroerr)
add_test(NAME ParserE2E COMMAND parser_e2e)
set_tests_properties(ParserE2E PROPERTIES LABELS "parser;integration" TIMEOUT 30)

add_executable(golden_test Golden.cpp)
target_compile_definitions(golden_test PRIVATE ELITE_FIXTURES="${CMAKE_CURRENT_SOURCE_DIR}/fixtures")
target_link_libraries(golden_test PRIVATE Elite)
file(GLOB golden_files CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/golden/*.golden")
foreach(path IN LISTS golden_files)
    get_filename_component(name "${path}" NAME_WE)
    add_test(NAME "Golden.${name}" COMMAND golden_test "${path}")
    set_tests_properties("Golden.${name}" PROPERTIES LABELS "parser;golden" TIMEOUT 30)
endforeach()

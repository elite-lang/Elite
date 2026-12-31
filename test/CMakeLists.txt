include(FetchContent)
FetchContent_Declare(zeroerr
    GIT_REPOSITORY https://github.com/sunxfancy/zeroerr.git
    GIT_TAG 7f3aa7d09560220ac93a554cbd17e030a5244346
)
FetchContent_MakeAvailable(zeroerr)

add_executable(all_test apptest.cpp SdfTest.cpp ImploderTest.cpp ast.cpp elite_nodes.cpp)
target_compile_definitions(all_test PRIVATE SDF_CASES="${PROJECT_SOURCE_DIR}/doc/design/grammar-cases/sdf3")
target_link_libraries(all_test PRIVATE Elite zeroerr)
add_test(NAME AllTest COMMAND all_test)

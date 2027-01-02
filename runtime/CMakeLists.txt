include_directories(src lib/dyncall)
file(GLOB_RECURSE runtime_source_files CONFIGURE_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/src/*.cpp)

find_package(Threads REQUIRED)
add_library(runtime STATIC ${runtime_source_files} )
target_link_libraries(runtime PUBLIC Threads::Threads)
set_target_properties(runtime PROPERTIES POSITION_INDEPENDENT_CODE ON)
install(TARGETS runtime ARCHIVE DESTINATION runtime)

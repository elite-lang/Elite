include_directories(src lib/dyncall)
file(GLOB_RECURSE runtime_source_files CONFIGURE_DEPENDS ${CMAKE_CURRENT_SOURCE_DIR}/src/*.cpp)

add_library(runtime STATIC ${runtime_source_files} )
set_target_properties(runtime PROPERTIES POSITION_INDEPENDENT_CODE ON)
install(TARGETS runtime ARCHIVE DESTINATION runtime)

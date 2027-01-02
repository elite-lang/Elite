include_directories(src lib/dyncall)

find_package(Threads REQUIRED)
add_library(runtime STATIC
    src/entry.cpp
    src/filesystem.cpp
    src/io.cpp
    src/memory.cpp
    src/native.cpp
    src/numeric.cpp
    src/process.cpp
    src/project.cpp
    src/runtime.cpp
    src/strings.cpp
    src/sync.cpp
    src/thread.cpp
    src/time.cpp)
target_link_libraries(runtime PUBLIC Threads::Threads)
set_target_properties(runtime PROPERTIES POSITION_INDEPENDENT_CODE ON)
install(TARGETS runtime ARCHIVE DESTINATION runtime)

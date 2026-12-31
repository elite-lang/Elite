cmake_minimum_required(VERSION 3.20)
project(Elite VERSION 0.10.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

set(CMAKE_RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/bin)
set(CMAKE_LIBRARY_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/lib)
set(CMAKE_ARCHIVE_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/lib)

file(GLOB model_sources CONFIGURE_DEPENDS src/Model/*.cpp)
add_library(Elite ${model_sources} src/AST/Schema.cpp src/AST/Print.cpp src/IR/Linear.cpp)
target_include_directories(Elite PUBLIC include header_libs "$<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/src>")
target_compile_features(Elite PUBLIC cxx_std_20)
if(MSVC)
    # EliteNodes.h forwards variadic field tuples through nested macros.
    target_compile_options(Elite PUBLIC /Zc:preprocessor)
endif()
set_target_properties(Elite PROPERTIES VERSION ${PROJECT_VERSION} SOVERSION ${PROJECT_VERSION_MAJOR})

target_sources(Elite PRIVATE src/IR/IRBuilder.cpp src/Translater/IRTranslate.cpp)
target_sources(Elite PRIVATE src/Parser/Sdf.cpp src/Parser/Sglr.cpp src/Parser/Recovery.cpp src/Parser/Imploder.cpp)
target_include_directories(Elite PUBLIC "$<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/src/Parser>")

add_executable(Elite_exe src/main.cpp)
target_link_libraries(Elite_exe PRIVATE Elite)

add_subdirectory(doc)
add_subdirectory(runtime)

option(ELITE_BUILD_CODEGEN "Build the LLVM 23 backend" OFF)
if(ELITE_BUILD_CODEGEN)
    find_package(LLVM 23.1 REQUIRED CONFIG)
    add_library(EliteCodeGen src/CodeGen/CodeGen.cpp)
    target_include_directories(EliteCodeGen SYSTEM PUBLIC ${LLVM_INCLUDE_DIRS})
    if(TARGET LLVM)
        set(llvm_libs LLVM)
    else()
        llvm_map_components_to_libnames(llvm_libs Core Support)
    endif()
    target_link_libraries(EliteCodeGen PUBLIC Elite ${llvm_libs})
    add_subdirectory(src/JIT)
endif()

include(CTest)
if(BUILD_TESTING)
    add_subdirectory(test)
endif()

cmake_minimum_required(VERSION 3.20)
project(Elite VERSION 0.10.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

set(CMAKE_RUNTIME_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/bin)
set(CMAKE_LIBRARY_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/lib)
set(CMAKE_ARCHIVE_OUTPUT_DIRECTORY ${CMAKE_BINARY_DIR}/lib)

file(GLOB model_sources CONFIGURE_DEPENDS src/Model/*.cpp)
# Share the parser between the compiler and the build-time rule packer.
add_library(EliteSyntax OBJECT src/AST/Schema.cpp src/AST/Print.cpp src/ELP/Package.cpp
    src/Parser/Sdf.cpp src/Parser/Sglr.cpp src/Parser/Recovery.cpp src/Parser/Imploder.cpp
    src/Parser/EliteGrammar.cpp)
target_include_directories(EliteSyntax PUBLIC include src src/Parser PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/generated")
set_target_properties(EliteSyntax PROPERTIES POSITION_INDEPENDENT_CODE ON)
add_library(Elite ${model_sources} $<TARGET_OBJECTS:EliteSyntax> src/IR/Linear.cpp)
target_include_directories(Elite PUBLIC include "$<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/src>")
target_compile_features(Elite PUBLIC cxx_std_20)
if(MSVC)
    # EliteNodes.h forwards variadic field tuples through nested macros.
    target_compile_options(Elite PUBLIC /Zc:preprocessor)
    target_compile_options(EliteSyntax PUBLIC /Zc:preprocessor)
    # Allow recursive macro expansion to reach its 64-level diagnostic on MSVC.
    # Reserve 8 MiB for executable stacks without committing it up front.
    target_link_options(Elite INTERFACE "$<$<STREQUAL:$<TARGET_PROPERTY:TYPE>,EXECUTABLE>:/STACK:8388608>")
endif()
set_target_properties(Elite PROPERTIES VERSION ${PROJECT_VERSION} SOVERSION ${PROJECT_VERSION_MAJOR})

target_sources(Elite PRIVATE src/IR/Binary/Codec.cpp)
target_sources(Elite PRIVATE
    src/IR/Aggregates.cpp src/IR/ControlFlow.cpp src/IR/IRBuilder.cpp
    src/IR/Print.cpp src/IR/Reflection.cpp src/IR/Traversal.cpp
    src/Translater/Comptime.cpp src/Translater/IRTranslate.cpp src/Translater/Optimize.cpp
    src/Translater/Specialize.cpp
    src/Translater/Ownership.cpp src/Translater/PassManager.cpp src/Translater/VariableFlow.cpp
    src/Translater/CallSafety.cpp src/Translater/Escape.cpp src/Translater/ValueFlow.cpp src/Translater/DefiniteAssignment.cpp
    src/Translater/Reflection.cpp src/Translater/IRReflection.cpp src/Translater/SourcePackages.cpp src/Translater/TypeInference.cpp)
target_sources(Elite PRIVATE src/TypeSystem/InferenceContext.cpp src/TypeSystem/ConstraintSolver.cpp src/Translater/Namespace.cpp src/Translater/Requirements.cpp)
target_include_directories(Elite PUBLIC "$<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/src/Parser>")

set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS src/Parser/Elite.e)
file(READ src/Parser/Elite.e ELITE_SOURCE)
# Embed source modules so an installed compiler needs no checkout or search path.
function(embed_elite_sources output directory prefix)
    file(GLOB sources CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/${directory}/*.e")
    set(entries "")
    foreach(source IN LISTS sources)
        set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${source}")
        get_filename_component(name "${source}" NAME_WE)
        file(READ "${source}" contents)
        string(APPEND entries "    {\"${prefix}${name}\", R\"elite(${contents})elite\"},\n")
    endforeach()
    set(${output} "${entries}" PARENT_SCOPE)
endfunction()
embed_elite_sources(ELITE_STD_MODULES library/std/modules "std.")
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS library/inference/rules.e)
file(READ library/inference/rules.e ELITE_CONSTRAINT_RULES)
embed_elite_sources(ELITE_STD_TEMPLATES library/std/templates "")
target_sources(Elite PRIVATE src/Parser/StdSpecialization.cpp)
configure_file(src/Translater/StandardLibrary.h.in generated/StandardLibrary.h @ONLY)
foreach(feature IN ITEMS variant oo result thread)
    set(grammar_file "library/${feature}.e")
    if(feature STREQUAL "oo")
        set(grammar_file "library/oo/views.e")
    endif()
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${grammar_file}")
    file(STRINGS "${grammar_file}" header LIMIT_COUNT 1)
    if(NOT header MATCHES "^syntax +([A-Za-z0-9_.]+) +[{]$")
        message(FATAL_ERROR "Expected module declaration in ${grammar_file}")
    endif()
    set(${feature}_MODULE "${CMAKE_MATCH_1}")
endforeach()
file(READ library/variant.e VARIANT_SOURCE)
file(READ library/result.e RESULT_SOURCE)
file(READ library/thread.e THREAD_SOURCE)
if(CMAKE_CROSSCOMPILING)
    # Target executables may not run on the build host.
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
        library/variant/src/rules.e library/oo/src/rules.e library/result/src/rules.e library/thread/src/rules.e library/template/src/rules.e)
    file(READ library/variant/src/rules.e VARIANT_RULES)
    file(READ library/oo/src/rules.e OO_RULES)
    file(READ library/result/src/rules.e RESULT_RULES)
    file(READ library/thread/src/rules.e THREAD_RULES)
    file(READ library/template/src/rules.e TEMPLATE_RULES)
    target_compile_definitions(Elite PRIVATE ELITE_SOURCE_RULES)
else()
    add_executable(elite_embed_syntax tools/EmbedSyntax.cpp)
    target_link_libraries(elite_embed_syntax PRIVATE EliteSyntax)
    set(rule_data "${CMAKE_CURRENT_BINARY_DIR}/generated/RuleData.inc")
    add_custom_command(OUTPUT "${rule_data}"
        COMMAND elite_embed_syntax "${rule_data}"
            variantRules "${CMAKE_CURRENT_SOURCE_DIR}/library/variant/src/rules.e"
            ooRules "${CMAKE_CURRENT_SOURCE_DIR}/library/oo/src/rules.e"
            templateRules "${CMAKE_CURRENT_SOURCE_DIR}/library/template/src/rules.e"
            resultRules "${CMAKE_CURRENT_SOURCE_DIR}/library/result/src/rules.e"
            threadRules "${CMAKE_CURRENT_SOURCE_DIR}/library/thread/src/rules.e"
        DEPENDS elite_embed_syntax library/variant/src/rules.e library/oo/src/rules.e library/result/src/rules.e library/thread/src/rules.e library/template/src/rules.e
        VERBATIM)
    target_sources(Elite PRIVATE "${rule_data}")
endif()
configure_file(src/Parser/EmbeddedSyntax.h.in generated/BundledRules.h @ONLY)
configure_file(src/Parser/EliteSource.h.in generated/EliteSource.h @ONLY)
target_include_directories(Elite PRIVATE "${CMAKE_CURRENT_BINARY_DIR}/generated")
target_sources(Elite PRIVATE src/Parser/SyntaxImports.cpp)

add_executable(elite_cli src/main.cpp src/Build/CompileSession.cpp)
set_target_properties(elite_cli PROPERTIES OUTPUT_NAME elite)
target_link_libraries(elite_cli PRIVATE Elite)
target_include_directories(elite_cli PRIVATE src)

add_subdirectory(doc)
add_subdirectory(runtime)

option(ELITE_BUILD_CODEGEN "Build the LLVM 23 backend" OFF)
if(ELITE_BUILD_CODEGEN)
    find_package(LLVM 23.1 REQUIRED CONFIG)
    add_library(EliteCodeGen src/CodeGen/CodeGen.cpp src/CodeGen/CHeader.cpp)
    target_include_directories(EliteCodeGen SYSTEM PUBLIC ${LLVM_INCLUDE_DIRS})
    if(TARGET LLVM)
        set(llvm_libs LLVM)
    else()
        llvm_map_components_to_libnames(llvm_libs Analysis Target Core Support Passes AllTargetsCodeGens AllTargetsDescs AllTargetsInfos)
    endif()
    target_link_libraries(EliteCodeGen PUBLIC Elite ${llvm_libs})
    add_subdirectory(src/JIT)
    target_link_libraries(elite_cli PRIVATE EliteJIT)
    target_include_directories(elite_cli PRIVATE runtime/src)
    target_compile_definitions(elite_cli PRIVATE ELITE_HAS_JIT)
    if(CMAKE_SYSTEM_NAME STREQUAL "Linux" AND NOT CMAKE_CROSSCOMPILING)
        find_program(ELITE_LLC NAMES llc-23 llc HINTS "${LLVM_TOOLS_BINARY_DIR}" NO_DEFAULT_PATH)
        if(ELITE_LLC)
            set_target_properties(Elite EliteCodeGen PROPERTIES POSITION_INDEPENDENT_CODE ON)
            add_library(EliteCompiler SHARED src/CodeGen/CompileSource.cpp)
            # Record the absolute compiler path only in programs that use its API.
            set_target_properties(EliteCompiler PROPERTIES NO_SONAME ON)
            target_include_directories(EliteCompiler PRIVATE runtime/src)
            target_link_libraries(EliteCompiler PRIVATE EliteCodeGen runtime)
            set(compiler_map "${CMAKE_CURRENT_SOURCE_DIR}/src/CodeGen/compiler.map")
            target_link_options(EliteCompiler PRIVATE "LINKER:--version-script=${compiler_map}")
            set_property(TARGET EliteCompiler APPEND PROPERTY LINK_DEPENDS "${compiler_map}")
            add_dependencies(EliteJIT EliteCompiler)
            target_compile_definitions(elite_cli PRIVATE ELITE_LLC)
            target_compile_definitions(runtime PRIVATE
                ELITE_COMPILER="$<TARGET_FILE:EliteCompiler>"
                ELITE_LLVM_LIBDIR="${LLVM_LIBRARY_DIRS}"
                ELITE_LLC="${ELITE_LLC}" ELITE_CXX="${CMAKE_CXX_COMPILER}"
                ELITE_RUNTIME="$<TARGET_FILE:runtime>")
            add_subdirectory(library/oo)
            add_subdirectory(compiler)
        endif()
    endif()
endif()

include(CTest)
if(BUILD_TESTING)
    add_subdirectory(test)
endif()

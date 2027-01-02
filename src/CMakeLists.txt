# Share the parser between the compiler and the build-time rule packer.
add_library(EliteSyntax OBJECT
    AST/Schema.cpp AST/Print.cpp ELP/Package.cpp
    Parser/Sdf.cpp Parser/Sglr.cpp Parser/Recovery.cpp Parser/Imploder.cpp
    Parser/EliteGrammar.cpp)
target_include_directories(EliteSyntax PUBLIC
    "${PROJECT_SOURCE_DIR}/include" "${CMAKE_CURRENT_SOURCE_DIR}"
    "${CMAKE_CURRENT_SOURCE_DIR}/Parser"
    PRIVATE "${PROJECT_BINARY_DIR}/generated")
set_target_properties(EliteSyntax PROPERTIES POSITION_INDEPENDENT_CODE ON)
add_library(Elite $<TARGET_OBJECTS:EliteSyntax> IR/Linear.cpp)
target_include_directories(Elite PUBLIC
    "${PROJECT_SOURCE_DIR}/include" "$<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}>")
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

target_sources(Elite PRIVATE IR/Binary/Codec.cpp)
target_sources(Elite PRIVATE
    IR/Aggregates.cpp IR/ControlFlow.cpp IR/IRBuilder.cpp
    IR/Print.cpp IR/Reflection.cpp IR/Traversal.cpp
    Translater/CallSafety.cpp Translater/ResourceChecks.cpp Translater/SafetyQueries.cpp Translater/Comptime.cpp Translater/IRTranslate.cpp Translater/Optimize.cpp
    Translater/Specialize.cpp
    Translater/Ownership.cpp Translater/PassManager.cpp Translater/VariableFlow.cpp
    Translater/Escape.cpp Translater/ValueFlow.cpp Translater/DefiniteAssignment.cpp
    Translater/Reflection.cpp Translater/IRReflection.cpp Translater/SourcePackages.cpp
    Translater/TypeInference.cpp)
target_sources(Elite PRIVATE
    TypeSystem/InferenceContext.cpp TypeSystem/ConstraintSolver.cpp
    Translater/Namespace.cpp Translater/Requirements.cpp)
target_include_directories(Elite PUBLIC "$<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/Parser>")

set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS Parser/Elite.e)
file(READ Parser/Elite.e ELITE_SOURCE)
# Embed source modules so an installed compiler needs no checkout or search path.
function(embed_elite_sources output prefix)
    set(entries "")
    foreach(source IN LISTS ARGN)
        set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${source}")
        get_filename_component(name "${source}" NAME_WE)
        file(READ "${source}" contents)
        string(APPEND entries "    {\"${prefix}${name}\", R\"elite(${contents})elite\"},\n")
    endforeach()
    set(${output} "${entries}" PARENT_SCOPE)
endfunction()
embed_elite_sources(ELITE_STD_MODULES "std." ${ELITE_STD_MODULE_FILES})
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
    "${PROJECT_SOURCE_DIR}/library/inference/rules.e")
file(READ "${PROJECT_SOURCE_DIR}/library/inference/rules.e" ELITE_CONSTRAINT_RULES)
embed_elite_sources(ELITE_STD_TEMPLATES "" ${ELITE_STD_TEMPLATE_FILES})
target_sources(Elite PRIVATE Parser/StdSpecialization.cpp)
configure_file(Translater/StandardLibrary.h.in "${PROJECT_BINARY_DIR}/generated/StandardLibrary.h" @ONLY)
foreach(feature IN ITEMS variant oo result thread)
    set(grammar_file "${PROJECT_SOURCE_DIR}/library/${feature}.e")
    if(feature STREQUAL "oo")
        set(grammar_file "${PROJECT_SOURCE_DIR}/library/oo/views.e")
    endif()
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${grammar_file}")
    file(STRINGS "${grammar_file}" header LIMIT_COUNT 1)
    if(NOT header MATCHES "^syntax +([A-Za-z0-9_.]+) +[{]$")
        message(FATAL_ERROR "Expected module declaration in ${grammar_file}")
    endif()
    set(${feature}_MODULE "${CMAKE_MATCH_1}")
endforeach()
file(READ "${PROJECT_SOURCE_DIR}/library/variant.e" VARIANT_SOURCE)
file(READ "${PROJECT_SOURCE_DIR}/library/result.e" RESULT_SOURCE)
file(READ "${PROJECT_SOURCE_DIR}/library/thread.e" THREAD_SOURCE)
if(CMAKE_CROSSCOMPILING)
    # Target executables may not run on the build host.
    set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS
        "${PROJECT_SOURCE_DIR}/library/variant/src/rules.e"
        "${PROJECT_SOURCE_DIR}/library/oo/src/rules.e"
        "${PROJECT_SOURCE_DIR}/library/result/src/rules.e"
        "${PROJECT_SOURCE_DIR}/library/thread/src/rules.e"
        "${PROJECT_SOURCE_DIR}/library/template/src/rules.e")
    file(READ "${PROJECT_SOURCE_DIR}/library/variant/src/rules.e" VARIANT_RULES)
    file(READ "${PROJECT_SOURCE_DIR}/library/oo/src/rules.e" OO_RULES)
    file(READ "${PROJECT_SOURCE_DIR}/library/result/src/rules.e" RESULT_RULES)
    file(READ "${PROJECT_SOURCE_DIR}/library/thread/src/rules.e" THREAD_RULES)
    file(READ "${PROJECT_SOURCE_DIR}/library/template/src/rules.e" TEMPLATE_RULES)
    target_compile_definitions(Elite PRIVATE ELITE_SOURCE_RULES)
else()
    add_executable(elite_embed_syntax "${PROJECT_SOURCE_DIR}/tools/EmbedSyntax.cpp")
    target_link_libraries(elite_embed_syntax PRIVATE EliteSyntax)
    set(rule_data "${PROJECT_BINARY_DIR}/generated/RuleData.inc")
    add_custom_command(OUTPUT "${rule_data}"
        COMMAND elite_embed_syntax "${rule_data}"
            variantRules "${PROJECT_SOURCE_DIR}/library/variant/src/rules.e"
            ooRules "${PROJECT_SOURCE_DIR}/library/oo/src/rules.e"
            templateRules "${PROJECT_SOURCE_DIR}/library/template/src/rules.e"
            resultRules "${PROJECT_SOURCE_DIR}/library/result/src/rules.e"
            threadRules "${PROJECT_SOURCE_DIR}/library/thread/src/rules.e"
        DEPENDS elite_embed_syntax
            "${PROJECT_SOURCE_DIR}/library/variant/src/rules.e"
            "${PROJECT_SOURCE_DIR}/library/oo/src/rules.e"
            "${PROJECT_SOURCE_DIR}/library/result/src/rules.e"
            "${PROJECT_SOURCE_DIR}/library/thread/src/rules.e"
            "${PROJECT_SOURCE_DIR}/library/template/src/rules.e"
        VERBATIM)
    target_sources(Elite PRIVATE "${rule_data}")
endif()
configure_file(Parser/EmbeddedSyntax.h.in "${PROJECT_BINARY_DIR}/generated/BundledRules.h" @ONLY)
configure_file(Parser/EliteSource.h.in "${PROJECT_BINARY_DIR}/generated/EliteSource.h" @ONLY)
target_include_directories(Elite PRIVATE "${PROJECT_BINARY_DIR}/generated")
target_sources(Elite PRIVATE Parser/SyntaxImports.cpp)

add_executable(elite_cli main.cpp Build/CompileSession.cpp)
set_target_properties(elite_cli PROPERTIES OUTPUT_NAME elite)
if(WIN32)
    # JIT builds export an import library named elite.lib, which collides with Elite.lib.
    set_target_properties(elite_cli PROPERTIES ARCHIVE_OUTPUT_DIRECTORY "${CMAKE_BINARY_DIR}/implib")
endif()
target_link_libraries(elite_cli PRIVATE Elite)
target_include_directories(elite_cli PRIVATE "${CMAKE_CURRENT_SOURCE_DIR}")

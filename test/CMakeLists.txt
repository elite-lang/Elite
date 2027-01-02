include(FetchContent)
FetchContent_Declare(zeroerr
    GIT_REPOSITORY https://github.com/sunxfancy/zeroerr.git
    GIT_TAG 7f3aa7d09560220ac93a554cbd17e030a5244346
)
FetchContent_MakeAvailable(zeroerr)

set(flow_fixtures FlowOperators TypedFlow LoopJumps LoopPost LoopNested FlowCalls FlowRecursion FlowClosure)
foreach(fixture IN LISTS flow_fixtures)
    add_test(NAME ${fixture}Check COMMAND $<TARGET_FILE:elite_cli> --check "${CMAKE_CURRENT_SOURCE_DIR}/fixtures/bootstrap/${fixture}.e")
    set_tests_properties(${fixture}Check PROPERTIES LABELS "bootstrap" TIMEOUT 90)
endforeach()

add_executable(all_test ELP.cpp SdfTest.cpp ImploderTest.cpp ast.cpp elite_nodes.cpp ir.cpp ir_translate.cpp VariableFlow.cpp)
target_sources(all_test PRIVATE CallSafety.cpp)
target_compile_definitions(all_test PRIVATE CALL_SAFETY_CASE="${CMAKE_CURRENT_SOURCE_DIR}/fixtures/call_safety/main.e")
target_compile_definitions(all_test PRIVATE SDF_CASES="${PROJECT_SOURCE_DIR}/doc/design/grammar-cases/sdf3")
target_compile_definitions(all_test PRIVATE ELP_MIXED="${CMAKE_CURRENT_SOURCE_DIR}/fixtures/elp/mixed.e")
target_compile_definitions(all_test PRIVATE OWNERSHIP_GRAMMAR="${PROJECT_SOURCE_DIR}/library/ownership/Ownership.e")
target_link_libraries(all_test PRIVATE Elite zeroerr)
add_test(NAME AllTest COMMAND all_test)

add_executable(parser_e2e ParserE2E.cpp SemanticE2E.cpp)
target_compile_definitions(parser_e2e PRIVATE ELITE_FIXTURES="${CMAKE_CURRENT_SOURCE_DIR}/fixtures")
target_link_libraries(parser_e2e PRIVATE Elite zeroerr)
add_test(NAME ParserE2E COMMAND parser_e2e)
set_tests_properties(ParserE2E PROPERTIES LABELS "parser;integration" TIMEOUT 30)

add_executable(golden_test Golden.cpp)
target_compile_definitions(golden_test PRIVATE ELITE_FIXTURES="${CMAKE_CURRENT_SOURCE_DIR}/fixtures")
target_link_libraries(golden_test PRIVATE Elite)
if(TARGET EliteJIT)
    target_sources(golden_test PRIVATE GoldenCommand.cpp)
    target_link_libraries(golden_test PRIVATE EliteCodeGen)
    target_compile_definitions(golden_test PRIVATE GOLDEN_COMMANDS
        ELITE_DRIVER="$<TARGET_FILE:elite_cli>" ELITE_JIT="$<TARGET_FILE:elite-jit>"
        ELITE_ROOT="${PROJECT_SOURCE_DIR}")
    add_dependencies(golden_test elite_cli elite-jit)
endif()
file(GLOB golden_files CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/golden/*.golden")
foreach(path IN LISTS golden_files)
    get_filename_component(name "${path}" NAME_WE)
    add_test(NAME "Golden.${name}" COMMAND golden_test "${path}")
    set_tests_properties("Golden.${name}" PROPERTIES LABELS "parser;golden" TIMEOUT 30)
endforeach()

add_test(NAME KnownGeneric COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
    -DSOURCE=${PROJECT_SOURCE_DIR}/test/fixtures/known_generic.e
    -P "${CMAKE_CURRENT_SOURCE_DIR}/KnownGeneric.cmake")
set_tests_properties(KnownGeneric PROPERTIES TIMEOUT 30)

add_test(NAME ConcreteMethods COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
    -DSOURCE=${PROJECT_SOURCE_DIR}/test/fixtures/concrete_methods.e
    -P "${CMAKE_CURRENT_SOURCE_DIR}/ConcreteMethods.cmake")
set_tests_properties(ConcreteMethods PROPERTIES LABELS "integration" TIMEOUT 30)

add_test(NAME BootstrapCompilerModules COMMAND ${CMAKE_COMMAND} -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckCompilerModules.cmake")
set_tests_properties(BootstrapCompilerModules PROPERTIES LABELS "bootstrap")

find_package(Python3 QUIET COMPONENTS Interpreter)
if(Python3_Interpreter_FOUND)
    add_test(NAME BootstrapAstSchema COMMAND "${Python3_EXECUTABLE}"
        "${PROJECT_SOURCE_DIR}/tools/bootstrap_ast.py" --check)
    add_test(NAME BootstrapStandardIndex COMMAND "${Python3_EXECUTABLE}"
        "${PROJECT_SOURCE_DIR}/tools/bootstrap_stdlib.py" --check)
    add_test(NAME BootstrapGrammarSource COMMAND "${Python3_EXECUTABLE}"
        "${PROJECT_SOURCE_DIR}/tools/bootstrap_grammar.py" --check)
    set_tests_properties(BootstrapAstSchema BootstrapStandardIndex BootstrapGrammarSource PROPERTIES LABELS "bootstrap")
endif()

if(TARGET EliteCodeGen)
    add_executable(codegen_test CodeGen.cpp)
    target_compile_definitions(codegen_test PRIVATE ELITE_FIXTURES="${CMAKE_CURRENT_SOURCE_DIR}/fixtures")
    target_link_libraries(codegen_test PRIVATE EliteCodeGen zeroerr)
    add_test(NAME CodeGen COMMAND codegen_test)
endif()

if(TARGET EliteCodeGen AND CMAKE_SYSTEM_NAME STREQUAL "Linux" AND NOT CMAKE_CROSSCOMPILING)
    find_program(ELITE_LLC NAMES llc-23 llc HINTS "${LLVM_TOOLS_BINARY_DIR}" NO_DEFAULT_PATH)
    find_program(ELITE_CC NAMES cc clang gcc)
    find_program(ELITE_OPT NAMES opt-23 opt HINTS "${LLVM_TOOLS_BINARY_DIR}" NO_DEFAULT_PATH)
    find_program(ELITE_NM NAMES llvm-nm-23 llvm-nm HINTS "${LLVM_TOOLS_BINARY_DIR}" NO_DEFAULT_PATH)
    if(ELITE_LLC)
        if(TARGET elite_bootstrap AND ELITE_CC)
            add_test(NAME BootstrapCFunction COMMAND ${CMAKE_COMMAND}
                "-DELITE=$<TARGET_FILE:elite_cli>" "-DDRIVER=$<TARGET_FILE:elite_bootstrap>"
                "-DCC=${ELITE_CC}" "-DOPT=${ELITE_OPT}"
                -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckCFunction.cmake")
            set_tests_properties(BootstrapCFunction PROPERTIES LABELS "bootstrap;integration" TIMEOUT 90)
            add_test(NAME BootstrapLifecycle COMMAND ${CMAKE_COMMAND}
                "-DELITE=$<TARGET_FILE:elite_cli>" "-DDRIVER=$<TARGET_FILE:elite_bootstrap>"
                "-DOPT=${ELITE_OPT}"
                -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckLifecycle.cmake")
            set_tests_properties(BootstrapLifecycle PROPERTIES LABELS "bootstrap;integration" TIMEOUT 90)
            add_test(NAME BootstrapVectorSpecialize COMMAND ${CMAKE_COMMAND}
                "-DELITE=$<TARGET_FILE:elite_cli>" "-DDRIVER=$<TARGET_FILE:elite_bootstrap>"
                -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckVectorSpecialize.cmake")
            set_tests_properties(BootstrapVectorSpecialize PROPERTIES LABELS "bootstrap" TIMEOUT 60)
            add_test(NAME BootstrapResult COMMAND ${CMAKE_COMMAND}
                "-DELITE=$<TARGET_FILE:elite_cli>" "-DDRIVER=$<TARGET_FILE:elite_bootstrap>"
                "-DOPT=${ELITE_OPT}"
                -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckResult.cmake")
            set_tests_properties(BootstrapResult PROPERTIES LABELS "bootstrap;integration" TIMEOUT 90)
            add_test(NAME BootstrapCHeader COMMAND ${CMAKE_COMMAND}
                -DELITE=$<TARGET_FILE:elite_cli> -DDRIVER=$<TARGET_FILE:elite_bootstrap>
                -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckCHeader.cmake")
            set_tests_properties(BootstrapCHeader PROPERTIES LABELS "bootstrap;integration" TIMEOUT 90)
            function(add_elite_unit_suite suite expected)
                foreach(driver IN ITEMS elite_cli elite_bootstrap)
                    set(name "LibraryTest.${driver}.${suite}")
                    add_test(NAME ${name} COMMAND ${CMAKE_COMMAND}
                        "-DCOMPILER=$<TARGET_FILE:${driver}>"
                        "-DDRIVER=${driver}"
                        "-DSOURCE=${CMAKE_CURRENT_SOURCE_DIR}/unit/${suite}/main.e"
                        "-DOUTPUT=${CMAKE_CURRENT_BINARY_DIR}/${name}"
                        "-DEXPECTED=${expected}"
                        -P "${CMAKE_CURRENT_SOURCE_DIR}/unit/Run.cmake")
                    set_tests_properties(${name} PROPERTIES LABELS "unit;bootstrap" TIMEOUT 60)
                endforeach()
            endfunction()
            add_elite_unit_suite(pass 0)
            add_elite_unit_suite(fail 1)
            if(Python3_Interpreter_FOUND)
                if(TARGET EliteJIT)
                    add_test(NAME BootstrapGoldenCFunction COMMAND "${Python3_EXECUTABLE}"
                        "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckGoldenJit.py" "$<TARGET_FILE_DIR:golden_test>"
                        --case "C callback and variadic libc call"
                        --report "${CMAKE_CURRENT_BINARY_DIR}/bootstrap-callback.jsonl")
                    set_tests_properties(BootstrapGoldenCFunction PROPERTIES LABELS "bootstrap;golden;jit" TIMEOUT 60)
                endif()
                foreach(driver IN ITEMS elite_cli elite_bootstrap)
                    set(name "LibraryTest.${driver}.auto")
                    set(driver_args)
                    if(driver STREQUAL "elite_bootstrap")
                        set(driver_args --bootstrap)
                    endif()
                    add_test(NAME ${name} COMMAND "${Python3_EXECUTABLE}"
                        "${PROJECT_SOURCE_DIR}/library/test/run.py"
                        "${CMAKE_CURRENT_SOURCE_DIR}/unit/auto"
                        --compiler "$<TARGET_FILE:${driver}>"
                        ${driver_args}
                        --golden "${CMAKE_CURRENT_SOURCE_DIR}/unit/auto.golden")
                    set_tests_properties(${name} PROPERTIES LABELS "unit;bootstrap;golden" TIMEOUT 90)
                endforeach()
            endif()
        endif()
        foreach(example diamond macros)
            add_test(NAME ELP.link.${example} COMMAND ${CMAKE_COMMAND}
                -DELITE=$<TARGET_FILE:elite_cli> -DEXAMPLE=${example} -DNM=${ELITE_NM}
                -P "${CMAKE_CURRENT_SOURCE_DIR}/LinkELP.cmake")
            set_tests_properties(ELP.link.${example} PROPERTIES LABELS "integration;elp" TIMEOUT 60)
        endforeach()
        add_test(NAME NativeBuild COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -P "${CMAKE_CURRENT_SOURCE_DIR}/NativeBuild.cmake")
        add_test(NAME ServiceBuild COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -P "${CMAKE_CURRENT_SOURCE_DIR}/ServiceBuild.cmake")
        set_tests_properties(ServiceBuild PROPERTIES TIMEOUT 60)
        add_test(NAME BootstrapAst COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckAst.cmake")
        set_tests_properties(BootstrapAst PROPERTIES LABELS "bootstrap" TIMEOUT 90)
        add_test(NAME BootstrapSources COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckSources.cmake")
        add_test(NAME OptimizationLevels COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -P "${CMAKE_CURRENT_SOURCE_DIR}/Optimization.cmake")
        set_tests_properties(OptimizationLevels PROPERTIES LABELS "bootstrap" TIMEOUT 60)
        add_test(NAME CompilerOptimize COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DCOMPILER=${PROJECT_SOURCE_DIR}/compiler
            -P "${CMAKE_CURRENT_SOURCE_DIR}/CompilerOptimize.cmake")
        set_tests_properties(CompilerOptimize PROPERTIES TIMEOUT 240)
        add_test(NAME BootstrapDriver COMMAND ${CMAKE_COMMAND}
            -DLIBRARY=$<TARGET_FILE:EliteCompiler>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckDriver.cmake")
        add_test(NAME BootstrapSourceSpans COMMAND $<TARGET_FILE:elite_cli> --run
            "${CMAKE_CURRENT_SOURCE_DIR}/fixtures/bootstrap/SourceTest.e" WORKING_DIRECTORY "${PROJECT_SOURCE_DIR}")
        if(Python3_Interpreter_FOUND)
            add_test(NAME BootstrapParsedAst COMMAND "${Python3_EXECUTABLE}"
                "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckParsedAst.py" "${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap")
            set_tests_properties(BootstrapParsedAst PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        endif()
        add_executable(sdf_reference bootstrap/SdfReference.cpp)
        target_link_libraries(sdf_reference PRIVATE Elite)
        if(Python3_Interpreter_FOUND)
            add_test(NAME BootstrapELP COMMAND "${Python3_EXECUTABLE}"
                "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/check_elp.py" $<TARGET_FILE:elite_cli>
                "${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap")
            set_tests_properties(BootstrapELP PROPERTIES LABELS "bootstrap" TIMEOUT 120)
            add_executable(elp_ast_reference bootstrap/ElpAstReference.cpp)
            target_link_libraries(elp_ast_reference PRIVATE Elite)
            add_test(NAME BootstrapElpAst COMMAND "${Python3_EXECUTABLE}"
                "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/check_elp_ast.py" $<TARGET_FILE:elite_cli>
                "${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap" $<TARGET_FILE:elp_ast_reference>)
            set_tests_properties(BootstrapElpAst PROPERTIES LABELS "bootstrap;elp" TIMEOUT 150)
        endif()
        add_executable(lr_reference bootstrap/LrSdfReference.cpp)
        target_link_libraries(lr_reference PRIVATE Elite)
        add_test(NAME BootstrapAstImplode COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DREFERENCE=$<TARGET_FILE:lr_reference> -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckImplode.cmake")
        set_tests_properties(BootstrapAst BootstrapAstImplode PROPERTIES LABELS "bootstrap" TIMEOUT 90)
        if(Python3_Interpreter_FOUND)
            add_test(NAME BootstrapAstGoldens COMMAND "${Python3_EXECUTABLE}"
                "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckAst.py" "${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap")
            set_tests_properties(BootstrapAstGoldens PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        endif()
        add_test(NAME BootstrapLrGrammar COMMAND ${CMAKE_COMMAND} -DREFERENCE=$<TARGET_FILE:lr_reference>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/LrCheckGrammar.cmake")
        add_test(NAME BootstrapParser COMMAND ${CMAKE_COMMAND} -DREFERENCE=$<TARGET_FILE:lr_reference>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -DGOLDEN=$<TARGET_FILE:golden_test> -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckParser.cmake")
        add_test(NAME BootstrapLrSema COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -DGOLDEN=$<TARGET_FILE:golden_test> -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/LrCheckSema.cmake")
        set_tests_properties(BootstrapLrGrammar BootstrapParser BootstrapLrSema
            PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        file(MAKE_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/bootstrap-ownership")
        add_test(NAME BootstrapPolicies COMMAND ${CMAKE_COMMAND} -DDRIVER=$<TARGET_FILE:elite_bootstrap>
            -P "${CMAKE_CURRENT_SOURCE_DIR}/BootstrapPolicies.cmake")
        set_tests_properties(BootstrapPolicies PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        add_test(NAME BootstrapOwnership COMMAND ${CMAKE_COMMAND}
            -DELITE=$<TARGET_FILE:elite_bootstrap> -DPACKAGE=${PROJECT_SOURCE_DIR}/library/ownership
            -P "${CMAKE_CURRENT_SOURCE_DIR}/Ownership.cmake")
        set_tests_properties(BootstrapOwnership PROPERTIES LABELS "bootstrap" TIMEOUT 600
            WORKING_DIRECTORY "${CMAKE_CURRENT_BINARY_DIR}/bootstrap-ownership")
        add_test(NAME BootstrapPackages COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckPackages.cmake")
        add_test(NAME BootstrapSyntaxPackage COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckSyntaxPackage.cmake")
        set_tests_properties(BootstrapSyntaxPackage PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        add_test(NAME BootstrapVariant COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckVariant.cmake")
        set_tests_properties(BootstrapVariant PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        add_test(NAME BootstrapCrossTarget COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckCrossTarget.cmake")
        set_tests_properties(BootstrapCrossTarget PROPERTIES LABELS "bootstrap" TIMEOUT 90)
        add_test(NAME BootstrapComptime COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckComptime.cmake")
        set_tests_properties(BootstrapComptime PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        add_test(NAME BootstrapSema COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -DGOLDEN=$<TARGET_FILE:golden_test> -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckSema.cmake")
        add_test(NAME BootstrapStandardSema COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap -DSTANDARD_ONLY=ON
            -DGOLDEN=$<TARGET_FILE:golden_test> -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckSema.cmake")
        add_test(NAME BootstrapArchiveSema COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap -DARCHIVE_ONLY=ELP
            -DGOLDEN=$<TARGET_FILE:golden_test> -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckSema.cmake")
        add_test(NAME BootstrapRecordSema COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap -DRECORD_ONLY=Records
            -DGOLDEN=$<TARGET_FILE:golden_test> -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckSema.cmake")
        add_test(NAME BootstrapRuleSema COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap -DRULE_ONLY=Rule
            -DGOLDEN=$<TARGET_FILE:golden_test> -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckSema.cmake")
        add_test(NAME BootstrapInferenceSema COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap -DINFERENCE_ONLY=Inference
            -DGOLDEN=$<TARGET_FILE:golden_test> -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckSema.cmake")
        set_tests_properties(BootstrapSema BootstrapRuleSema BootstrapInferenceSema BootstrapStandardSema BootstrapArchiveSema BootstrapRecordSema PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        # Includes Stage 0 checking the entire bootstrap compiler, now including ELP ASTs.
        set_tests_properties(BootstrapPackages PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        foreach(suite IN ITEMS OOValidation Interfaces)
            add_test(NAME Bootstrap${suite} COMMAND ${CMAKE_COMMAND}
                -DELITE=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
                -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap -DSOURCE=${PROJECT_SOURCE_DIR}
                -P "${CMAKE_CURRENT_SOURCE_DIR}/${suite}.cmake")
            set_tests_properties(Bootstrap${suite} PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        endforeach()
        add_test(NAME BootstrapSyntax COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap -DJIT=$<TARGET_FILE:elite-jit>
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckSyntax.cmake")
        set_tests_properties(BootstrapSyntax PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        if(Python3_Interpreter_FOUND)
            add_test(NAME BootstrapSyntaxGoldens COMMAND "${Python3_EXECUTABLE}"
                "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckSyntax.py" $<TARGET_FILE:elite_cli>
                $<TARGET_FILE:elite_bootstrap> $<TARGET_FILE:elite-jit>)
            set_tests_properties(BootstrapSyntaxGoldens PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        endif()
        add_test(NAME BootstrapRecordIR COMMAND ${CMAKE_COMMAND}
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckRecordIR.cmake")
        set_tests_properties(BootstrapRecordIR PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        set(ssa_runner "${CMAKE_CURRENT_BINARY_DIR}/bootstrap_ssa_runner")
        add_test(NAME BootstrapBuildSSA COMMAND $<TARGET_FILE:elite_cli>
            --build "${CMAKE_CURRENT_SOURCE_DIR}/fixtures/bootstrap/SourceSSA.e" -o "${ssa_runner}")
        set_tests_properties(BootstrapBuildSSA PROPERTIES LABELS "bootstrap" TIMEOUT 180
            FIXTURES_SETUP bootstrap_ssa)
        foreach(suite IN ITEMS SourceSSA Arrays Slices EnumUnion Captures)
            add_test(NAME Bootstrap${suite} COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
                -DLLC=${ELITE_LLC} -DOPT=${ELITE_OPT} -DCC=${ELITE_CC} -DJIT=$<TARGET_FILE:elite-jit>
                -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap -DSSA_RUNNER=${ssa_runner}
                -DCXX=${CMAKE_CXX_COMPILER} -DRUNTIME=$<TARGET_FILE:runtime>
                -DGOLDEN=$<TARGET_FILE:golden_test> -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/Check${suite}.cmake")
            set_tests_properties(Bootstrap${suite} PROPERTIES LABELS "bootstrap" TIMEOUT 180
                FIXTURES_REQUIRED bootstrap_ssa)
        endforeach()
        # SourceSSA runs the full native and interpreter comparison corpus.
        set_tests_properties(BootstrapSourceSSA PROPERTIES TIMEOUT 360)
        add_test(NAME BootstrapGoldenAst COMMAND ${CMAKE_COMMAND} -DGOLDEN=$<TARGET_FILE:golden_test>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckGoldenAst.cmake")
        set_tests_properties(BootstrapGoldenAst PROPERTIES LABELS "bootstrap" TIMEOUT 180)
        set_property(TEST BootstrapGoldenAst BootstrapSourceSSA BootstrapSema BootstrapLrSema
            BootstrapInferenceSema BootstrapParser APPEND PROPERTY LABELS golden)
        add_test(NAME BootstrapGrammar COMMAND ${CMAKE_COMMAND} -DREFERENCE=$<TARGET_FILE:sdf_reference>
            -DDRIVER=${CMAKE_RUNTIME_OUTPUT_DIRECTORY}/elite-bootstrap
            -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckGrammar.cmake")
        set_tests_properties(BootstrapSources BootstrapDriver BootstrapSourceSpans BootstrapGrammar
            PROPERTIES LABELS "bootstrap" TIMEOUT 90)
        foreach(fixture Flow ${flow_fixtures})
            add_test(NAME Bootstrap${fixture} COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
                -Dfixture=${fixture} -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckFlow.cmake")
            set_tests_properties(Bootstrap${fixture} PROPERTIES LABELS "bootstrap" TIMEOUT 90)
        endforeach()
    endif()
    if(ELITE_LLC AND ELITE_OPT AND ELITE_NM)
        add_test(NAME GenericABI COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DLLC=${ELITE_LLC} -DOPT=${ELITE_OPT} -DNM=${ELITE_NM} -DRUNTIME=$<TARGET_FILE:runtime>
            -DCXX=${CMAKE_CXX_COMPILER} -P "${CMAKE_CURRENT_SOURCE_DIR}/GenericABI.cmake")
        add_test(NAME KnownGenericNative COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
            -DSOURCE=${PROJECT_SOURCE_DIR}/test/fixtures/known_generic.e
            -DELITE_RUN=ON -DOPT=${ELITE_OPT} -DLLC=${ELITE_LLC}
            -P "${CMAKE_CURRENT_SOURCE_DIR}/KnownGeneric.cmake")
        set_tests_properties(KnownGenericNative PROPERTIES TIMEOUT 30)
    endif()
    if(ELITE_LLC AND ELITE_CC)
        set(lower "${PROJECT_SOURCE_DIR}/compiler/codegen/llvm/Lower.e")
        add_custom_command(OUTPUT lower.o BYPRODUCTS lower.ll
            COMMAND elite_cli --emit-llvm "${lower}" > lower.ll
            COMMAND "${ELITE_LLC}" -filetype=obj -relocation-model=pic lower.ll -o lower.o
            DEPENDS elite_cli "${lower}" "${PROJECT_SOURCE_DIR}/compiler/codegen/llvm/api/Core.e" VERBATIM)
        add_executable(bootstrap_codegen bootstrap/TypedIR.cpp lower.o)
        target_include_directories(bootstrap_codegen SYSTEM PRIVATE ${LLVM_INCLUDE_DIRS})
        target_link_libraries(bootstrap_codegen PRIVATE Elite runtime ${llvm_libs})
        add_test(NAME BootstrapTypedIR COMMAND ${CMAKE_COMMAND} -DARCH=${CMAKE_SYSTEM_PROCESSOR}
            -DGEN=$<TARGET_FILE:bootstrap_codegen> -DELITE=$<TARGET_FILE:elite_cli>
            -DJIT=$<TARGET_FILE:elite-jit> -DLLC=${ELITE_LLC} -DCC=${ELITE_CC}
            -DGOLDEN=$<TARGET_FILE:golden_test> -P "${CMAKE_CURRENT_SOURCE_DIR}/bootstrap/CheckTypedIR.cmake")
        set_tests_properties(BootstrapTypedIR PROPERTIES LABELS "bootstrap;golden" TIMEOUT 60)
        if(TARGET LLVM)
            add_test(NAME BootstrapLLVM COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
                -DLLC=${ELITE_LLC} -DCC=${ELITE_CC} -DLLVM_LIB=$<TARGET_FILE:LLVM> -DJIT=$<TARGET_FILE:elite-jit>
                -P "${CMAKE_CURRENT_SOURCE_DIR}/BootstrapLLVM.cmake")
            set_tests_properties(BootstrapLLVM PROPERTIES LABELS "bootstrap" TIMEOUT 60)
        endif()
        add_executable(emit_interop CInterop.cpp)
        target_link_libraries(emit_interop PRIVATE EliteCodeGen)
        add_test(NAME CInterop COMMAND ${CMAKE_COMMAND} -DARCH=${CMAKE_SYSTEM_PROCESSOR} -DGEN=$<TARGET_FILE:emit_interop> -DELITE=$<TARGET_FILE:elite_cli>
            -DRUNTIME=$<TARGET_FILE:runtime> -DLLC=${ELITE_LLC} -DCC=${ELITE_CC} -DCXX=${CMAKE_CXX_COMPILER} -P "${CMAKE_CURRENT_SOURCE_DIR}/CInterop.cmake")
    endif()
endif()

if(TARGET EliteJIT)
    add_executable(jit_test JIT.cpp)
    target_link_libraries(jit_test PRIVATE EliteJIT zeroerr)
    add_test(NAME JIT COMMAND jit_test)
    file(GLOB jit_golden_files CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/golden/jit/*.golden")
    foreach(path IN LISTS jit_golden_files)
        get_filename_component(name "${path}" NAME_WE)
        add_test(NAME "Golden.jit.${name}" COMMAND golden_test "${path}")
        set_tests_properties("Golden.jit.${name}" PROPERTIES LABELS "golden;integration;jit" TIMEOUT 60)
    endforeach()
endif()

add_test(NAME PackageDirectory COMMAND elite_cli "${CMAKE_CURRENT_SOURCE_DIR}/fixtures/packages/app")
set_tests_properties(PackageDirectory PROPERTIES PASS_REGULAR_EXPRESSION "std/math/api.e: 1 IR declarations")
add_test(NAME SingleSourceFile COMMAND elite_cli "${CMAKE_CURRENT_SOURCE_DIR}/fixtures/packages/app/main.e")
set_tests_properties(SingleSourceFile PROPERTIES PASS_REGULAR_EXPRESSION "app/main.e: 1 IR declarations")

if(TARGET elite_oo)
    add_test(NAME DynamicObjects COMMAND ${CMAKE_COMMAND}
        -DELITE=$<TARGET_FILE:elite_cli> -DLIB=$<TARGET_FILE:elite_oo>
        -DSOURCE=${PROJECT_SOURCE_DIR} -P "${CMAKE_CURRENT_SOURCE_DIR}/Objects.cmake")
    set_tests_properties(DynamicObjects PROPERTIES LABELS "integration;jit" TIMEOUT 60)
endif()

add_test(NAME Stage0Policies COMMAND ${CMAKE_COMMAND} -DDRIVER=$<TARGET_FILE:elite_cli>
    -DCAN_RUN=$<TARGET_EXISTS:EliteJIT>
    -P "${CMAKE_CURRENT_SOURCE_DIR}/BootstrapPolicies.cmake")
add_test(NAME OwnershipChecks COMMAND elite_cli --check "${PROJECT_SOURCE_DIR}/test/fixtures/ownership_cases/valid")
add_test(NAME OwnershipRejectMove COMMAND elite_cli --check "${PROJECT_SOURCE_DIR}/test/fixtures/ownership_cases/invalid/move.e")
set_tests_properties(OwnershipRejectMove PROPERTIES PASS_REGULAR_EXPRESSION "conflicting borrow for file")
add_test(NAME OwnershipExample COMMAND elite_cli --check "${PROJECT_SOURCE_DIR}/examples/ownership/basic")
add_test(NAME OwnershipIntegration COMMAND ${CMAKE_COMMAND}
    -DELITE=$<TARGET_FILE:elite_cli> -DPACKAGE=${PROJECT_SOURCE_DIR}/library/ownership
    -P "${CMAKE_CURRENT_SOURCE_DIR}/Ownership.cmake")
add_test(NAME OwnershipInterop COMMAND elite_cli --check "${PROJECT_SOURCE_DIR}/examples/ownership/interop/main.e")

add_test(NAME ObjectValidation COMMAND ${CMAKE_COMMAND}
    -DELITE=$<TARGET_FILE:elite_cli> -DSOURCE=${PROJECT_SOURCE_DIR}
    -P "${CMAKE_CURRENT_SOURCE_DIR}/OOValidation.cmake")
set_tests_properties(ObjectValidation PROPERTIES LABELS "integration" TIMEOUT 90)

if(TARGET EliteJIT)
    if(TARGET elite_bootstrap)
        set(flow_driver "-DDRIVER=$<TARGET_FILE:elite_bootstrap>")
    endif()
    add_test(NAME PublicDataflow COMMAND ${CMAKE_COMMAND} ${flow_driver} -DELITE=$<TARGET_FILE:elite_cli>
        -P "${CMAKE_CURRENT_SOURCE_DIR}/PublicDataflow.cmake")
    add_test(NAME ObjectInterfaces COMMAND ${CMAKE_COMMAND}
        -DELITE=$<TARGET_FILE:elite_cli> -DSOURCE=${PROJECT_SOURCE_DIR}
        -P "${CMAKE_CURRENT_SOURCE_DIR}/Interfaces.cmake")
    set_tests_properties(ObjectInterfaces PROPERTIES LABELS "integration;jit" TIMEOUT 90)
endif()

if(TARGET EliteJIT)
    add_test(NAME StandardLibrary COMMAND ${CMAKE_COMMAND}
        -DELITE=$<TARGET_FILE:elite_cli> -DSOURCE=${PROJECT_SOURCE_DIR}
        -P "${CMAKE_CURRENT_SOURCE_DIR}/StandardLibrary.cmake")
    set_tests_properties(StandardLibrary PROPERTIES LABELS "integration;jit" TIMEOUT 120)
endif()

add_test(NAME TypeInference COMMAND ${CMAKE_COMMAND}
    -DELITE=$<TARGET_FILE:elite_cli> -DPACKAGE=${PROJECT_SOURCE_DIR}/library/inference
    -P "${CMAKE_CURRENT_SOURCE_DIR}/Inference.cmake")

add_test(NAME BinaryPackages COMMAND ${CMAKE_COMMAND} -DELITE=$<TARGET_FILE:elite_cli>
    -Droot=${PROJECT_SOURCE_DIR} -Djit=${ELITE_BUILD_CODEGEN} -Dnative=${ELITE_LLC}
    -P "${CMAKE_CURRENT_SOURCE_DIR}/ELP.cmake")

add_test(NAME VariableFlow COMMAND ${CMAKE_COMMAND}
    -DELITE=$<TARGET_FILE:elite_cli> -DPACKAGE=${PROJECT_SOURCE_DIR}/examples/packages/dataflow
    -P "${CMAKE_CURRENT_SOURCE_DIR}/VariableFlow.cmake")
add_test(NAME ProjectImports COMMAND ${CMAKE_COMMAND}
    -DELITE=$<TARGET_FILE:elite_cli> -P "${CMAKE_CURRENT_SOURCE_DIR}/ProjectImports.cmake")
add_test(NAME NamespaceVisibility COMMAND ${CMAKE_COMMAND}
    -DELITE=$<TARGET_FILE:elite_cli> -DSOURCE=${PROJECT_SOURCE_DIR}
    -P "${CMAKE_CURRENT_SOURCE_DIR}/Namespaces.cmake")

add_executable(call_safety_bench EXCLUDE_FROM_ALL ../tools/CallSafetyBench.cpp)
target_link_libraries(call_safety_bench PRIVATE Elite)
add_test(NAME ResourceContracts COMMAND ${CMAKE_COMMAND}
    -DELITE=$<TARGET_FILE:elite_cli> -DSOURCE=${PROJECT_SOURCE_DIR}
    -P "${CMAKE_CURRENT_SOURCE_DIR}/ResourceContracts.cmake")
add_test(NAME CallConstraints COMMAND ${CMAKE_COMMAND}
    -DELITE=$<TARGET_FILE:elite_cli> -DSOURCE=${PROJECT_SOURCE_DIR}
    -P "${CMAKE_CURRENT_SOURCE_DIR}/CallConstraints.cmake")
add_test(NAME FunctionDomains COMMAND ${CMAKE_COMMAND}
    -DELITE=$<TARGET_FILE:elite_cli> -P "${CMAKE_CURRENT_SOURCE_DIR}/FunctionDomains.cmake")

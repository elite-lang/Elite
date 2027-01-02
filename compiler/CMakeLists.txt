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

set(compiler_sources
    main.e
    analysis/dataflow/Flow.e
    ast/Catalog.e
    ast/IrSchema.e
    ast/Print.e
    ast/Schema.e
    ast/Tree.e
    codegen/Arrays.e
    codegen/Objects.e
    codegen/llvm/ClosureLifetime.e
    codegen/llvm/Lower.e
    codegen/llvm/Native.e
    codegen/llvm/Run.e
    codegen/llvm/Scalar.e
    codegen/llvm/api/Core.e
    driver/CHeader.e
    driver/Driver.e
    driver/SSA.e
    driver/Typed.e
    elp/AstCodec.e
    elp/Binary.e
    elp/Manifest.e
    elp/Package.e
    ir/flow/Graph.e
    ir/flow/Values.e
    ir/ssa/Build.e
    ir/ssa/Scalar.e
    ir/typed/Model.e
    ir/typed/Module.e
    ir/typed/Objects.e
    package/Archive.e
    package/Imports.e
    package/Loader.e
    package/Sources.e
    package/Standard.e
    package/SyntaxArchive.e
    package/Templates.e
    parser/grammar/Compile.e
    parser/grammar/Dump.e
    parser/grammar/Elite.e
    parser/grammar/Link.e
    parser/grammar/Lower.e
    parser/grammar/Objects.e
    parser/grammar/Reader.e
    parser/grammar/Result.e
    parser/grammar/Validate.e
    parser/grammar/Variant.e
    parser/implode/Bindings.e
    parser/implode/Construct.e
    parser/implode/Extensions.e
    parser/implode/Implode.e
    parser/implode/Syntax.e
    parser/sglr/Context.e
    parser/sglr/Forest.e
    parser/sglr/Recovery.e
    parser/sglr/Sglr.e
    parser/sglr/Table.e
    source/Diagnostic.e
    source/SourceFile.e
    translater/Annotations.e
    translater/Extensions.e
    translater/FunctionFactories.e
    translater/Macros.e
    translater/Namespaces.e
    translater/ObjectSource.e
    translater/ObjectViews.e
    translater/Project.e
    translater/Reflection.e
    translater/ResultRules.e
    translater/Script.e
    translater/Semantics.e
    translater/Source.e
    translater/Templates.e
    translater/VariantRules.e
    translater/declarations/Generics.e
    translater/declarations/Layout.e
    translater/declarations/Lifecycle.e
    translater/declarations/MetaLayout.e
    translater/declarations/Objects.e
    translater/declarations/Reflection.e
    translater/declarations/RuleEval.e
    translater/declarations/Scope.e
    translater/declarations/SemanticContext.e
    translater/declarations/StdExpand.e
    translater/declarations/Syntax.e
    translater/declarations/TargetLayout.e
    translater/expressions/Expressions.e
    translater/ownership/Check.e
    translater/statements/Statements.e
    translater/typed/Build.e
    translater/typed/Builders.e
    translater/typed/Frame.e
    translater/typed/Types.e
    typesystem/constraints/Constraints.e
    typesystem/inference/Policy.e
    typesystem/inference/Shapes.e
    typesystem/types/Types.e
)
set(sources "")
foreach(source IN LISTS compiler_sources)
    list(APPEND sources "${CMAKE_CURRENT_SOURCE_DIR}/${source}")
endforeach()
add_custom_command(OUTPUT driver.o BYPRODUCTS driver.ll
    COMMAND "${seed}" --emit-llvm "$<$<CONFIG:Release,RelWithDebInfo>:-O2>" "${CMAKE_CURRENT_SOURCE_DIR}" > driver.ll
    COMMAND_EXPAND_LISTS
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

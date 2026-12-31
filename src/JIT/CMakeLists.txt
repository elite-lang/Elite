add_library(EliteJIT JIT.cpp)
target_link_libraries(EliteJIT PUBLIC EliteCodeGen PRIVATE runtime)
if(NOT TARGET LLVM)
    llvm_map_components_to_libnames(jit_libs OrcJIT AsmParser native)
    target_link_libraries(EliteJIT PRIVATE ${jit_libs})
endif()

add_executable(elite-jit main.cpp)
target_link_libraries(elite-jit PRIVATE EliteJIT)

execute_process(COMMAND "${GEN}" --header OUTPUT_FILE interop.h COMMAND_ERROR_IS_FATAL ANY)
set(source "${CMAKE_CURRENT_LIST_DIR}/../examples/interop/interop.e")
execute_process(COMMAND "${ELITE}" --emit-c-header "${source}" OUTPUT_FILE score.h COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${ELITE}" --emit-llvm "${source}" OUTPUT_FILE score.ll COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${LLC}" -filetype=obj -relocation-model=pic score.ll -o score.o
                COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${GEN}" OUTPUT_FILE interop.ll COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${LLC}" -filetype=obj -relocation-model=pic interop.ll -o interop.o
                COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CC}" -std=c11 -Werror -I. "${CMAKE_CURRENT_LIST_DIR}/CInterop.c" interop.o score.o -o interop
                COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND ./interop COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CXX}" -std=c++20 -Werror -I. -x c++ -c "${CMAKE_CURRENT_LIST_DIR}/CInterop.c"
                -o caller.o COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CXX}" caller.o interop.o score.o -o interop_cpp COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND ./interop_cpp COMMAND_ERROR_IS_FATAL ANY)

if(ARCH MATCHES "^(x86_64|amd64|AMD64)$")
    set(source "${CMAKE_CURRENT_LIST_DIR}/../examples/interop/c_abi.e")
    execute_process(COMMAND "${ELITE}" --emit-c-header "${source}" OUTPUT_FILE c_abi.h COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${ELITE}" --emit-llvm "${source}" OUTPUT_FILE c_abi.ll COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${LLC}" -filetype=obj -relocation-model=pic c_abi.ll -o c_abi.o COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${CC}" -std=c11 -Wall -Werror -I. "${CMAKE_CURRENT_LIST_DIR}/CAbi.c" c_abi.o -o c_abi
                    COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND ./c_abi COMMAND_ERROR_IS_FATAL ANY)
endif()

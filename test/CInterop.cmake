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

# String arguments can start at any byte. A returned SSO value must survive
# the Elite stack frame, and a long result must survive dropping its input.
file(WRITE string_abi.e [=[
@c func decorate(s: String) -> String { return s + "!"; }
@c func twice(s: String) -> String { return decorate(decorate(s)); }
]=])
file(WRITE string_abi.c [=[
#include "string_abi.h"
#include <string.h>
int main(void) {
    _Alignas(8) char input[] = "_1234567890123456789";
    const char *small = twice(input + 17);
    const char *large = twice(input + 1);
    memset(input, 0, sizeof input);
    int error = strcmp(small, "789!!") || strcmp(large, "1234567890123456789!!");
    elite_string_free(small);
    elite_string_free(large);
    return error;
}
]=])
execute_process(COMMAND "${ELITE}" --emit-c-header string_abi.e OUTPUT_FILE string_abi.h COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${ELITE}" --emit-llvm string_abi.e OUTPUT_FILE string_abi.ll COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${LLC}" -filetype=obj -relocation-model=pic string_abi.ll -o string_abi.o COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CC}" -std=c11 -Werror -c string_abi.c -o string_c.o COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CXX}" string_c.o string_abi.o "${RUNTIME}" -o string_abi COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND ./string_abi COMMAND_ERROR_IS_FATAL ANY)

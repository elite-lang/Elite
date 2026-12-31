execute_process(COMMAND "${GEN}" OUTPUT_FILE interop.ll COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${LLC}" -filetype=obj -relocation-model=pic interop.ll -o interop.o
                COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${CC}" "${CMAKE_CURRENT_LIST_DIR}/CInterop.c" interop.o -o interop
                COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND ./interop COMMAND_ERROR_IS_FATAL ANY)

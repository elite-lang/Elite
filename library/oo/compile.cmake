execute_process(COMMAND "${ELITE}" --emit-llvm "${CMAKE_CURRENT_LIST_DIR}/src/objects.e"
                OUTPUT_FILE objects.ll COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${LLC}" -relocation-model=pic -filetype=obj objects.ll -o objects.o
                COMMAND_ERROR_IS_FATAL ANY)

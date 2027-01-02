if(NOT DEFINED fixture)
    set(fixture Flow)
endif()
set(source "${CMAKE_CURRENT_LIST_DIR}/../fixtures/bootstrap/${fixture}.e")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap-${fixture}")
file(MAKE_DIRECTORY "${work}")
execute_process(COMMAND "${ELITE}" --run "${source}" --
    WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${ELITE}" --build "${source}" -o "${work}/flow"
    WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/flow"
    WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)

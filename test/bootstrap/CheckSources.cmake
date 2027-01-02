# First self-hosting workload: compile Elite's source discovery tool, then run
# it outside the source tree. Check both execution paths against CMake.
set(root "${CMAKE_CURRENT_LIST_DIR}/../..")
set(source "${root}/examples/stdlib/sources.e")
set(modules "${root}/library/std/modules")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap-sources")
file(MAKE_DIRECTORY "${work}")
set(scanner "${work}/sources")
execute_process(COMMAND "${ELITE}" --build "${source}" -o "${scanner}"
                WORKING_DIRECTORY "${work}" COMMAND_ERROR_IS_FATAL ANY)

file(GLOB files LIST_DIRECTORIES false RELATIVE "${modules}" "${modules}/*.e")
set(expected "")
foreach(file IN LISTS files)
    if(NOT IS_SYMLINK "${modules}/${file}")
        get_filename_component(name "${file}" NAME_WLE)
        string(APPEND expected "${name}\n")
    endif()
endforeach()
if(expected STREQUAL "")
    message(FATAL_ERROR "No Elite standard library modules found in ${modules}")
endif()

function(check_sources mode)
    execute_process(COMMAND ${ARGN} "${modules}" WORKING_DIRECTORY "${work}"
                    OUTPUT_VARIABLE actual COMMAND_ERROR_IS_FATAL ANY)
    if(NOT actual STREQUAL expected)
        message(FATAL_ERROR "${mode} source list differs. Expected\n${expected}Got\n${actual}")
    endif()
endfunction()

check_sources(native "${scanner}")
check_sources(JIT "${ELITE}" --run "${source}" --)

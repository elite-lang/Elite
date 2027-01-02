cmake_minimum_required(VERSION 3.20)
include("${CMAKE_CURRENT_LIST_DIR}/Golden.cmake")
set(root "${CMAKE_CURRENT_LIST_DIR}/../..")
set(grammar "${root}/src/Parser/Elite.sdf3")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap semantic checks")
file(MAKE_DIRECTORY "${work}/app" "${work}/lib" "${work}/inference")
file(COPY "${CMAKE_CURRENT_LIST_DIR}/../fixtures/bootstrap/sema/" DESTINATION "${work}")
configure_file("${root}/library/inference/rules.e" "${work}/inference/rules.e" COPYONLY)
set(path "${work}/app/main.e")

# Check success and failure independently, so two crashes or two rejections
# cannot count as a match. Match the Stage 0 error category where applicable.
function(compare source expected)
    file(WRITE "${path}" "${source}")
    execute_process(COMMAND "${ELITE}" --check "${path}" WORKING_DIRECTORY "/"
        RESULT_VARIABLE refStatus ERROR_VARIABLE refError OUTPUT_QUIET)
    execute_process(COMMAND "${DRIVER}" --types "${grammar}" "${path}" WORKING_DIRECTORY "/"
        RESULT_VARIABLE status ERROR_VARIABLE error OUTPUT_VARIABLE types)
    if(expected STREQUAL "ok")
        if(NOT status STREQUAL "0" OR NOT refStatus STREQUAL "0" OR NOT error STREQUAL ""
           OR (ARGC GREATER 2 AND NOT types MATCHES "${ARGV2}"))
            message(FATAL_ERROR "${source}: Stage 0 ${refStatus} ${refError} driver ${status} ${error} [${types}] expected ${ARGV2}")
        endif()
    else()
        set(reason "${expected}")
        if(ARGC GREATER 2)
            set(reason "${ARGV2}")
        endif()
        if(NOT refStatus STREQUAL "1" OR NOT status STREQUAL "1" OR NOT types STREQUAL ""
           OR NOT refError MATCHES "${expected}" OR NOT error MATCHES "${reason}" OR NOT error MATCHES "main.e:[0-9]+:[0-9]+:")
            message(FATAL_ERROR "${source}: Stage 0 ${refStatus} ${refError} driver ${status} ${error} expected ${expected} / ${reason}")
        endif()
    endif()
endfunction()

# Compare inferred local types directly against the references emitted
# by Stage 0, including a branch join and a generic instantiation.
function(compare_type source name bootstrapType irType)
    compare("${source}" ok "${name}: ${bootstrapType}\n")
    execute_process(COMMAND "${ELITE}" --emit-ir "${path}" WORKING_DIRECTORY "/"
        OUTPUT_VARIABLE ir COMMAND_ERROR_IS_FATAL ANY)
    if(NOT ir MATCHES "LocalRefExpr : ${irType} @${name}#[0-9]+ ")
        message(FATAL_ERROR "No Stage 0 local ${name} of type ${irType} in ${ir}")
    endif()
endfunction()

# Check real bootstrap code using the new semantic pass, not only fixtures.
set(self "${root}/compiler/sema/Types.e")
execute_process(COMMAND "${ELITE}" --check "${self}" WORKING_DIRECTORY "/"
    OUTPUT_QUIET COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${DRIVER}" --check "${grammar}" "${self}" WORKING_DIRECTORY "/"
    OUTPUT_VARIABLE result COMMAND_ERROR_IS_FATAL ANY)
if(NOT result STREQUAL "checked\n")
    message(FATAL_ERROR "Self-check returned [${result}]")
endif()

function(run_case id source expected)
    if(expected STREQUAL "local" AND ARGC EQUAL 6)
        compare_type("${source}" "${ARGV3}" "${ARGV4}" "${ARGV5}")
    elseif(ARGC EQUAL 4)
        string(REPLACE [=[\n]=] "\n" pattern "${ARGV3}")
        compare("${source}" "${expected}" "${pattern}")
    elseif(ARGC EQUAL 3)
        compare("${source}" "${expected}")
    else()
        message(FATAL_ERROR "Invalid semantic expectation for ${id}")
    endif()
endfunction()
run_goldens(sema)

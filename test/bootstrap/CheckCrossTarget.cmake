cmake_minimum_required(VERSION 3.20)
set(work "${CMAKE_CURRENT_BINARY_DIR}/cross target")
set(grammar "${CMAKE_CURRENT_LIST_DIR}/../../src/Parser/Elite.e")
file(MAKE_DIRECTORY "${work}")
set(source "${work}/main.e")
file(WRITE "${source}" [=[
@comptime if (target.arch == Arch.ARM64 && target.os == Platform.Linux) {
    func main() -> Int { return 42; }
} else {
    @comptime if (target.pointerWidth == 32) {
        func main() -> Int { return sizeOf(String); }
    } else { func main() -> Int { return 0; } }
}
]=])
function(check_target tool triple magic value)
    set(args "${source}")
    if(tool STREQUAL "DRIVER")
        list(PREPEND args "${grammar}")
    endif()
    set(cmd "${CMAKE_COMMAND}" -E env "ELITE_TARGET_TRIPLE=${triple}" "${${tool}}")
    execute_process(COMMAND ${cmd} --emit-llvm ${args}
        OUTPUT_VARIABLE ir COMMAND_ERROR_IS_FATAL ANY)
    if(NOT ir MATCHES "target triple = \"${triple}\"" OR NOT ir MATCHES "target datalayout =" OR
       NOT ir MATCHES "ret i32 ${value}([^0-9]|$)")
        message(FATAL_ERROR "${tool} incorrect target layout or branch for ${triple}: ${ir}")
    endif()
    set(obj "${work}/${tool}.o")
    execute_process(COMMAND ${cmd} --build ${args} -o "${obj}" COMMAND_ERROR_IS_FATAL ANY)
    file(READ "${obj}" header LIMIT 20 HEX)
    if(NOT header MATCHES "^${magic}")
        message(FATAL_ERROR "${tool} unexpected ${triple} object header ${header}")
    endif()
    execute_process(COMMAND ${cmd} --run "${source}" RESULT_VARIABLE status ERROR_VARIABLE error)
    if(NOT status STREQUAL "1" OR NOT error MATCHES "host JIT")
        message(FATAL_ERROR "${tool} did not reject foreign JIT: ${error}")
    endif()
endfunction()

foreach(tool IN ITEMS ELITE DRIVER)
    check_target(${tool} aarch64-unknown-linux-gnu "7f454c460201......................00b700" 42)
    check_target(${tool} i686-pc-windows-msvc "4c01" 16)
endforeach()

# Exercise the linker hook without a target libc. The entry stub calls the
# generated main and exits through the Linux AArch64 system call interface.
find_program(arm_as aarch64-linux-gnu-as)
find_program(arm_ld aarch64-linux-gnu-ld)
find_program(arm_qemu qemu-aarch64)
if(arm_as AND arm_ld AND arm_qemu)
    file(WRITE "${work}/start.s" [=[
.global _start
_start:
    bl main
    mov x8, #93
    svc #0
]=])
    execute_process(COMMAND "${arm_as}" "${work}/start.s" -o "${work}/start.o"
        COMMAND_ERROR_IS_FATAL ANY)
    file(WRITE "${work}/link" "#!/bin/sh\nexec \"$ARM_LD\" \"$ARM_START\" \"$@\"\n")
    file(CHMOD "${work}/link" PERMISSIONS OWNER_READ OWNER_WRITE OWNER_EXECUTE)
    foreach(tool IN ITEMS ELITE DRIVER)
        set(args "${source}")
        if(tool STREQUAL "DRIVER")
            list(PREPEND args "${grammar}")
        endif()
        set(exe "${work}/${tool}-arm")
        execute_process(COMMAND "${CMAKE_COMMAND}" -E env ELITE_TARGET_TRIPLE=aarch64-unknown-linux-gnu
            "ELITE_TARGET_LINKER=${work}/link" "ARM_LD=${arm_ld}" "ARM_START=${work}/start.o"
            "${${tool}}" --build ${args} -o "${exe}" COMMAND_ERROR_IS_FATAL ANY)
        execute_process(COMMAND "${arm_qemu}" "${exe}" RESULT_VARIABLE result)
        if(NOT result STREQUAL "42")
            message(FATAL_ERROR "${tool} returned ${result} under QEMU")
        endif()
    endforeach()
endif()

# Reuse a source path across widths. An inactive import must stay unresolved.
set(source "${work}/layout.e")
file(WRITE "${source}" [=[
@comptime if (false) { import missing.unselected; }
struct Handle { let p: *Int; }
func main() -> Int { return sizeOf(Handle); }
]=])
foreach(tool IN ITEMS ELITE DRIVER)
    check_target(${tool} i686-pc-windows-msvc "4c01" 4)
    check_target(${tool} aarch64-unknown-linux-gnu "7f454c460201......................00b700" 8)
endforeach()

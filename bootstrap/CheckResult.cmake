cmake_minimum_required(VERSION 3.20)
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap result")
file(MAKE_DIRECTORY "${work}")
set(path "${work}/main.e")
set(grammar "${CMAKE_CURRENT_LIST_DIR}/../src/Parser/Elite.sdf3")

function(compare source)
    file(WRITE "${path}" "${source}\n")
    foreach(compiler IN ITEMS "${ELITE}" "${DRIVER}")
        execute_process(COMMAND "${compiler}" --run "${path}" WORKING_DIRECTORY "${CMAKE_CURRENT_LIST_DIR}/.."
                        RESULT_VARIABLE result OUTPUT_VARIABLE output TIMEOUT 15)
        if(NOT result STREQUAL "42")
            message(FATAL_ERROR "${compiler} returned ${result}, expected 42 for ${source}\n${output}")
        endif()
    endforeach()
    execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${path}"
                    WORKING_DIRECTORY "${CMAKE_CURRENT_LIST_DIR}/.." OUTPUT_FILE "${work}/module.ll" COMMAND_ERROR_IS_FATAL ANY)
    if(OPT)
        execute_process(COMMAND "${OPT}" -passes=verify -disable-output "${work}/module.ll"
                        COMMAND_ERROR_IS_FATAL ANY)
    endif()
endfunction()

compare([=[
import syntax library.result;
specialize Size = std.Result(Int, Int);
func main() -> Int {
    let x = okSize(42);
    if (x.isOk()) { return x.valueOr(0); }
    return 1;
}
]=])
compare([=[
import syntax library.result;
specialize Size = std.Result(Int, Int);
func half(n: Int) -> Size {
    if (n < 0) { return errSize(1); }
    return okSize(n);
}
func twice(n: Int) -> Size {
    let x = half(n)?;
    return okSize(x + x);
}
func main() -> Int {
    let ok = twice(21);
    let bad = twice(-1);
    if (ok.isOk() && ok.valueOr(0) == 42 && bad.isError() && bad.errorOr(0) == 1) { return 42; }
    return 1;
}
]=])
compare([=[
struct Payload { let refs: Int; }
struct Box { let ptr: *Payload; }
func share(x: Box) -> Void { x.ptr.refs += 1; }
func main() -> Int {
    let b = Box(new Payload(1));
    share(b);
    return b.ptr.refs + 40;
}
]=])

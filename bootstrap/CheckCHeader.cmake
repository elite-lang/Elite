cmake_minimum_required(VERSION 3.20)
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap C headers")
file(MAKE_DIRECTORY "${work}")
set(path "${work}/main.e")
function(compare source expected)
    file(WRITE "${path}" "${source}\n")
    execute_process(COMMAND "${ELITE}" --emit-c-header "${path}"
        RESULT_VARIABLE result OUTPUT_VARIABLE header ERROR_VARIABLE error)
    execute_process(COMMAND "${DRIVER}" --emit-c-header "${path}"
        RESULT_VARIABLE actual OUTPUT_VARIABLE out ERROR_VARIABLE err)
    if(NOT result STREQUAL expected OR NOT actual STREQUAL result OR
       NOT out STREQUAL header OR NOT err STREQUAL error)
        message(FATAL_ERROR "${source}\nStage 0 (${result}): ${header}${error}\nBootstrap (${actual}): ${out}${err}")
    endif()
endfunction()

compare([=[
struct Point { let x: Int; let y: Int; }
enum Code: UInt16 { Good = 1 }
union Data { x: Float; flag: Bool; }
@c func point(x: Int, y: Int) -> Point { return Point(x, y); }
func inspect(p: *const Point, d: *Data) -> Code { return Code.Good; }
func consume(s: string, class: Float32) -> Void;
@private func hidden() -> Bool { return false; }
func main() -> Int { return 0; }
]=] 0)
compare([=[
func value(x: Int64) -> Int64 { return x; }
func value(x: Int) -> Int { return x; }
]=] 0)
compare("func switch() -> Int { return 0; }" 1)
compare([=[
struct Point { let x: Int; }
func point(x: Int) -> Point { return Point(x); }
]=] 1)

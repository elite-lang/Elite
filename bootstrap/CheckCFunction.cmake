cmake_minimum_required(VERSION 3.20)
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap C callbacks")
file(MAKE_DIRECTORY "${work}")
set(path "${work}/main.e")
set(grammar "${CMAKE_CURRENT_LIST_DIR}/../src/Parser/Elite.sdf3")

# Exercise both directions across a real C ABI boundary.
file(WRITE "${work}/callback.c" [=[
typedef int (*Unary)(int);
int visit(Unary fn, int n) { return fn(n); }
static int twice(int n) { return n * 2; }
Unary pick(void) { return twice; }
]=])
set(lib "${work}/callback.so")
execute_process(COMMAND "${CC}" -shared -fPIC "${work}/callback.c" -o "${lib}"
                COMMAND_ERROR_IS_FATAL ANY)

function(compare source)
    file(WRITE "${path}" "${source}\n")
    foreach(compiler IN ITEMS "${ELITE}" "${DRIVER}")
        execute_process(COMMAND "${compiler}" --run --load "${lib}" "${path}"
                        RESULT_VARIABLE result TIMEOUT 15)
        if(NOT result STREQUAL "42")
            message(FATAL_ERROR "${compiler} returned ${result}, expected 42 for ${source}")
        endif()
    endforeach()
    execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${path}"
                    OUTPUT_FILE "${work}/module.ll" COMMAND_ERROR_IS_FATAL ANY)
    if(OPT)
        execute_process(COMMAND "${OPT}" -passes=verify -disable-output "${work}/module.ll"
                        COMMAND_ERROR_IS_FATAL ANY)
    endif()
endfunction()

compare([=[
func visit(f: CFn(Int, Int), n: Int) -> Int;
func pick() -> CFn(Int, Int);
func main() -> Int {
    let doubleIt = pick();
    return doubleIt(visit((x: Int) => x + 1, 20));
}
]=])
compare([=[
func plus(x: Int) -> Int { return x + 1; }
func apply(f: CFn(Int, Int), n: Int) -> Int { return f(n); }
func make() -> CFn(Int, Int) { return (x: Int) => x * 2; }
func main() -> Int {
    let f: CFn(Int, Int) = make();
    return f(apply(plus, 20));
}
]=])
execute_process(COMMAND "${DRIVER}" --build "${grammar}" "${path}" -o "${work}/native"
                COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${work}/native" RESULT_VARIABLE native TIMEOUT 5)
if(NOT native STREQUAL "42")
    message(FATAL_ERROR "Native callback returned ${native}")
endif()

function(reject source diagnostic)
    file(WRITE "${path}" "${source}\n")
    execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${path}"
                    RESULT_VARIABLE status OUTPUT_VARIABLE ir ERROR_VARIABLE error)
    if(NOT status STREQUAL "1" OR NOT ir STREQUAL "" OR NOT error MATCHES "${diagnostic}")
        message(FATAL_ERROR "Expected ${diagnostic}, got ${status} ${ir} ${error}")
    endif()
endfunction()
reject("func main() -> Int { let n = 1; let f: CFn(Int, Int) = (x: Int) => x + n; return f(41); }" "cannot capture")
reject("func main() -> Int { let f: CFn(Int, Int) = (x: Int) => x; return f(); }" "Wrong argument count")
reject("func main() -> Int { let f: CFn(Int, Int) = (x: Int) => x; return f(true); }" "Argument type mismatch")
reject("func main() -> Int { let g: Fn(Int, Int) = (x: Int) => x; let f: CFn(Int, Int) = g; return f(42); }" "Initializer mismatch")
compare([=[
func apply(f: CFn(Int64, Int64), x: Int64) -> Int64 { return f(x); }
func main() -> Int {
    let size: CFn(String, Int) = (s: String) => len(s);
    if (apply((x: Int64) => x + 1, Int64(41)) == 42 && size("Elite") == 5) { return 42; }
    return 0;
}
]=])
compare([=[
func apply(f: CFn(*Void, Int), p: *Void) -> Int { return f(p); }
func code(p: *Void) -> Int { return 42; }
func main() -> Int {
    let p: *Void = null;
    return apply(code, p);
}
]=])

set(root "${CMAKE_CURRENT_BINARY_DIR}/standard-library")
file(MAKE_DIRECTORY "${root}")
file(WRITE "${root}/stdin" "Elite\r\n\n42")
function(run file code expected)
    execute_process(COMMAND "${ELITE}" --run "${file}"
        WORKING_DIRECTORY "${root}" INPUT_FILE "${root}/stdin"
        RESULT_VARIABLE status OUTPUT_VARIABLE output ERROR_VARIABLE errors)
    if(NOT status STREQUAL code OR NOT output STREQUAL expected)
        message(FATAL_ERROR "${file} returned ${status}, expected ${code}. stdout=[${output}] ${errors}")
    endif()
endfunction()
run("${SOURCE}/examples/stdlib/stdlib.e" 0 "sum = 42\n")
run("${SOURCE}/test/fixtures/stdlib/core.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/containers.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/io.e" 42 "Elite42\n")

# A local package wins over the embedded fallback.
file(MAKE_DIRECTORY "${root}/local/std")
file(WRITE "${root}/local/std/math.e" "func min(a: Int, b: Int) -> Int { return 42; }")
file(WRITE "${root}/local/main.e" "import std.math; func main() -> Int { return std.math.min(1, 2); }")
run("${root}/local/main.e" 42 "")

run("${SOURCE}/examples/stdlib/snapshots.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/collections.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/values.e" 42 "")

file(WRITE "${root}/names.e" "specialize Names = std.Set(String);")
file(WRITE "${root}/client.e" [=[
import names;
func main() -> Int {
    let a = makeNames();
    a.add("Expr");
    let b = a.clone();
    a.clear();
    if (b.contains("Expr") && a.size() == 0) { return 42; }
    return 1;
}
]=])
run("${root}/client.e" 42 "")

function(reject program reason)
    file(WRITE "${root}/bad.e" "${program}")
    execute_process(COMMAND "${ELITE}" --check "${root}/bad.e"
        RESULT_VARIABLE status ERROR_VARIABLE errors)
    if(NOT status STREQUAL "1" OR NOT errors MATCHES "${reason}")
        message(FATAL_ERROR "Expected ${reason} for ${program}, got ${status} ${errors}")
    endif()
endfunction()
reject("specialize M = std.Map(String);" "wrong type argument count")
reject("specialize M = std.NoSuchTemplate(Int);" "not a standard template")
reject("specialize M = std.Vector(Void);" "Void field")
reject("specialize V = std.Vector(Int); func bad() -> Void { let v = makeV(); v.push(true); }" "type mismatch")

run("${SOURCE}/test/fixtures/stdlib/text.e" 42 "")
file(MAKE_DIRECTORY "${root}/pkg" "${root}/pkg2")
run("${SOURCE}/test/fixtures/stdlib/fs.e" 42 "")
if(UNIX)
    file(CREATE_LINK "../pkg2" "${root}/pkg/link" SYMBOLIC)
    file(CREATE_LINK "../no-such-path" "${root}/pkg/broken" SYMBOLIC)
    run("${SOURCE}/test/fixtures/stdlib/symlink.e" 42 "")
endif()

file(MAKE_DIRECTORY "${root}/library/std/modules/subdir.e")
file(WRITE "${root}/library/std/modules/z.e" "")
file(WRITE "${root}/library/std/modules/a.e" "")
file(WRITE "${root}/library/std/modules/readme.txt" "")
if(UNIX)
    file(CREATE_LINK "a.e" "${root}/library/std/modules/linked.e" SYMBOLIC)
endif()
run("${SOURCE}/examples/stdlib/sources.e" 0 "a\nz\n")

set(argsSource "${SOURCE}/test/fixtures/stdlib/process.e")
run("${argsSource}" 42 "")
set(program "${ELITE}" --run "${argsSource}" --)
include("${CMAKE_CURRENT_LIST_DIR}/ProcessArgs.cmake")

run("${SOURCE}/test/fixtures/stdlib/result.e" 42 "")
run("${SOURCE}/examples/stdlib/results.e" 42 "")
set(result "specialize R = std.Result(Int, String);")
set(tryResult "import syntax library.result; ${result}")
reject("${result} func f() -> R { let x = okR(1)?; return okR(x); }" "unexpected input")
reject("${tryResult} func f() -> Int { let x = okR(1)?; return x; }" "errInt")
reject("${tryResult} func f() -> R { let x = 1?; return okR(x); }" "type mismatch")
reject("${tryResult} specialize S = std.Result(Int, Bool); func f() -> S { let x = okR(1)?; return okS(x); }" "type mismatch")

run("${SOURCE}/examples/stdlib/arena.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/arena.e" 42 "")
reject("import std.memory; specialize Items = std.Vector(Int); specialize Nodes = std.Arena(Items);" "lifecycle handlers")
reject("import std.memory; specialize Nodes = std.Arena(Int, Int);" "wrong type argument count")

run("${SOURCE}/examples/stdlib/hash.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/hash.e" 42 "")
reject("import std.hash; specialize Bad = std.HashMap(Int);" "wrong type argument count")
reject("import std.hash; specialize Bad = std.HashSet(Int, Int);" "wrong type argument count")

run("${SOURCE}/examples/stdlib/worklist.e" 42 "")
run("${SOURCE}/test/fixtures/stdlib/algorithms.e" 42 "")
reject("specialize Bad = std.Deque(Int, Int);" "wrong type argument count")

cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/..")
set(grammar "${root}/src/Parser/Elite.sdf3")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap variant")
file(MAKE_DIRECTORY "${work}")
set(sample "${root}/examples/basics/variant.e")
set(path "${work}/main.e")
set(program "${work}/variant")

# Neither the caller's working directory nor a local copy of the library
# should be needed to load the grammar and its expansion rules.
execute_process(COMMAND "${DRIVER}" --build "${grammar}" "${sample}" -o "${program}"
    WORKING_DIRECTORY "/" COMMAND_ERROR_IS_FATAL ANY)
execute_process(COMMAND "${program}" RESULT_VARIABLE actual TIMEOUT 5)
if(NOT actual STREQUAL "42")
    message(FATAL_ERROR "Native variant sample returned ${actual}, expected 42")
endif()

# Exercise a single-word payload in the JIT and keep the caller's local
# named subject distinct from the fresh match binding.
file(WRITE "${path}" [=[
import syntax library.variant;
variant Option { None, Some(value: Int) }
func read(item: Option) -> Int {
    let subject = 2;
    return match item {
        Option.None => subject,
        Option.Some(value) => value + subject,
    };
}
func main() -> Int { return read(Option.Some(15)) + read(Option.None); }
]=])
execute_process(COMMAND "${DRIVER}" --run "${path}" WORKING_DIRECTORY "/" RESULT_VARIABLE actual TIMEOUT 60)
if(NOT actual STREQUAL "19")
    message(FATAL_ERROR "Variant match returned ${actual}, expected 19")
endif()

# A variant-derived bound, a dynamic borrow and an escaping closure share
# one module. The array and closure allocators must coexist in LLVM IR.
file(WRITE "${path}" [=[
import syntax library.variant;
variant Step { Skip, Add(value: Int) }
func make(x: Int) -> Fn(Int, Int) { return (n: Int) => x + n; }
func delta(s: Step) -> Int {
    return match s { Step.Skip => 0, Step.Add(v) => v };
}
func main() -> Int {
    let n = delta(Step.Add(1));
    let a = new Int[4];
    defer delete[] a;
    let v = a[n:4];
    let f = make(40);
    v[n] = f(len(v) - 1);
    return a[2];
}
]=])
foreach(compiler IN ITEMS "${ELITE}" "${DRIVER}")
    set(args --build)
    if(compiler STREQUAL DRIVER)
        list(APPEND args "${grammar}")
    endif()
    execute_process(COMMAND "${compiler}" ${args} "${path}" -o "${program}"
        WORKING_DIRECTORY "/" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${program}" RESULT_VARIABLE actual TIMEOUT 5)
    if(NOT actual STREQUAL "42")
        message(FATAL_ERROR "${compiler} combined example returned ${actual}, expected 42")
    endif()
endforeach()

function(reject source reason)
    file(WRITE "${path}" "${source}\n")
    foreach(compiler IN ITEMS "${ELITE}" "${DRIVER}")
        execute_process(COMMAND "${compiler}" --check "${path}" WORKING_DIRECTORY "/"
            RESULT_VARIABLE status ERROR_VARIABLE error OUTPUT_QUIET)
        if(NOT status STREQUAL "1" OR NOT error MATCHES "${reason}")
            message(FATAL_ERROR "${compiler} expected ${reason}, got ${status} ${error}")
        endif()
    endforeach()
endfunction()

reject("import syntax library.variant; variant Choice { First, First }" "Duplicate variant case: First")
reject("import syntax library.variant; variant Choice { First, Second }
    func main() -> Int { let x = Choice.Other; return 0; }" "Unknown variant case: Choice.Other")
reject("variant Choice { First, Second } import syntax library.variant;" "[Uu]nexpected")
reject("func f() -> Int { import syntax library.variant; return 1; }
    variant Choice { First, Second }" "[Uu]nexpected")

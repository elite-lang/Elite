set(root "${CMAKE_CURRENT_BINARY_DIR}/call-constraints")
file(MAKE_DIRECTORY "${root}/app")
file(WRITE "${root}/.elite-root" "")
file(COPY "${SOURCE}/library/safety" DESTINATION "${root}")
function(check name diagnostic program)
    set(file "${root}/app/main.e")
    file(WRITE "${file}" "${program}")
    execute_process(COMMAND "${ELITE}" --check "${file}"
        RESULT_VARIABLE status OUTPUT_VARIABLE output ERROR_VARIABLE errors)
    if(diagnostic STREQUAL "")
        if(NOT status EQUAL 0)
            message(FATAL_ERROR "${name} failed: ${output} ${errors}")
        endif()
    elseif(status EQUAL 0 OR NOT "${errors}${output}" MATCHES "${diagnostic}")
        message(FATAL_ERROR "${name} expected ${diagnostic}: ${output} ${errors}")
    endif()
endfunction()
file(READ "${SOURCE}/examples/call_constraints/main.e" demo)
check(algebra "" "${demo}")
string(REPLACE "return inspect(p)" "return clear(p)" bad "${demo}")
check(nested "forbidden nested call" "${bad}")
check(append "forbidden nested call" "${demo}
let extra = safety.forbidDuring(visit, inspect);")
set(callback [=[
func read(p: *Int) -> Int { return *p; }
func reset(p: *Int) -> Int { *p = 0; return 0; }
let Allowed = functionsOf(read);
func apply(p: *Int, f: Fn(*Int, Int)) -> Int where f in Allowed { return f(p); }
]=])
check(member "" "${callback} func go(p: *Int) -> Int { return apply(p, read); }")
check(excluded "callback membership" "${callback} func go(p: *Int) -> Int { return apply(p, reset); }")
set(copy [=[
func copy(k: Int, a: Slice(Int), b: Slice(Int)) -> Int where disjoint(a, b) {
    return a[0] + b[0] + k;
}
]=])
check(adjacent "" "${copy} func go(v: Slice(Int), n: Int) -> Int { return copy(1, v[0:n], v[n:8]); }")
check(overlap "overlapping slices" "${copy} func go(v: Slice(Int)) -> Int { return copy(1, v[0:5], v[4:8]); }")
check(unknown "cannot prove disjoint" "${copy} func go(v: Slice(Int), w: Slice(Int)) -> Int { return copy(1, v[0:4], w[4:8]); }")
check(guard "" "${copy} func go(v: Slice(Int), n: Int, m: Int) -> Int {
    if (n <= m) { return copy(1, v[0:n], v[m:8]); } return 0;
}")
check(scope "cannot prove disjoint" "${copy} func go(v: Slice(Int), n: Int, m: Int) -> Int {
    if (n <= m) { return 0; } return copy(1, v[0:n], v[m:8]);
}")
check(forward "" "${copy} func wrap(x: Slice(Int), y: Slice(Int)) -> Int where disjoint(x, y) {
    return copy(1, y, x);
} func go(v: Slice(Int)) -> Int { return wrap(v[0:4], v[4:8]); }")
check(callbackRule "" "import safety; ${callback} let protect = safety.forbidDuring(apply, reset);
func go(p: *Int) -> Int { return apply(p, read); }")
check(callbackConflict "forbidden nested call" "import safety; ${callback} let protect = safety.forbidDuring(apply, read);
func go(p: *Int) -> Int { return apply(p, read); }")
set(wrappers "${copy}
@private func pass(x: Slice(Int), y: Slice(Int)) -> Int { return copy(1, y, x); }
@private func relay(x: Slice(Int), y: Slice(Int)) -> Int { return pass(y, x); }")
check(infer "" "${wrappers} func go(v: Slice(Int)) -> Int { return relay(v[0:4], v[4:8]); }")
check(inferredConflict "overlapping slices" "${wrappers} func go(v: Slice(Int)) -> Int { return relay(v[0:5], v[4:8]); }")
file(READ "${SOURCE}/examples/iterator_safety/main.e" iterator)
check(vector "" "${iterator}")
string(REPLACE "traverse(row, read)" "traverse(row, invalidate)" invalid "${iterator}")
check(invalidation "forbidden nested call" "${invalid}")
file(MAKE_DIRECTORY "${root}/buffers")
file(WRITE "${root}/buffers/main.e" [=[
import safety;
func copy(a: Slice(Int), b: Slice(Int)) -> Int { return a[0] + b[0]; }
let protect = safety.separateBuffers(copy);
]=])
check(imported "overlapping slices" "import buffers;
func go(v: Slice(Int)) -> Int { return buffers.copy(v[0:5], v[4:8]); }")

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

set(relays "${callback}
@private func pass(f: Fn(*Int, Int), p: *Int) -> Int { return apply(p, f); }
@private func relay(p: *Int, f: Fn(*Int, Int), n: Int) -> Int {
    if (n == 0) { return pass(f, p); }
    return relay(p, f, n - 1);
}")
check(callbackRelay "" "${relays} func go(p: *Int) -> Int { return relay(p, read, 2); }")
check(callbackRelayBad "relay: cannot prove callback membership"
    "${relays} func go(p: *Int) -> Int { return relay(p, reset, 2); }")
check(publicUnknown "callback membership" "${callback}
func forward(p: *Int, f: Fn(*Int, Int)) -> Int { return apply(p, f); }")
set(domains "${callback}
let Both = read | reset;
func either(p: *Int, f: Fn(*Int, Int)) -> Int where f in Both { return f(p); }")
check(publicNarrow "" "${domains}
func forward(p: *Int, f: Fn(*Int, Int)) -> Int where f in Allowed { return either(p, f); }")
check(publicWide "callback membership" "${domains}
func forward(p: *Int, f: Fn(*Int, Int)) -> Int where f in Both { return apply(p, f); }")
set(twoUses "${domains}
@private func twice(p: *Int, f: Fn(*Int, Int)) -> Int { return either(p, f) + apply(p, f); }")
check(commonMember "" "${twoUses} func go(p: *Int) -> Int { return twice(p, read); }")
check(notCommon "twice: cannot prove callback membership"
    "${twoUses} func go(p: *Int) -> Int { return twice(p, reset); }")
string(REPLACE "func traverse(row: Row, f: Fn(Row, Int, Int)) -> Int {"
    "let Readers = functionsOf(read);
func traverse(row: Row, f: Fn(Row, Int, Int)) -> Int where f in Readers {" bounded "${iterator}")
string(REPLACE "func sumRow(row: Row) -> Int { return traverse(row, read); }"
    "@private func via(f: Fn(Row, Int, Int), row: Row) -> Int { return traverse(row, f); }
func sumRow(row: Row) -> Int { return via(read, row); }" bounded "${bounded}")
check(vectorForward "" "${bounded}")
string(REPLACE "via(read, row)" "via(invalidate, row)" forbidden "${bounded}")
check(vectorForwardInvalid "via: cannot prove callback membership" "${forbidden}")

# Resolve nested offsets relative to the original slice, not the inner view.
check(nestedAdjacent "" "${copy} func go(v: Slice(Int)) -> Int {
    return copy(1, v[0:8][0:4], v[2:10][2:6]);
}")
check(nestedOverlap "overlapping slices" "${copy} func go(v: Slice(Int)) -> Int {
    return copy(1, v[0:8][3:6], v[2:10][0:3]);
}")
check(localSplit "" "${copy} func go(v: Slice(Int)) -> Int {
    let split = 2 + 2;
    return copy(1, v[0:split], v[4:8]);
}")
check(updatedSplit "overlapping slices" "${copy} func go(v: Slice(Int)) -> Int {
    let split = 4;
    split = 5;
    return copy(1, v[0:split], v[4:8]);
}")
check(joinSplit "cannot prove disjoint" "${copy} func go(v: Slice(Int), wide: Bool) -> Int {
    let split = 4;
    if (wide) { split = 5; }
    return copy(1, v[0:split], v[4:8]);
}")
check(borrowedSplit "cannot prove disjoint" "${copy}
func overwrite(p: *Int) -> Int { *p = 6; return 0; }
func go(v: Slice(Int)) -> Int {
    let split = 4;
    overwrite(&split);
    return copy(1, v[0:split], v[4:8]);
}")

set(actions [=[
import safety;
func mutate(p: *Int) -> Int { *p = 0; return 0; }
func inspect(p: *Int) -> Int { return *p; }
func relay(p: *Int, f: Fn(*Int, Int)) -> Int { return f(p); }
func traverse(p: *Int, flag: Bool) -> Int {
    let f = if (flag) { inspect } else { mutate };
    return relay(p, f);
}
let protect = safety.forbidDuring(traverse, mutate);
]=])
check(callbackWitness "traverse:[0-9]+ -> relay:[0-9]+ -> mutate" "${actions}")
string(REPLACE "else { mutate }" "else { inspect }" readOnly "${actions}")
check(readOnlyTargets "" "${readOnly}")

# M4. A public promise must hold on every return path.
set(order [=[
func ordered(lo: Int, hi: Int) -> Int requires lo <= hi ensures result <= hi { return lo; }
func bounded(lo: Int, hi: Int) -> Int ensures result <= hi {
    if (lo <= hi) { return ordered(lo, hi); }
    return hi;
}
]=])
check(order "" "${order} func use() -> Int { return ordered(2, 3); }")
check(badOrder "cannot prove integer order" "${order} func use() -> Int { return ordered(4, 3); }")
check(badResult "cannot prove result bound" "func bad(a: Int, b: Int) -> Int ensures result <= b { return a; }")
check(guardScope "cannot prove integer order" "${order}
func use(a: Int, b: Int) -> Int { if (a <= b) { return b; } return ordered(a,b); }")
set(sized [=[
func scale(a: Slice(Int), b: Slice(Int)) -> Int where disjoint(a,b), a.size == b.size { return 1; }
@private func relay(a: Slice(Int), b: Slice(Int)) -> Int { return scale(b,a); }
]=])
check(equalSizes "" "${sized} func use(v: Slice(Int)) -> Int { return relay(v[0:3],v[3:6]); }")
check(unequalSizes "equal slice sizes" "${sized} func use(v: Slice(Int)) -> Int { return relay(v[0:3],v[3:7]); }")
check(sizedOverlap "overlapping slices" "${sized} func use(v: Slice(Int)) -> Int { return relay(v[0:3],v[2:5]); }")
check(duplicate "" "${demo} let again = safety.forbidDuring(visit, Write);")
set(extra "let extra = safety.forbidDuring(visit, inspect);")
string(REPLACE "let protect" "${extra}\nlet protect" reversed "${demo}")
check(reversed "forbidden nested call" "${reversed}")

# M5. Last use, copies, derived borrows and mutation through wrappers.
file(READ "${SOURCE}/examples/vector_loans/main.e" loans)
check(afterLastUse "" "${loans}")
string(REPLACE "let value = current(copy);" "row.clear(); let value = current(copy);" bad "${loans}")
check(liveCopy "invalidation while iterator is live" "${bad}")
string(REPLACE "let value = current(copy);" "let ptr = &copy; row.reverse(); let value = current(*ptr);" bad "${loans}")
check(derived "invalidation while iterator is live" "${bad}")
string(REPLACE "let value = current(copy);" "let other = makeRow(); other.push(1); let value = current(copy);" good "${loans}")
check(independent "" "${good}")
string(REPLACE "let value = current(copy);" "relay(row); let value = current(copy);" bad "${loans}")
check(liveRelay "invalidation while iterator is live" "${bad}
func mutate(v: Row) -> Void { v.clear(); }
func relay(v: Row) -> Void { mutate(v); }")
string(REPLACE "let value = current(copy);" "if (row.size() == 0) { row.clear(); return 0; }
    let value = current(copy);" good "${loans}")
check(branchLastUse "" "${good}")
set(shared [=[
import safety;
specialize Row = std.SharedVector(Int);
func visit(v: Row) -> Int { let other = v; other.clear(); return v.size(); }
let rule = safety.forbidDuring(visit, clear);
]=])
check(sharedAlias "forbidden nested call|cannot prove nested call" "${shared}")
check(nestedTraversal "forbidden nested call" "${iterator}
func outer(row: Row) -> Int { return traverse(row, cascade); }
func cascade(row: Row, i: Int) -> Int { return invalidate(row,i); }
let protectOuter = safety.forbidDuring(outer, clear);")
check(independentTraversal "" "${iterator}
func collect(row: Row) -> Int { let other = makeRow(); other.push(row.size()); return other.size(); }
let protectCollect = safety.forbidDuring(collect, push);")

set(fill [=[
func fill(buf: [Int;], ok: Bool) -> Int ensures initialized(buf[0:result]) {
    if (ok) { buf[0] = 7; buf[1] = 8; return 2; }
    return 0;
}
]=])
check(checkedPrefix "" "${fill}
func read(buf: [Int;], ok: Bool) -> Int ensures initialized(buf[0:result]) {
    return fill(buf,ok);
}")
string(REPLACE "buf[0] = 7;" "" gap "${fill}")
check(prefixGap "insufficient initialized prefix" "${gap}")
string(REPLACE "return 0;" "return 2;" partial "${fill}")
check(prefixJoin "insufficient initialized prefix" "${partial}")
check(prefixUnknown "cannot prove initialized prefix" "
func read(buf: [Int;], count: Int) -> Int ensures initialized(buf[0:result]) { return count; }")

# Erasure must leave the runtime IR unchanged. Locations move when the
# compile-time declarations are removed.
function(runtime_ir program output)
    set(file "${root}/app/main.e")
    file(WRITE "${file}" "${program}")
    execute_process(COMMAND "${ELITE}" --emit-ir "${file}"
        OUTPUT_VARIABLE ir COMMAND_ERROR_IS_FATAL ANY)
    if(NOT ir MATCHES "FunctionDecl")
        message(FATAL_ERROR "Expected runtime IR for Vector")
    endif()
    string(REGEX REPLACE " loc=[0-9]+:[0-9]+" "" ir "${ir}")
    set(${output} "${ir}" PARENT_SCOPE)
endfunction()
string(REGEX REPLACE "let (protect|traversal) = safety[.][^;]+;" "" unprotected "${loans}")
runtime_ir("${loans}" protected_ir)
runtime_ir("${unprotected}" plain_ir)
if(NOT protected_ir STREQUAL plain_ir)
    message(FATAL_ERROR "Vector protection changed runtime IR")
endif()

set(permuted [=[
func ordered(lo: Int, hi: Int) -> Int where lo <= hi { return lo; }
@private func pass(x: Int, y: Int) -> Int { return ordered(y, x); }
]=])
check(permuted "" "${permuted} func ok() -> Int { return pass(2, 1); }")
check(permutedBad "pass: cannot prove integer order" "${permuted} func bad() -> Int { return pass(1, 2); }")
check(sameRequirement "" "
func ordered(lo: Int, hi: Int) -> Int requires lo <= hi requires lo <= hi { return lo; }")
check(cannotWeaken "forbidden nested call" "${demo}
let strict = safety.forbidDuring(visit, inspect);
let empty = safety.forbidDuring(visit, inspect - inspect);")
check(escapedHandle "escaping iterator" "${loans}
func leak(row: *Row) -> Cursor { let it = begin(row); return it; }")
string(REPLACE "let value = current(copy);" "row.reserve(128); let value = current(copy);" bad "${loans}")
check(reallocate "invalidation while iterator is live" "${bad}")

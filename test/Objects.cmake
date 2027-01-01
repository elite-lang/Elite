# Only the public Elite declarations and wrappers accompany the binary.
set(root "${CMAKE_CURRENT_BINARY_DIR}/oo-client")
file(MAKE_DIRECTORY "${root}/library/oo")
file(COPY "${SOURCE}/library/oo/api.e" DESTINATION "${root}/library/oo")
file(COPY "${SOURCE}/examples/oo/objects.e" DESTINATION "${root}")

function(run_client file expected)
    execute_process(COMMAND "${ELITE}" --run --load "${LIB}" "${root}/${file}"
                    RESULT_VARIABLE status ERROR_VARIABLE errors)
    if(NOT status STREQUAL expected)
        message(FATAL_ERROR "${file} returned ${status}, expected ${expected}. ${errors}")
    endif()
endfunction()

run_client(objects.e 42)
file(WRITE "${root}/lifetime.e" [=[
import library.oo;
func main() -> Int {
    let a = Counter(0);
    let b = Counter(0);
    let alias = a;
    alias.advance();
    if (a.value() != 1 || b.value() != 0) { return 2; }
    a.drop();
    let c = StepCounter(5, 3);
    alias.drop();
    alias.advance();
    if (alias.alive() || alias.value() != 0 || !c.alive()) { return 3; }
    c.twice();
    return c.value();
}
]=])
run_client(lifetime.e 11)

file(WRITE "${root}/automatic.e" [=[
import library.oo;
func make() -> Object {
    let x = StepCounter(3, 4);
    x.advance();
    return x;
}
func copy(x: Object) -> Object { return x; }
func early() -> Int64 {
    let x = Counter(9);
    if (x.alive()) { return x.handle; }
    return Int64(0);
}
func stale(id: Int64) -> Bool {
    let probe = Object(id);
    return !probe.alive();
}
func main() -> Int {
    if (!stale(early())) { return 2; }
    let id = Int64(0);
    {
        let a = make();
        id = a.handle;
        {
            let alias = a;
            alias.advance();
            let b = copy(alias);
            b.advance();
            let all = [a, b];
            let c = all[0];
            c.advance();
        }
        if (!a.alive() || a.value() != 19) { return 3; }
        a = a;
        if (!a.alive()) { return 4; }
        a = Counter(0);
        if (!stale(id)) { return 5; }
        id = a.handle;
    }
    if (!stale(id)) { return 6; }
    for (let i = 0; i < 3; i++) {
        if (!stale(id)) { return 7; }
        let item = Counter(i);
        id = item.handle;
        if (i == 0) { continue; }
        break;
    }
    if (!stale(id)) { return 8; }
    for (let obj = Counter(0); obj.value() < 2; advance(obj)) {
        if (!obj.alive()) { return 9; }
        id = obj.handle;
        continue;
    }
    if (!stale(id)) { return 10; }
    return 42;
}
]=])
run_client(automatic.e 42)

execute_process(COMMAND "${ELITE}" --run "${root}/objects.e"
    RESULT_VARIABLE missing ERROR_VARIABLE error)
if(NOT missing STREQUAL "1" OR NOT error MATCHES "ooCounter")
    message(FATAL_ERROR "Expected unresolved library symbols. ${error}")
endif()

file(WRITE "${root}/private.e" "import library.oo; func main() -> Int { let a = Counter(0); a.state = 9; return 0; }")
execute_process(COMMAND "${ELITE}" --check "${root}/private.e"
    RESULT_VARIABLE invalid ERROR_VARIABLE error)
if(NOT invalid STREQUAL "1" OR NOT error MATCHES "state")
    message(FATAL_ERROR "Expected inaccessible instance state. ${error}")
endif()

file(WRITE "${root}/captured.e" [=[
import library.oo;
func make(step: Int) -> Object {
    let update: Fn(Int, Int, Int) = (x: Int, unused: Int) => x + step;
    let inspect: Fn(Int, Int, Int) = (x: Int, unused: Int) => x;
    return makeObject(2, 0, update, inspect);
}
func main() -> Int {
    let obj = make(20);
    obj.twice();
    return obj.value();
}
]=])
run_client(captured.e 42)

file(WRITE "${root}/reentrant.e" [=[
import library.oo;
func dropDuringUpdate(p: *Int64, x: Int) -> Int {
    let receiver = Object(*p);
    receiver.drop();
    return x + 1;
}
func main() -> Int {
    let id = Int64(0);
    let p = &id;
    let update: Fn(Int, Int, Int) = (x: Int, unused: Int) => dropDuringUpdate(p, x);
    let inspect: Fn(Int, Int, Int) = (x: Int, unused: Int) => x;
    let obj = makeObject(1, 0, update, inspect);
    id = obj.handle;
    obj.advance();
    if (obj.alive()) { return 1; }
    return 42;
}
]=])
run_client(reentrant.e 42)

# Force growth while earlier handles are live, then erase in reverse order.
file(WRITE "${root}/growth.e" [=[
import library.oo;
func grow(n: Int) -> Int {
    let obj = Counter(n);
    if (n > 0 && grow(n - 1) != 42) { return 1; }
    obj.advance();
    if (obj.value() != n + 1) { return 2; }
    return 42;
}
func main() -> Int { return grow(128); }
]=])
run_client(growth.e 42)

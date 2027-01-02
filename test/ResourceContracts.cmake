set(root "${CMAKE_CURRENT_BINARY_DIR}/resource-contracts")
file(MAKE_DIRECTORY "${root}/app")
file(WRITE "${root}/.elite-root" "")
file(COPY "${SOURCE}/library/safety" "${SOURCE}/library/ownership" DESTINATION "${root}")
function(check name diagnostic source)
    set(file "${root}/app/${name}.e")
    file(WRITE "${file}" "${source}")
    execute_process(COMMAND "${ELITE}" --check "${file}"
        RESULT_VARIABLE status OUTPUT_VARIABLE output ERROR_VARIABLE errors)
    if(diagnostic STREQUAL "")
        if(NOT status EQUAL 0)
            message(FATAL_ERROR "${name} failed: ${output}${errors}")
        endif()
    elseif(NOT status EQUAL 1 OR NOT "${output}${errors}" MATCHES "${diagnostic}")
        message(FATAL_ERROR "${name} expected ${diagnostic}: ${output}${errors}")
    endif()
endfunction()

set(pair [=[
func pair(a: Slice(Int), b: Slice(Int)) -> Int where disjoint(a,b) { return 1; }
@private func pass(a: Slice(Int), b: Slice(Int)) -> Int { return pair(b,a); }
@private func relay(a: Slice(Int), b: Slice(Int)) -> Int { return pass(b,a); }
]=])
check(independent "" "${pair} func go(a: [Int;4], b: [Int;4]) -> Int {
    return relay(a[0:4],b[0:4]);
}")
check(split "" "${pair} func go(v: Slice(Int), n: Int) -> Int { return relay(v[0:n],v[n:8]); }")
check(adjacent "" "${pair} func go(v: Slice(Int)) -> Int { return relay(v[0:4],v[4:8]); }")
check(overlap "overlapping slices" "${pair} func go(v: Slice(Int)) -> Int { return relay(v[0:5],v[4:8]); }")

function(owner name expected body)
    check("${name}" "${expected}" "import safety;
        func dispose(p: *Int) -> Void { delete p; }
        func identity(p: *Int) -> *Int { return p; }
        func test(n: Int) -> Int { ${body} }
        let verify = safety.checkOwnership(test);")
endfunction()
owner(double "Double release" "let p = new Int(1); delete p; delete p; return 0;")
owner(alias "Use after release" "let p = new Int(1); let q = identity(p); delete p; return *q;")
owner(afterCall "Use after release" "let p = new Int(1); dispose(p); return *p;")
owner(disposer "" "let p = new Int(1); dispose(p); return 0;")
owner(early "Missing cleanup" "let p = new Int(1); if (n == 0) { return 0; } delete p; return 1;")
owner(deferred "" "let p = new Int(1); defer delete p; if (n == 0) { return 0; } return *p;")
owner(deferredTwice "Double release" "let p = new Int(1); defer delete p; delete p; return 0;")
owner(branch "Use after release" "let p = new Int(1); if (n == 0) { delete p; } return *p;")
check(dangling "Dangling|address of local" "import safety;
    func leak() -> *Int { let n = 1; let p = &n; return p; }
    let verify = safety.checkOwnership(leak);")
check(escape "Pointer escape" "import safety;
    func save(dst: **Int, p: *Int) -> Int { *dst = p; return 0; }
    func relay(p: *Int, slot: **Int) -> Int { return save(slot,p); }
    func leak(slot: **Int) -> Int { let n = 1; return relay(&n,slot); }
    let verify = safety.checkOwnership(leak);")
set(move "import ownership; import safety;
    func test() -> Int { let p = new Int(42); let q := p; defer delete q; return *q; }
    let verify = safety.checkOwnership(test);")
check(transfer "" "${move}")
string(REPLACE "return *q;" "return *p;" bad "${move}")
check(moved "[Uu]se after move" "${bad}")

file(READ "${SOURCE}/examples/resource_safety/main.e" io)
check(shortRead "" "${io}")
string(REPLACE "return a[0];" "return a[1];" bad "${io}")
check(tail "outside proven initialized prefix" "${bad}")
string(REPLACE "return a[0];" "return b[0];" bad "${io}")
check(wrongBuffer "outside proven initialized prefix" "${bad}")
string(REPLACE "if (count <= 0) { return 0; }" "" bad "${io}")
check(unguarded "outside proven initialized prefix" "${bad}")
string(REPLACE "if (count <= 0) { return 0; }" "if (count <= 0) { return a[0]; }" bad "${io}")
check(failure "outside proven initialized prefix" "${bad}")
string(REPLACE "if (count <= 0)" "count = 1; if (count <= 0)" bad "${io}")
check(staleCount "outside proven initialized prefix" "${bad}")

check(optionalDrop "cannot prove unconditional|Cannot prove unconditional" "import safety;
    func maybe(p: *Int, ok: Bool) -> Void { if (ok) { delete p; } }
    func test(ok: Bool) -> Int { let p = new Int(1); maybe(p,ok); return 0; }
    let verify = safety.checkOwnership(test);")
check(transferOut "" "import safety;
    func make() -> *Int { let p = new Int(42); return p; }
    let verify = safety.checkOwnership(make);")
check(danglingReturn "Double release" "import safety;
    func bad() -> *Int { let p = new Int(42); defer delete p; return p; }
    let verify = safety.checkOwnership(bad);")
set(lengths [=[
import safety;
func readSome(dst: [Int;], full: Bool) -> Int {
    dst[0] = 1;
    if (full) { dst[1] = 2; return 2; }
    return 1;
}
func test(buf: [Int;], full: Bool) -> Int {
    let count = readSome(buf,full);
    if (count == 2) { return buf[1]; }
    return buf[0];
}
let verify = safety.checkReads(test);
]=])
check(twoLengths "" "${lengths}")
string(REPLACE "count == 2" "count >= 1" bad "${lengths}")
check(shorter "outside proven initialized prefix" "${bad}")
string(REPLACE "return buf[0];" "buf[1] = 7; return buf[1];" filled "${lengths}")
check(filledTail "" "${filled}")
check(indirectDangling "Dangling|address of local" "import safety;
    func identity(p: *Int) -> *Int { return p; }
    func leak() -> *Int { let n = 1; let q = identity(&n); return q; }
    let verify = safety.checkOwnership(leak);")
owner(stackDrop "Invalid release of borrowed storage" "let n2 = 1; dispose(&n2); return 0;")

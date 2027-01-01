cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_BINARY_DIR}/semantic checks")
file(MAKE_DIRECTORY "${root}/app" "${root}/lib" "${root}/inference")
file(WRITE "${root}/.elite-root" "")
configure_file("${CMAKE_CURRENT_LIST_DIR}/../library/inference/rules.e" "${root}/inference/rules.e" COPYONLY)
file(WRITE "${root}/lib/api.e" [=[func choose(x: Int) -> Bool { return true; }
func choose(x: Bool) -> Int { return 42; }
@private func hidden() -> Int { return 1; }
namespace tools { func twice(n: Int) -> Int { return n+n; } }
]=])
file(WRITE "${root}/bridge.e" "import lib; func use() -> Int { return choose(true); }")
function(check name source diagnostic)
    set(entry "${root}/app/${name}.e")
    file(WRITE "${entry}" "${source}\n")
    set(expected 1)
    if(diagnostic STREQUAL "ok")
        set(expected 0)
    endif()
    foreach(tool IN ITEMS ELITE DRIVER)
        execute_process(COMMAND "${${tool}}" --check "${entry}" WORKING_DIRECTORY "/"
            RESULT_VARIABLE status OUTPUT_VARIABLE output ERROR_VARIABLE error TIMEOUT 20)
        if(NOT status STREQUAL expected OR (expected AND NOT error MATCHES "${diagnostic}"))
            message(FATAL_ERROR "${tool} ${name}: expected ${diagnostic}, got ${status} ${error}")
        endif()
    endforeach()
endfunction()

check(cross "import lib; func main() -> Int { return lib.choose(true); }" ok)
execute_process(COMMAND "${DRIVER}" --check "${root}/app/cross.e" --types WORKING_DIRECTORY "/"
    RESULT_VARIABLE status OUTPUT_VARIABLE dump ERROR_VARIABLE error)
if(NOT status STREQUAL "0" OR NOT dump MATCHES "CallExpr lib.choose : Int -> lib/api.e:2:1")
    message(FATAL_ERROR "Wrong overload target: ${dump}${error}")
endif()
check(plain "import lib; func main() -> Bool { return choose(1); }" ok)
check(private "import lib; func main() -> Int { return hidden(); }" "Unknown function")
check(qualified "import lib; func main() -> Int { return tools.twice(2); }" ok)
check(indirect "import bridge; func main() -> Int { return choose(true); }" "Unknown function")
check(unknown "func f() -> Int { return x; }" "Unbound variable")
check(duplicate "func f() -> Int { let x = 1; let x = 2; return x; }" "Duplicate variable")
check(shadow "func f() -> Int { let x = 1; if (true) { let x = false; } return x; }" ok)
check(no_match "import lib; func f() -> Int { return choose(1.5); }" "No matching overload")
check(overload "func f(x: Int) -> Int { return x; } func f(y: Int) -> Bool { return true; }" "Duplicate overload")
check(forward "func f() -> Int { return g(2); } func g(x: Int) -> Int { return x; }" ok)
check(recursive "func f(n: Int) -> Int { if (n == 0) { return 0; } return f(n-1); }" ok)
check(unknown_type "func f(x: Missing) -> Int { return 42; }" "Unknown type")
check(result "func f(x: Int) -> Bool { return x; }" "Return type mismatch")
check(initializer "func f() -> Int { let x: Int = false; return x; }" "Initializer mismatch")
check(assign "func f() -> Int { let x = 1; x = true; return x; }" "Invalid assignment")
check(partial "func f(flag: Bool) -> Int { let x: Int; if (flag) { x = 1; } return x; }" "uninitialized")
check(join "func f(flag: Bool) -> Int { let x: Int; if (flag) { x = 1; } else { x = 2; } return x; }" ok)
check(structure "struct Box { let value: Int; } func f() -> Int { let x = Box(42); return x.value; }" ok)
check(strict "func f(n: Int) -> Int64 { return n; }" "Return type mismatch")
check(widen "import inference; func f(n: Int) -> Int64 { return n; }" ok)
check(narrow "import inference; func f(n: Int64) -> Int { return n; }" "No implicit conversion")
check(mixed "import inference; func f(x: Int16, y: UInt16) -> Int { return x+y; }" ok)
check(hole "import inference; func f() -> Int { let x: _; x = 42; return x; }" ok)
check(flow "import inference; func f(b: Bool) -> Int { let x: _; if (b) { x = true; } else { x = 1; } return x; }" "Cannot infer type")
set(generic "func id(T: Type(Integer), x: T) -> T { return x; }")
check(integer "${generic} func f() -> Int { return id(42); }" ok)
check(rejected "${generic} func f() -> Bool { return id(true); }" "No matching overload")
check(explicit "${generic} func f() -> Bool { return id(Bool,true); }" "Unsatisfied constraint")
check(unused "func id(T: Type, x: Int) -> Int { return x; }" "Cannot infer unused")
check(deferred "import inference; func seed(T: Type(Integer)) -> T { return 0; }
    func id(T: Type, x: T) -> T { return x; } func f() -> Int16 { return id(seed()); }" ok)
check(callback "import inference; func apply(f: Fn(Int, Int), n: Int) -> Int { return f(n); }
    func f() -> Int { return apply((x: _) => x+1, 41); }" ok)
check(ambiguous "import inference; func use(f: Fn(Int, Int)) -> Int { return f(1); }
    func use(f: Fn(Bool, Bool)) -> Int { return 0; }
    func f() -> Int { return use((x: _) => x); }" "Ambiguous overload")
check(member "import inference; struct Box { let value: Int; }
    func get(T: Type(Member(value, Int)), x: T) -> Int { return x.value; }
    func f() -> Int { return get(Box(42)); }" ok)
check(operator "import inference; struct Box { let value: Int; }
    operator +(x: Box, y: Box) -> Int { return x.value+y.value; }
    func sum(T: Type(Operator(Add, Int)), x: T) -> Int { return x+x; }
    func f() -> Int { return sum(Box(21)); }" ok)
check(fn_result "import inference; func f() -> Bool {
    let g: Fn(Int, _) = (n: _) => n == 42; return g(42); }" ok)
check(loop "import inference; func f(b: Bool, v: Int64) -> Int64 {
    let x: _; x = 1; while (b) { x = v; break; } return x; }" ok)
check(nested_pair "import inference; struct Pair(A: Type, B: Type) { let left: A; let right: B; }
    func f() -> Int16 { let p: Pair(_, Pair(Int16, _)) = Pair(true, Pair(42, 1));
    return p.right.left; }" ok)
check(duplicate_constraint "import inference;
    func g(T: Type(Integer, AllOf(Signed, Integer)), v: T) -> T { return v; }" "Duplicate generic constraint")
check(equivalent_constraints "import inference;
    func g(T: Type(Integer, Signed), v: T) -> T { return v; }
    func g(T: Type(AllOf(Integer, Signed)), v: T) -> T { return v; }" "Duplicate generic signature")
check(local_alias "import inference; func zero(T: Type(Integer)) -> T { return 0; }
    func f() -> Int { let n = zero(); let a = n; let b: Int16 = a; return b; }" ok)
check(local_nested "import inference; func id(T: Type, x: T) -> T { return x; }
    func zero(T: Type(Integer)) -> T { return 0; }
    func f() -> Int { let n = id(zero()); return n; }" ok)
check(local_lambda "import inference; func f() -> Int {
    let g = (x: _) => x; let h = g; let n: Int = 42; return h(n); }" ok)
check(partial_lambda "import inference; func f() -> Int {
    let g: Fn(_, Int) = (n: _) => n + 1; return g(42); }" ok)
check(no_evidence "import inference;
    func relay(A: Type, B: Type, C: Type, f: Fn(A, B), g: Fn(B, C)) -> C { return g(f(42)); }
    func test() -> Int { let v = relay((a: _) => a, (b: _) => b); return v; }" "No matching overload")
check(promote_generic "import inference; func pick(T: Type, a: T, b: T) -> T { return a; }
    func f(x: UInt16, y: Int16) -> Int { return pick(x,y); }" ok)
check(partial_const "import inference; struct Pair(A: Type, B: Type) { let left: A; let right: B; }
    func f() -> Int { let p: const Pair(Int, _) = Pair(42, true); return p.left; }" ok)
check(flow_return "import inference; func zero(T: Type(Integer)) -> T { return 0; }
    func f(b: Bool) -> Int { let x = zero(); if (b) { return x; } return 42; }" ok)
check(flow_lambda "import inference; func f(b: Bool, v: Int64) -> Int64 {
    let g = (x: _) => x; if (b) { return g(1); } else { return g(v); } }" ok)
check(multi "import inference; func f(v: Int64) -> Int64 {
    let g = (x: _) => x; return g(1) + g(v); }" ok)
check(closure "import inference; func f() -> Int {
    let g = (x: _) => x + 1; let a: _; let b: _; b = 41; a = b; return g(a); }" ok)
check(match "import inference; func f(b: Bool) -> Int {
    let x: _; match b { true => { x = 42; }, false => { x = 1; } } return x; }" ok)
check(missing_arm "func f(b: Bool) -> Int {
    let x: Int; match b { true => { x = 42; } } return x; }" "Non-exhaustive match")
check(duplicate_arm "func f(b: Bool) -> Int {
    match b { true => { return 1; }, true => { return 2; } } }" "Duplicate match pattern")

check(package_namespace "import lib; func f() -> Int { return lib.tools.twice(1); }" ok)
check(namespace_visibility "import lib; func f() -> Int { return twice(1); }" "Unknown function")
check(qualified_private "import lib; func f() -> Int { return lib.hidden(); }" "Unknown function")
check(shared_instance "import inference;
    func id(T: Type, x: T) -> T { if (T == Int) { return x + 1; } return x; }
    func main() -> Int { return id(20) + id(Int, 20); }" ok)

# Changing how the same grammar is supplied must not change resolution,
# selected declarations, source locations or diagnostics.
set(grammar "${CMAKE_CURRENT_LIST_DIR}/../src/Parser/Elite.sdf3")
foreach(name IN ITEMS cross qualified_private package_namespace shared_instance partial)
    set(entry "${root}/app/${name}.e")
    execute_process(COMMAND "${DRIVER}" --check "${entry}" --types WORKING_DIRECTORY "/"
        RESULT_VARIABLE status OUTPUT_VARIABLE types ERROR_VARIABLE error)
    execute_process(COMMAND "${DRIVER}" --types "${grammar}" "${entry}" WORKING_DIRECTORY "/"
        RESULT_VARIABLE explicitStatus OUTPUT_VARIABLE explicitTypes ERROR_VARIABLE explicitError)
    if(NOT status STREQUAL explicitStatus OR NOT types STREQUAL explicitTypes OR NOT error STREQUAL explicitError)
        message(FATAL_ERROR "Grammar entry points disagree on ${name}: ${types}${error} vs ${explicitTypes}${explicitError}")
    endif()
endforeach()

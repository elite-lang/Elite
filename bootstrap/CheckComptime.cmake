cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/..")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap comptime")
file(MAKE_DIRECTORY "${work}")
set(grammar "${root}/src/Parser/Elite.sdf3")

# Compare both compilers with a known result. A shared failure or a
# successful check that leaves the reflection call in IR cannot pass.
function(run entry expected)
    foreach(tool IN ITEMS ELITE DRIVER)
        execute_process(COMMAND "${${tool}}" --run "${entry}" WORKING_DIRECTORY "/"
            RESULT_VARIABLE status ERROR_VARIABLE error TIMEOUT 20)
        if(NOT status STREQUAL expected OR NOT error STREQUAL "")
            message(FATAL_ERROR "${entry} ${tool} returned ${status}, expected ${expected}: ${error}")
        endif()
    endforeach()
endfunction()

set(packet "${root}/test/fixtures/reflection/packet.e")
run("${packet}" 20)
execute_process(COMMAND "${DRIVER}" --types "${grammar}" "${packet}"
    OUTPUT_VARIABLE types COMMAND_ERROR_IS_FATAL ANY)
if(NOT types MATCHES "readSequence: UInt32" OR NOT types MATCHES "buffer: \\[UInt8;20\\]")
    message(FATAL_ERROR "Missing reflected field type or array extent: ${types}")
endif()
foreach(example IN ITEMS main records/main columns/main projection/main types/main)
    run("${root}/examples/comptime/${example}.e" 42)
endforeach()

set(path "${work}/main.e")
file(WRITE "${path}" [=[
struct Pair { let b: UInt8; let n: Int; }
func choose(T: Type, i: Int) -> Type {
    if (i < 0) { return Bool; }
    let fs = fields(T);
    return fs[i].type;
}
let Item = choose(Pair, 1);
let width = sizeOf(Item);
func main() -> Int {
    let f = fields(Pair)[1];
    if (sameType(choose(Pair, -1), Bool) && f.name == "n" && f.writable) {
        return width + alignOf(Pair) + f.offset + bitWidth(Item);
    }
    return 0;
}
]=])
run("${path}" 44)

# A local type binding is visible to both annotations and constructors.
file(WRITE "${path}" [=[
func main() -> Int {
    let A = arrayOf(Int, 2);
    let a: A = [20, 22];
    let Pair = recordOf("l", Int, "r", Int);
    let pair = Pair(a[0], a[1]);
    return pair.l + pair.r;
}
]=])
run("${path}" 42)

file(WRITE "${path}" [=[
func sum(n: Int) -> Int {
    if (n <= 0) { return 0; }
    return n + sum(n-1);
}
func main() -> Int { return eval(sum(9)); }
]=])
run("${path}" 45)
execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${path}"
    OUTPUT_VARIABLE ir COMMAND_ERROR_IS_FATAL ANY)
if(NOT ir MATCHES "ret i32 45" OR ir MATCHES "call i32 @f[0-9]+\\(i32")
    message(FATAL_ERROR "Expected a folded recursive result: ${ir}")
endif()

# A generated record uses the extent from its own iteration.
file(WRITE "${path}" [=[
func Row(T: Type) -> Type {
    let R = T;
    let n = 0;
    do {
        n++;
        struct Data { let values: [T; n]; }
        R = Data;
    } until (n == 2);
    return R;
}
let Pair = Row(Int);
func main() -> Int { let p = Pair([1, 42]); return p.values[1]; }
]=])
run("${path}" 42)

# A file-level constant can receive a type from an array parameter.
file(WRITE "${path}" [=[
func last(types: [Type; 2]) -> Type { return types[types.length - 1]; }
const Answer = last([Bool, Int]);
func main() -> Int { let n: Answer = 42; return n; }
]=])
run("${path}" 42)

# Reflection-only records should never demand a runtime layout for Field.
file(WRITE "${path}" [=[
struct Packet { let value: Int; }
struct Descriptor { let f: Field; }
func describe(f: Field) -> Descriptor { return Descriptor(f); }
const Payload: Type = describe(fields(Packet)[0]).f.type;
func main() -> Int { let value: Payload = 42; return value; }
]=])
run("${path}" 42)

# Equal evaluated arguments share one type. Distinct scalar arguments
# must not alias, even when both records have the same field layout.
file(WRITE "${path}" [=[
struct Tag(T: Type, n: Int, name: String) { let value: T; }
let A = Tag(Int, 1 + 1, "a:b");
func main() -> Int {
    if (!sameType(A, Tag(Int, 2, "a:b"))) { return 1; }
    if (sameType(A, Tag(Int, 2, "a"))) { return 2; }
    if (sameType(A, Tag(Int, 3, "a:b"))) { return 3; }
    return 42;
}
]=])
run("${path}" 42)

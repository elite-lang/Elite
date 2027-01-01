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

# Compare a multi-level record inside a nested variant, a packed payload
# straddling two words, and a tag-only variant with zero payload bytes.
function(compare_payload source)
    file(WRITE "${path}" "${source}")
    foreach(compiler IN ITEMS "${ELITE}" "${DRIVER}")
        set(args --build)
        if(compiler STREQUAL DRIVER)
            list(APPEND args "${grammar}")
        endif()
        execute_process(COMMAND "${compiler}" ${args} "${path}" -o "${program}"
            WORKING_DIRECTORY "/" COMMAND_ERROR_IS_FATAL ANY)
        execute_process(COMMAND "${program}" RESULT_VARIABLE actual TIMEOUT 5)
        if(NOT actual STREQUAL "42")
            message(FATAL_ERROR "${compiler} returned ${actual} for ${source}")
        endif()
    endforeach()
endfunction()

compare_payload([=[
import syntax library.variant;
struct Flags { let on: Bool; let off: Bool; }
struct Data { let flags: Flags; let n: Int; }
variant Item { Empty, Full(data: Data) }
variant Box { None, Some(before: Bool, item: Item, after: Bool) }
func value(item: Item) -> Int {
    return match item {
        Item.Empty => 2,
        Item.Full(data) => if (data.flags.on && !data.flags.off) { data.n } else { 0 },
    };
}
func unpack(box: Box) -> Int {
    return match box {
        Box.None => 0,
        Box.Some(a, b, c) => if (!a && c) { value(b) } else { 0 },
    };
}
func main() -> Int {
    let data = Data(Flags(true, false), 40);
    let box = Box.Some(false, Item.Full(data), true);
    data.n = 0;
    return unpack(box) + unpack(Box.Some(false, Item.Empty, true));
}
]=])

compare_payload([=[
import syntax library.variant;
variant Bits { Empty, Flags(a: Bool, b: Bool, c: Bool, d: Bool, e: Bool) }
variant Packet { Idle, Payload(first: Bool, inner: Bits, last: Bool) }
func read(b: Bits) -> Int {
    return match b {
        Bits.Empty => 0,
        Bits.Flags(a, b, c, d, e) => if (a && !b && c && !d && e) { 42 } else { 1 },
    };
}
func unpack(p: Packet) -> Int {
    return match p {
        Packet.Idle => 0,
        Packet.Payload(f, b, l) => if (!f && l) { read(b) } else { 2 },
    };
}
func main() -> Int { return unpack(Packet.Payload(false, Bits.Flags(true,false,true,false,true), true)); }
]=])

compare_payload([=[
import syntax library.variant;
variant Signal { Red, Green }
variant Event { Nothing, Color(enabled: Bool, signal: Signal, ok: Bool) }
func decode(s: Signal) -> Int { return match s { Signal.Red => 1, Signal.Green => 42 }; }
func run(e: Event) -> Int {
    return match e {
        Event.Nothing => 0,
        Event.Color(a, s, b) => if (a && !b) { decode(s) } else { 3 },
    };
}
func main() -> Int { return run(Event.Color(true, Signal.Green, false)); }
]=])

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

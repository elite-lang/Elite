cmake_minimum_required(VERSION 3.20)
set(suite "bootstrap source SSA")
include("${CMAKE_CURRENT_LIST_DIR}/SourceSSAChecks.cmake")

include("${CMAKE_CURRENT_LIST_DIR}/Golden.cmake")
file(COPY "${CMAKE_CURRENT_LIST_DIR}/../fixtures/bootstrap/ssa/" DESTINATION "${work}")

function(run_case id source expected)
    if(suite STREQUAL "llvm-entry")
        if(NOT ARGC EQUAL 3)
            message(FATAL_ERROR "Expected one exit code or diagnostic for ${id}")
        endif()
        file(WRITE "${path}" "${source}")
        if(expected MATCHES "^[0-9]+$")
            check_llvm("${work}/app" "${expected}")
        else()
            reject_llvm("${expected}")
        endif()
    elseif(expected MATCHES "^[0-9]+$")
        compare("${source}" "${expected}" ${ARGN})
    elseif(ARGC EQUAL 3)
        reject("${source}" "${expected}")
    else()
        message(FATAL_ERROR "Invalid SSA expectation for ${id}")
    endif()
endfunction()

# The entry package owns main. Imported functions retain distinct bindings.
function(reject_llvm expected)
    execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${path}"
        RESULT_VARIABLE status OUTPUT_VARIABLE ir ERROR_VARIABLE error)
    if(NOT status STREQUAL "1" OR NOT ir STREQUAL "" OR NOT error MATCHES "${expected}")
        message(FATAL_ERROR "Expected ${expected} without LLVM output, got ${status} ${ir} ${error}")
    endif()
endfunction()
run_goldens(ssa)
run_goldens(llvm-entry)

file(WRITE "${path}" "func main() -> Int { let x: Int; x = 7; return x; }")
check_llvm("${path}" 7)
file(READ "${root}/examples/basics/expressions.e" expressions)
compare("${expressions}" 42 "Closure" "IndirectCall" "Equal")
# Stage 0 --build returns 42 for this negative pattern, but its --run
# returns 7. Compare native and JIT paths without invoking that interpreter.
file(WRITE "${path}" [=[
func main() -> Int {
    let n = 0;
    let a = match --n { -1 => 40, 1 => 0, _ => 5 };
    return a + match n == -1 { true => 2, false => 0 };
}
]=])
check_llvm("${path}" 42)

# Compile the entire type rules module, including candidate iteration and literal bounds.
file(READ "${root}/compiler/typesystem/types/Types.e" types)
set(entry [=[
func main() -> Int {
    if (commonType("Int8", "Int16", true) != "Int16") { return 1; }
    if (!fitsLiteral(4294967295, "UInt32") || fitsLiteral(4294967296, "UInt32")) { return 2; }
    if (fitsLiteral(Int64(-1), "Int")) { return 3; }
    return numericWidth(binaryType("+", "Int", "Int64", true));
}
]=])
compare("${types}\n${entry}" 64 "Strings" "Count" "Index" "Int64 = phi" "Int64 = Multiply")

# Keep the original paths so the public compiler.ir import is resolved.
foreach(example partial_call nested_inline replace_bound replace_generated managed_local generic_builder staged_float staged_cleanup
        compose build_loop inline_return typed materialize reflect_branch inspect_generated builder_void inline_cleanup reuse staged_record dynamic_index
        staged_array staged_closure multiply fields make_sum staged_control)
    set(entry "${root}/examples/compiler/${example}.e")
    execute_process(COMMAND "${DRIVER}" --typed-ir "${grammar}" "${entry}"
        OUTPUT_VARIABLE typed COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${DRIVER}" --ssa "${grammar}" "${entry}"
        OUTPUT_VARIABLE ir COMMAND_ERROR_IS_FATAL ANY)
    if(example STREQUAL "compose")
        string(REGEX MATCHALL "DirectCall" calls "${ir}")
        list(LENGTH calls count)
        if(NOT count EQUAL 2 OR NOT typed MATCHES "inline")
            message(FATAL_ERROR "Expected typed inline and two remaining direct calls: ${typed} ${ir}")
        endif()
    elseif(example STREQUAL "staged_closure" OR example STREQUAL "multiply")
        if(typed MATCHES " = call @" AND example STREQUAL "multiply")
            message(FATAL_ERROR "Closure factory survived explicit evaluation: ${typed}")
        endif()
        if(NOT typed MATCHES "closure @" OR NOT typed MATCHES "literal 3")
            message(FATAL_ERROR "Missing materialized captures: ${typed}")
        endif()
    elseif(example STREQUAL "staged_control")
        if(NOT typed MATCHES " = inline @" OR typed MATCHES "inlineClosure")
            message(FATAL_ERROR "Closure was not resolved before inlining: ${typed}")
        endif()
    elseif(example STREQUAL "staged_array")
        if(typed MATCHES " = evaluate" OR NOT typed MATCHES "literal 41")
            message(FATAL_ERROR "Missing evaluated array copy: ${typed}")
        endif()
    elseif(example STREQUAL "reuse")
        string(REGEX MATCHALL "generated -> Int" defs "${ir}")
        list(LENGTH defs count)
        if(NOT count EQUAL 1)
            message(FATAL_ERROR "Expected a single materialized function: ${ir}")
        endif()
    elseif(example STREQUAL "partial_call")
        string(REGEX MATCHALL "offset[$]partial[0-9]+[(]x:t[0-9]+[)]" instances "${typed}")
        list(LENGTH instances count)
        if(NOT count EQUAL 2)
            message(FATAL_ERROR "Expected distinct one-argument specializations: ${typed}")
        endif()
    elseif(example STREQUAL "generic_builder")
        if(NOT typed MATCHES " = call @([0-9]+) %")
            message(FATAL_ERROR "Missing concrete call: ${typed}")
        endif()
        string(REGEX MATCH " = call @([0-9]+) %[^\n]*\n[^\n]* = inline @([0-9]+) %" pair "${typed}")
        if(NOT pair OR NOT CMAKE_MATCH_1 STREQUAL CMAKE_MATCH_2)
            message(FATAL_ERROR "Expected one generic instance for call and inline: ${typed}")
        endif()
    elseif(example STREQUAL "nested_inline")
        if(ir MATCHES "DirectCall.*DirectCall")
            message(FATAL_ERROR "Unexpected residual call after nested inline: ${ir}")
        endif()
    elseif(example STREQUAL "inline_return")
        string(REGEX MATCH "generated -> Int.*" generated "${ir}")
        if(NOT generated MATCHES "phi" OR generated MATCHES "DirectCall")
            message(FATAL_ERROR "Expected inline return join: ${ir}")
        endif()
    elseif(example STREQUAL "builder_void")
        string(REGEX MATCH "generated -> Void.*" generated "${ir}")
        if(NOT generated MATCHES "DirectCall" OR generated MATCHES "return %")
            message(FATAL_ERROR "Expected a Void call and empty return: ${ir}")
        endif()
    endif()
    check_llvm("${entry}" 42)
    execute_process(COMMAND "${ELITE}" --run "${entry}" RESULT_VARIABLE reference OUTPUT_VARIABLE expected)
    execute_process(COMMAND "${DRIVER}" --run "${entry}" RESULT_VARIABLE actual OUTPUT_VARIABLE output)
    if(example STREQUAL "managed_local" AND NOT output STREQUAL "CADB\n")
        message(FATAL_ERROR "Expected reverse cleanup with ownership transfer: ${output}")
    endif()
    if(NOT reference STREQUAL "42" OR NOT actual STREQUAL "42" OR NOT output STREQUAL expected)
        message(FATAL_ERROR "${example}: Stage 0 [${expected}] (${reference}), bootstrap [${output}] (${actual})")
    endif()
endforeach()

file(READ "${root}/examples/compiler/staged_cleanup.e" cleanup)
string(REPLACE "work(41)" "work(0)" failed_defer "${cleanup}")
reject("${failed_defer}" "Compile-time evaluation: division by zero")
string(REPLACE "defer verify(n);" "" failed_drop "${failed_defer}")
reject("${failed_drop}" "Compile-time evaluation: division by zero")
reject("func f(x:Float)->Int{return Int(Int8(x));} func main()->Int{return $(f(128.0));}"
    "Compile-time numeric conversion out of range")

reject([=[
func compute(x: Int) -> Int {
    if (x > 0) { let inner = x; return inner; }
    return 0;
}
func main() -> Int {
    let fn = irFunction(irOf(compute));
    let body = irBody(fn);
    let branch = irIf(irStatement(body, 0));
    let inner = irReturnValue(irStatement(branch.thenBranch, 1));
    let fallback = irReturnValue(irStatement(body, 1));
    let generated = functionOf(replaceIR(fn, fallback, inner));
    return generated(42);
}
]=] "IR replacement references an unavailable binding")
reject([=[
func f(@comptime x: Int, y: Int) -> Int { return x + y; }
func run(n: Int) -> Int { return f(n, 1); }
func main() -> Int { return run(41); }
]=] "Compile-time evaluation: cannot access runtime storage")

# Errors must stop projection before any target code is printed.
reject("func f(n:Int)->Int{return n+1;} func g(x:Int)->Int{return $(f(x));} func main()->Int{return g(41);}"
    "Compile-time evaluation: cannot access runtime storage")
reject("@runtime func r()->Int{return 1;} func f()->Int{return r();} func main()->Int{return $(f());}"
    "Cannot execute @runtime")
reject("func f(n:Int)->Int{return 42/n;} func main()->Int{return eval(f(0));}"
    "Compile-time evaluation: division by zero")
reject("func f(n:Int)->Int{let a=[1,2];return a[n];} func main()->Int{return $(f(2));}"
    "Compile-time index out of bounds")

# A compound update evaluates the place once, including its dynamic index.
compare([=[
func add(n:Int)->Int {
    let a = [0, 1];
    let i = 0;
    a[i++] += n;
    return a[0] + i;
}
func main()->Int{return $(add(41));}
]=] 42 "Int = int 42")

# Recursion and captured calls each need their own frame. The selected
# expression must be a constant in main even when the callee calls a closure.
file(WRITE "${path}" [=[
func plus(n:Int)->Fn(Int,Int){return (x:Int)=>x+n;}
func sum(n:Int)->Int {
    if (n == 0) { return 0; }
    let inc = plus(n);
    return inc(sum(n-1));
}
func main()->Int {return $(sum(8))+6;}
]=])
execute_process(COMMAND "${DRIVER}" --typed-ir "${grammar}" "${path}"
    OUTPUT_VARIABLE frame_ir COMMAND_ERROR_IS_FATAL ANY)
if(NOT frame_ir MATCHES "main\\(\\) -> t[0-9]+[ \n]+%[0-9]+:t[0-9]+ = literal 36")
    message(FATAL_ERROR "Missing evaluated recursive call: ${frame_ir}")
endif()
check_llvm("${path}" 42)

# A nested loop owns its own break. Continue skips one field and break skips the tail.
compare([=[
struct Row { let a: Int; let b: Int; let c: Int; let d: Int; }
func read(T: Type, row: T, limit: Int) -> Int {
    let sum = 0;
    for (field in fields(T)) {
        let n = field.get(row);
        if (n == 0) { continue; }
        while (n > 0) { break; }
        if (n == limit) { break; }
        sum += n;
    }
    return sum;
}
func main() -> Int { return read(Row, Row(0, 42, 2, 3), 2); }
]=] 42)

# Narrowing to a signed byte must preserve the sign on subsequent widening.
compare([=[
func main() -> Int {
    let fn = irNewFunction(Int);
    let x = fn.parameter(Int);
    let y = fn.convert(x, Int8);
    fn.ret(fn.convert(y, Int));
    let apply = functionOf(fn.build());
    return apply(255) + 43;
}
]=] 42 "BitXor")

# Widen unsigned 32-bit inputs without sign extension.
compare([=[
func main() -> Int {
    let fn = irNewFunction(Int);
    let x = fn.parameter(Int);
    let y = fn.convert(x, UInt32);
    let w = fn.convert(y, UInt64);
    fn.ret(fn.convert(w, Int));
    let apply = functionOf(fn.build());
    return apply(42);
}
]=] 42 "ZeroExtend")

# Exercise the same conversion chain through SSA, JIT and native lowering.
compare([=[
func main()->Int {
    let fn = irNewFunction(Int);
    let x = fn.parameter(Int);
    let small = fn.convert(x, UInt8);
    let wide = fn.convert(small, Int64);
    let single = fn.convert(wide, Float32);
    let real = fn.convert(single, Float);
    fn.ret(fn.convert(real, Int));
    let f = functionOf(fn.build());
    return f(298);
}
]=] 42 "SignedToReal" "PackSingle" "UnpackSingle" "RealToSigned")

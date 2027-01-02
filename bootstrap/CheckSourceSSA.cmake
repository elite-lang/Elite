cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_LIST_DIR}/..")
set(grammar "${root}/src/Parser/Elite.sdf3")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap source SSA")
file(MAKE_DIRECTORY "${work}/app" "${work}/lib")
set(path "${work}/app/main.e")
set(runner "${work}/runner")
execute_process(COMMAND "${ELITE}" --build "${root}/bootstrap/SourceSSA.e" -o "${runner}"
                COMMAND_ERROR_IS_FATAL ANY)

# Feed only the standalone driver's output to LLVM. Never pass the source
# or the Stage 0 reference module to the backend under test.
function(check_llvm entry expected)
    set(out "${work}/program")
    execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${entry}"
        WORKING_DIRECTORY "/" OUTPUT_FILE "${out}.ll" COMMAND_ERROR_IS_FATAL ANY)
    if(OPT)
        execute_process(COMMAND "${OPT}" -passes=verify -disable-output "${out}.ll" COMMAND_ERROR_IS_FATAL ANY)
    endif()
    execute_process(COMMAND "${JIT}" "${out}.ll" RESULT_VARIABLE jit OUTPUT_VARIABLE jit_out)
    if(NOT jit STREQUAL expected)
        message(FATAL_ERROR "LLVM JIT returned ${jit}, expected ${expected}")
    endif()
    # Exercise the LLVM C API backend independently of the textual emitter.
    execute_process(COMMAND "${DRIVER}" --build "${grammar}" "${entry}" -o "${out}.native"
        WORKING_DIRECTORY "/" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${out}.native" RESULT_VARIABLE built OUTPUT_VARIABLE built_out TIMEOUT 5)
    if(NOT built STREQUAL expected)
        message(FATAL_ERROR "Bootstrap --build returned ${built}, expected ${expected}")
    endif()
    if(CC)
        execute_process(COMMAND "${LLC}" -filetype=obj -relocation-model=pic "${out}.ll" -o "${out}.o"
            COMMAND_ERROR_IS_FATAL ANY)
        execute_process(COMMAND "${CC}" "${out}.o" -o "${out}" COMMAND_ERROR_IS_FATAL ANY)
        execute_process(COMMAND "${out}" RESULT_VARIABLE native OUTPUT_VARIABLE native_out)
        if(NOT native STREQUAL expected)
            message(FATAL_ERROR "Native program returned ${native}, expected ${expected}")
        endif()
    endif()
    if(ARGC GREATER 2)
        if(NOT jit_out STREQUAL ARGV2 OR NOT built_out STREQUAL ARGV2 OR (CC AND NOT native_out STREQUAL ARGV2))
            message(FATAL_ERROR "Expected [${ARGV2}] from LLVM JIT, backend and native, got [${jit_out}] [${built_out}] [${native_out}]")
        endif()
    endif()
endfunction()

function(compare source expected)
    file(WRITE "${path}" "${source}\n")
    execute_process(COMMAND "${DRIVER}" --ssa "${grammar}" "${path}"
        RESULT_VARIABLE status OUTPUT_VARIABLE ir ERROR_VARIABLE error)
    if(NOT status STREQUAL "0" OR NOT ir MATCHES "main -> Int")
        message(FATAL_ERROR "Cannot lower ${source}: ${error} ${ir}")
    endif()
    foreach(pattern IN LISTS ARGN)
        if(NOT ir MATCHES "${pattern}")
            message(FATAL_ERROR "Missing ${pattern} in ${ir}")
        endif()
    endforeach()
    check_llvm("${path}" "${expected}")
    execute_process(COMMAND "${ELITE}" --run "${path}" RESULT_VARIABLE reference)
    execute_process(COMMAND "${runner}" "${grammar}" "${path}" RESULT_VARIABLE actual)
    if(NOT reference STREQUAL expected OR NOT actual STREQUAL expected)
        message(FATAL_ERROR "${source}: expected ${expected}, Stage 0 ${reference}, SSA ${actual}")
    endif()
endfunction()

compare([=[
struct Point { let x: Int; let y: Int; }
struct Item { let pt: Point; let active: Bool; }
func make(n: Int) -> Item {
    if (n < 0) { return Item(Point(1, 2), false); }
    return Item(Point(n, n + 2), true);
}
func relay(n: Int) -> Item {
    if (n == 20) { return make(n); }
    return relay(n + 1);
}
func total(p: Item) -> Int {
    if (p.active) { return p.pt.x + p.pt.y; }
    return 0;
}
func main() -> Int { return total(relay(17)) + total(make(-1)); }
]=] 42 "Tuple:IIB = Pack" "Tuple:IIB = DirectCall" "Extract")

compare([=[
struct Pair { let x: Int; let y: Int; }
func pair(n: Int) -> Pair { return Pair(n, n + 1); }
func main() -> Int {
    let n = 1;
    let a = pair(n++);
    let b = pair(n++).y;
    return a.x + a.y + b + n;
}
]=] 9 "Tuple:II = Pack" "Tuple:II = DirectCall" "Extract")

compare([=[
struct Flag { let ok: Bool; }
func ready(x: Int) -> Flag { return Flag(x > 2); }
func main() -> Int {
    let f = ready(0);
    let n = 0;
    while (!f.ok) {
        n++;
        f = ready(n);
    }
    return n;
}
]=] 3 "Tuple:B = Pack" "Tuple:B = DirectCall" "Extract")

compare([=[
struct Pair { let x: Int; let y: Int; }
struct Item { let pair: Pair; let active: Bool; }
func sum(a: Item, b: Int) -> Int {
    if (a.active) { return a.pair.x + a.pair.y + b; }
    return b;
}
func main() -> Int {
    let a = Item(Pair(10, 20), true);
    let copy = a;
    a.pair.x += 2;
    return sum(copy, a.pair.x);
}
]=] 42 "Bool = parameter")

compare([=[
struct Point { let x: Int; let y: Int; }
func main() -> Int {
    let p = Point(1, 2);
    if (p.x < p.y) { p.x = 40; } else { p.y = 20; }
    return p.x + p.y;
}
]=] 42 "phi")

compare([=[
struct Pair { let x: Int; let y: Int; }
func main() -> Int {
    let p = Pair(1, 2);
    for (let i = 0; i < 5; i++) { p = Pair(p.y, p.x + p.y); }
    return p.x + p.y;
}
]=] 34 "phi")

compare([=[
struct Pair { let x: Int; let y: Int; }
func sub(p: Pair) -> Int { return p.y - p.x; }
func main() -> Int {
    let n = 0;
    let v = Pair(n++, n++).x;
    return n * 10 + sub(Pair(n++, n++)) + v;
}
]=] 21 "DirectCall")

compare([=[
func main() -> Int {
    let total = 0;
    for (let i = 0; i < 7; i++) {
        if (i == 0) { continue; }
        total += twice(i);
    }
    return total;
}
func twice(x: Int) -> Int { return x * 2; }
]=] 42 "phi" "branch" "DirectCall" "Multiply")

compare([=[
func main() -> Int { return sum(6, true); }
func sum(x: Int, active: Bool) -> Int {
    if (active && x > 0) { return x + sum(x - 1, active); }
    return 0;
}
]=] 21 "Bool = parameter" "DirectCall")

compare([=[
func main() -> Int {
    let x = 0;
    let n = 0;
    while (true) {
        x++;
        if (x > 6) { break; }
        n = n + x;
    }
    return n;
}
]=] 21 "phi")

file(WRITE "${work}/lib/helper.e" "func pick(x: Bool) -> Int { if (x) { return 11; } return 12; }
func pick(x: Int) -> Int { return x + 1; }")
compare([=[
import lib.helper;
func main() -> Int {
    let n = 0;
    if (true || n++ > 0) { n += pick(false); }
    return pick(n);
}
]=] 13 "DirectCall" "Bool = bool")

compare([=[
func same(a: Bool, b: Bool) -> Bool { return !a != b; }
func main() -> Int {
    let n = 5;
    if (same(false, false)) { n = -n; } else { n = 0; }
    return 9 - n;
}
]=] 14 "Bool = Equal" "Bool = NotEqual" "phi")

compare([=[
func main() -> Int {
    let n = -7;
    if (n <= -1 && n >= -8 && n < 0 && 0 > n) { return -n * 6; }
    return 0;
}
]=] 42 "LessEqual")

compare([=[
func odd(x: Int) -> Bool { if (x == 0) { return false; } return even(x - 1); }
func even(x: Int) -> Bool { if (x == 0) { return true; } return odd(x - 1); }
func main() -> Int { if (odd(7)) { return 23; } return 0; }
]=] 23 "DirectCall")

file(WRITE "${work}/lib/series.e" [=[
func sum(x: Int) -> Int {
    if (x <= 0) { return 0; }
    return x + sum(x - 1);
}
]=])
compare([=[
import lib.series;
func main() -> Int {
    let n = 0;
    for (let i = 0; i < 2; i++) { n += sum(6); }
    return n;
}
]=] 42 "phi" "DirectCall" "LessEqual")

function(reject source expected)
    file(WRITE "${path}" "${source}\n")
    execute_process(COMMAND "${DRIVER}" --ssa "${grammar}" "${path}"
        RESULT_VARIABLE status OUTPUT_VARIABLE ir ERROR_VARIABLE error)
    if(NOT status STREQUAL "1" OR NOT ir STREQUAL "" OR NOT error MATCHES "main.e:[0-9]+:[0-9]+: ${expected}")
        message(FATAL_ERROR "Expected ${expected} with no partial output, got ${status} ${ir} ${error}")
    endif()
endfunction()
reject("struct P { let x: Int; } func f(p: P) -> Int { p.x = 4; return p.x; }" "Field assignment requires a mutable local")
reject("struct P { let x: Int; } func main() -> Int { let p = P(3); p.x = true; return p.x; }" "Field assignment type mismatch")
reject("struct P { let x: Int64; } func main() -> Int { let p = P(1); return 1; }" "Expected Int, Bool or nonempty plain record")
reject("func main() -> Int { if (2147483648 > 2147483647) { return 1; } return 0; }" "Expected Int, Bool or nonempty plain record")
reject("func main() -> Int { return true; }" "Return type mismatch")
reject("func main() -> Int { return 12 / 2; }" "Unsupported scalar operator")
reject("func main() -> Int { let x: Int; x = 7; return x; }" "Scalar locals require")

# The entry package owns main. Imported functions retain distinct bindings.
file(WRITE "${work}/lib/other.e" "func main() -> Int { return 99; }")
file(WRITE "${path}" "import lib.other; func helper() -> Int { return 7; }")
function(reject_llvm expected)
    execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${path}"
        RESULT_VARIABLE status OUTPUT_VARIABLE ir ERROR_VARIABLE error)
    if(NOT status STREQUAL "1" OR NOT ir STREQUAL "" OR NOT error MATCHES "${expected}")
        message(FATAL_ERROR "Expected ${expected} without LLVM output, got ${status} ${ir} ${error}")
    endif()
endfunction()
reject_llvm("missing func main")
file(WRITE "${path}" "func main(x: Int) -> Int { return x; }")
reject_llvm("expected one func main")
file(WRITE "${path}" "func main() -> Int { return 12 / 2; }")
reject_llvm("Unsupported scalar operator")
file(WRITE "${path}" "import lib.other; func main() -> Int { return 42; }")
check_llvm("${work}/app" 42)

# Exercise Stage 0, bootstrap SSA, emitted LLVM and the native driver.
compare("func inc(n:Int)->Int{return n+1;} func main()->Int{return eval(inc(41));}" 42)
compare("func inc(n:Int)->Int{return n+1;} func main()->Int{return $(inc(41));}" 42)
compare("@runtime func inc(n:Int)->Int{return n+1;} func main()->Int{return $(inc)(41);}" 42)
compare("@comptime func sum(n:Int)->Int{let acc=0;for(let i=0;i<n;i++){if(i==2){continue;}if(i==4){break;}acc+=i;}return acc;} func main()->Int{return sum(8)+38;}" 42)
compare("func count(n:Int)->Int{let i=0;while(i<n){i++;if(i>=2){return i;}}return 0;} func main()->Int{return $(count(3))+40;}" 42)
compare("@comptime func choose(n:Int)->Int{return if(n>0 && n!=2){n*2}else{0};} func main()->Int{return choose(21);}" 42)

file(READ "${root}/examples/compiler/staged_record.e" staged_record)
compare("${staged_record}" 42 "Int = int 20" "Int = int 22" "Bool = bool 1")
compare([=[
struct Point { let x:Int; let y:Int; }
struct Box { let p:Point; }
@comptime func adjust(b:Box)->Box {
    let copy=b;
    copy.p.y += b.p.x;
    if (b.p.y != 22) { return b; }
    return copy;
}
func main()->Int {return $(adjust(Box(Point(20,22)))).p.y;}
]=] 42 "Int = int 42")
compare([=[
struct Pair { let x:Int; let y:Int; }
func make(n:Int)->Pair { return Pair(n,2); }
func main()->Int { let pair=eval(make(40)); return pair.x+pair.y; }
]=] 42 "Int = int 40")
compare([=[
struct Pair { let left: Int; let right: Int; }
@comptime func pair()->Pair { return Pair(right: 2, left: 40); }
func main()->Int { let p = pair(); return p.left + p.right; }
]=] 42 "Int = int 40")
compare([=[
struct Pair { let left: Int; let right: Int; }
func main()->Int {
    let n = 20;
    let p = Pair(right: n++, left: n++);
    return p.left * 2;
}
]=] 42)

file(READ "${root}/examples/compiler/staged_array.e" staged_array)
compare("${staged_array}" 42 "Int = int 41" "Int = int 1" "Bool = bool 1")
compare([=[
@comptime func compute()->Int {
    let items = [40, 0];
    let i = 0;
    items[i++] += 1;
    return items[0]+i;
}
func main()->Int {return eval(compute());}
]=] 42 "Int = int 42")
compare([=[
@comptime func data(n:Int)->[Int;2] {return [n,2];}
func main()->Int{let a=data(40);let b=a;b[0]+=b[1];return b[0]+a[1]-2;}
]=] 42 "Int = int 40")
compare([=[
struct Pair { let n: Int; let ok: Bool; }
@comptime func select()->[Pair;2] {
    let rows = [Pair(20,true), Pair(21,false)];
    let copy = rows;
    copy[1].n += 1;
    if (rows[1].n != 21) { return rows; }
    return copy;
}
func main()->Int {
    let a = select();
    if (a[0].ok) { return a[0].n + a[1].n; }
    return 0;
}
]=] 42 "Int = int 22" "Bool = bool 0")

file(READ "${root}/examples/compiler/dynamic_index.e" dynamic_index)
compare("${dynamic_index}" 42 "trap" "phi")
file(READ "${root}/examples/compiler/staged_closure.e" staged_closure)
compare("${staged_closure}" 42 "closure -> Int" "Int = int 2" "Int = int 3")
compare([=[
struct Config { let data: [Int; 2]; }
@comptime func getter(n: Int) -> Fn(Int, Int) {
    let c = Config([n, n + 1]);
    return (i: Int) => c.data[i];
}
func main() -> Int { let get = $(getter(41)); return get(1); }
]=] 42 "closure -> Int" "trap")
compare([=[
struct Row { let data: [Int; 2]; let active: Bool; }
func run(i: Int, j: Int) -> Int {
    let rows = [Row([1, 2], false), Row([10, 40], true)];
    rows[i].data[j] += rows[0].data[j];
    if (rows[i].active) { return rows[i].data[j]; }
    return 0;
}
func main() -> Int { return run(1, 1); }
]=] 42 "trap")

# The interpreter returns -1010 (14 as a POSIX exit status) for a bounds trap.
foreach(index -1 2)
    file(WRITE "${path}" "func get(i:Int)->Int{let a=[40,42];return a[i];} func main()->Int{return get(${index})+1;}")
    execute_process(COMMAND "${runner}" "${grammar}" "${path}" RESULT_VARIABLE status)
    if(NOT status STREQUAL "14")
        message(FATAL_ERROR "Expected bounds trap for ${index}, got ${status}")
    endif()
endforeach()
compare([=[
@comptime func offset(n:Int)->Fn(Int,Int) { return (x:Int)=>x+n; }
func main()->Int { return $(offset(2))(40); }
]=] 42 "closure -> Int")
compare([=[
func sum(n:Int)->Int {
    let a=[1,2,3];
    let s=0;
    for(let i=0;i<n;i++){ a[i]+=12; s+=a[i]; }
    return s;
}
func main()->Int { return sum(3); }
]=] 42 "trap" "phi")

# Use the original project paths so reflection imports resolve exactly as
# they do in Stage 0. Inspect the generated body as well as the exit code.
foreach(example compose build_loop reuse inline_return typed materialize make_sum reflect_branch inspect_generated builder_void)
    set(entry "${root}/examples/compiler/${example}.e")
    execute_process(COMMAND "${DRIVER}" --ssa "${grammar}" "${entry}"
        OUTPUT_VARIABLE ir COMMAND_ERROR_IS_FATAL ANY)
    if(example STREQUAL "compose")
        string(REGEX MATCHALL "DirectCall" calls "${ir}")
        list(LENGTH calls count)
        if(NOT count EQUAL 2 OR NOT ir MATCHES "generated -> Int")
            message(FATAL_ERROR "Expected only main's call and the non-inlined call: ${ir}")
        endif()
    elseif(example STREQUAL "reuse")
        string(REGEX MATCHALL "generated -> Int" definitions "${ir}")
        list(LENGTH definitions count)
        if(NOT count EQUAL 1)
            message(FATAL_ERROR "Duplicate materialization: ${ir}")
        endif()
    elseif(example STREQUAL "builder_void")
        string(REGEX MATCH "generated -> Void.*" generated "${ir}")
        string(REGEX MATCHALL "DirectCall" calls "${generated}")
        list(LENGTH calls count)
        if(NOT count EQUAL 1 OR NOT generated MATCHES "trap" OR generated MATCHES "return %")
            message(FATAL_ERROR "Expected one Void call and inlined bounds checks: ${ir}")
        endif()
    elseif(example STREQUAL "inline_return")
        string(REGEX MATCH "generated -> Int.*" generated "${ir}")
        if(NOT generated MATCHES "phi" OR generated MATCHES "DirectCall")
            message(FATAL_ERROR "Expected a local exit join and no residual call: ${ir}")
        endif()
    endif()
    check_llvm("${entry}" 42)
    execute_process(COMMAND "${ELITE}" --run "${entry}" RESULT_VARIABLE reference)
    execute_process(COMMAND "${runner}" "${grammar}" "${entry}" RESULT_VARIABLE actual)
    if(NOT reference STREQUAL "42" OR NOT actual STREQUAL "42")
        message(FATAL_ERROR "${example}: Stage 0 ${reference}, SSA ${actual}")
    endif()
endforeach()
compare([=[
func count(n: Int) -> Int {
    if (n == 0) { return 40; }
    return count(n - 1) + 1;
}
func main() -> Int {
    let clone = functionOf(irOf(count));
    if (irOf(clone).sameBinding(irOf(count))) { return 0; }
    return clone(2);
}
]=] 42 "generated -> Int")
compare([=[
func affine(a: Int, b: Int) -> Fn(Int, Int) {
    return (x: Int) => x * a + b;
}
func main() -> Int {
    let fn = irNewFunction(Int);
    let x = fn.parameter(Int);
    const twicePlusOne = affine(2, 1);
    let y = fn.inline(twicePlusOne, x);
    fn.ret(fn.inline(affine(1, 1), y));
    let generated = functionOf(fn.build());
    return generated(20);
}
]=] 42 "Multiply")
compare([=[
struct Item { let data: [Int;2]; }
func main()->Int {
    let b=irNewFunction(Int);
    let item=b.parameter(Item);
    let i=b.parameter(Int);
    let data=b.getField(item,"data");
    b.ret(b.index(data,i));
    let read=functionOf(b.build());
    return read(Item([0,42]),1);
}
]=] 42 "trap")
compare([=[
struct Triple { let x: Int; let y: Int; let z: Int; }
struct Pair { let a: Int; let b: Int; }
func makeSum(T: Type) -> Fn(T, Int) {
    let fn = irNewFunction(Int);
    let x = fn.parameter(T);
    let sum = fn.local(fn.constant(0));
    for (field in fields(T)) {
        let term = fn.getField(x, field.name);
        fn.store(sum, fn.binary("+", sum, term));
    }
    fn.ret(sum);
    return functionOf(fn.build());
}
func main() -> Int {
    let sum = makeSum(Pair);
    let other = makeSum(Triple);
    return sum(Pair(10, 11)) + other(Triple(6, 7, 8));
}
]=] 42 "Add")

# An inline argument is evaluated once even if the callee reads it twice.
compare([=[
func input() -> Int { return 21; }
func twice(n: Int) -> Int { return n + n; }
func main() -> Int {
    let fn = irNewFunction(Int);
    fn.ret(fn.inline(twice, fn.call(input)));
    let generated = functionOf(fn.build());
    return generated();
}
]=] 42 "generated -> Int")
execute_process(COMMAND "${DRIVER}" --ssa "${grammar}" "${path}" OUTPUT_VARIABLE ir COMMAND_ERROR_IS_FATAL ANY)
string(REGEX MATCHALL "DirectCall" calls "${ir}")
list(LENGTH calls count)
if(NOT count EQUAL 2)
    message(FATAL_ERROR "Expected one input call and one generated call: ${ir}")
endif()

# Both forms must execute the bounds check even without a result.
foreach(operation call inline)
    file(WRITE "${path}" "
        func check(n:Int)->Void{let a=[40,42];let v=a[n];}
        func main()->Int{
            let b=irNewFunction(Void);
            b.emit(b.${operation}(check,b.constant(2)));
            b.ret();
            let run=functionOf(b.build());
            run();
            return 0;
        }")
    execute_process(COMMAND "${runner}" "${grammar}" "${path}" RESULT_VARIABLE status)
    if(NOT status STREQUAL "14")
        message(FATAL_ERROR "Void ${operation} lost bounds trap: ${status}")
    endif()
endforeach()

# Destruction order is observable independently of the returned integer.
function(check_cleanup entry trace)
    execute_process(COMMAND "${ELITE}" --run "${entry}" RESULT_VARIABLE host OUTPUT_VARIABLE host_out)
    execute_process(COMMAND "${runner}" "${grammar}" "${entry}" RESULT_VARIABLE ssa OUTPUT_VARIABLE ssa_out)
    if(NOT host STREQUAL "42" OR NOT ssa STREQUAL "42" OR NOT host_out STREQUAL trace OR NOT ssa_out STREQUAL trace)
        message(FATAL_ERROR "Expected [${trace}], got Stage 0 [${host_out}] (${host}) and SSA [${ssa_out}] (${ssa})")
    endif()
    check_llvm("${entry}" 42 "${trace}")
endfunction()

check_cleanup("${root}/examples/compiler/inline_cleanup.e" "XCDBAEF\n")
file(WRITE "${path}" [=[
func putchar(n:Int)->Int;
func mark(n:Int)->Void {putchar(n);}
struct Tag {let n:Int;}
lifecycle @drop = onScopeExit(exclusive, 0);
@drop func release(t:Tag)->Void {mark(t.n);}
func work(n:Int)->Int {
    let top = Tag(84);
    for (let i=0; i<n; i++) {
        let local = Tag(65+i);
        defer mark(48+i);
        if (i==0) { continue; }
        if (i==1) { break; }
    }
    return 42;
}
func main()->Int {
    let fn=irNewFunction(Int);
    fn.ret(fn.inline(work,fn.constant(3)));
    let run=functionOf(fn.build());
    return run();
}
]=])
check_cleanup("${path}" "0A1BT")
file(WRITE "${path}" [=[
func putchar(code: Int) -> Int;
lifecycle @drop = onScopeExit(exclusive, 0);
struct Tag { let code: Int; }
struct Envelope { let tag: Tag; }
@drop func finishTag(t: Tag) -> Void { putchar(t.code); }
@drop func finishEnvelope(e: Envelope) -> Void { putchar(67); }
func newline() -> Void { putchar(10); }
func main() -> Int {
    defer newline();
    let items = [Envelope(Tag(65)), Envelope(Tag(66))];
    return 42;
}
]=])
check_cleanup("${path}" "CBCA\n")

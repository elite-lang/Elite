# Run outside the checkout even when the build directory lives inside it.
function(check status out err)
    execute_process(COMMAND "${DRIVER}" ${ARGN} WORKING_DIRECTORY "/"
        RESULT_VARIABLE actual OUTPUT_VARIABLE stdout ERROR_VARIABLE stderr)
    if(NOT actual STREQUAL status OR NOT stdout STREQUAL out OR NOT stderr STREQUAL err)
        message(FATAL_ERROR "${ARGN} returned ${actual}, expected ${status}\nstdout=[${stdout}] expected=[${out}]\nstderr=[${stderr}] expected=[${err}]")
    endif()
endfunction()

set(usage "usage: elite-bootstrap --help | --version | --inspect <package.elp> | --elp-ast <package.elp> <unit.e> | --repack-ast <input.elp> <output.elp> | --repack <input.elp> <output.elp> | [--diagnostics=plain|pretty] --check <entry> | --emit-c-header <entry> | --check <entry> [--types] | --check <grammar> <entry> | --types <grammar> <entry> | [-O|-O0|-O1|-O2|-O3] --run [--load library] <input> [-- args...] | --typed-ir <grammar> <entry> | --ssa <grammar> <entry> | [-O|-O0|-O1|-O2|-O3] --emit-llvm <grammar> <entry> | [-O|-O0|-O1|-O2|-O3] --build <grammar> <entry> -o <output> | --tree <grammar> <file> | --ast <grammar> <file> [-- <file>...] | --recover <grammar> <file> | --sources <directory> | --locate <file> <byte-offset> | --span <file> <start> <end> | --deps <entry> | --syntax <file> | --syntax-imports <file> | --link-syntax <root> [<module>...] [--start <sort>] | --lr <root> [<module>...] [--start <sort>] | --parse <grammar> <file> [<module>...] [--start <sort>] [--recover <budget>] [--tree | --ast] [--scope <module> <begin> <end>]... [-- <file>...]\n")
check(0 "${usage}" "" --help)
check(0 "Elite bootstrap driver B0\n" "" --version)
check(2 "" "${usage}")
check(2 "" "${usage}" --unknown)
check(2 "" "${usage}" --run)
check(2 "" "${usage}" --run --load lib.so)
check(2 "" "${usage}" --run main.e extra)
check(2 "" "${usage}" --sources)
check(2 "" "${usage}" --help extra)

set(root "${CMAKE_CURRENT_BINARY_DIR}/bootstrap driver")
file(MAKE_DIRECTORY "${root}/nested.e")
set(program "${root}/nested.e/main.e")
file(WRITE "${program}" "func main() -> Int { return 42; }")
check(42 "" "" --run "${program}" --)
check(42 "" "" --run --load "${LIBRARY}" "${program}" -- "two words" --load)
execute_process(COMMAND "${DRIVER}" --run --load "${root}/missing.so" "${program}"
    RESULT_VARIABLE status ERROR_VARIABLE error)
if(NOT status STREQUAL "1" OR NOT error MATCHES "missing.so")
    message(FATAL_ERROR "Unexpected --load result: ${status} ${error}")
endif()
file(WRITE "${root}/nested.e/hidden.e" "")
file(WRITE "${root}/ignored.txt" "")
file(WRITE "${root}/z.e" "")
file(WRITE "${root}/a.e" "中\r\nxy\n")
file(CREATE_LINK "${root}/a.e" "${root}/alias.e" SYMBOLIC)
set(grammar "${root}/grammar.e")
file(WRITE "${grammar}" "syntax Test {\n}\n")
check(0 "a.e\ngrammar.e\nz.e\n" "" --sources "${root}")
check(1 "" "${root}/missing: cannot enumerate sources\n" --sources "${root}/missing")
check(0 "${root}/z.e:1:1\n" "" --locate "${root}/z.e" 0)
check(0 "${root}/a.e:1:4\n" "" --locate "${root}/a.e" 3)
check(0 "${root}/a.e:2:1\n" "" --locate "${root}/a.e" 5)
check(0 "${root}/a.e:3:1\n" "" --locate "${root}/a.e" 8)
check(1 "" "${root}/a.e: offset past end of file\n" --locate "${root}/a.e" 9)
check(1 "" "${root}/missing: cannot read source\n" --locate "${root}/missing" 0)
check(2 "" "expected a non-negative byte offset\n" --locate "${root}/a.e" -1)
check(2 "" "expected a non-negative byte offset\n" --locate "${root}/a.e" invalid)
check(0 "${root}/z.e:1:1-1:1\n\n" "" --span "${root}/z.e" 0 0)
check(0 "${root}/a.e:1:1-1:4\n中\n" "" --span "${root}/a.e" 0 3)
check(0 "${root}/a.e:2:2-3:1\ny\n\n" "" --span "${root}/a.e" 6 8)
check(0 "${root}/a.e:3:1-3:1\n\n" "" --span "${root}/a.e" 8 8)
check(1 "" "${root}/a.e: offset past end of file\n" --span "${root}/a.e" 0 9)
check(1 "" "${root}/missing: cannot read source\n" --span "${root}/missing" 0 0)
check(2 "" "${usage}" --span "${root}/a.e" 0)
set(rangeError "expected a byte range with 0 <= start <= end\n")
check(2 "" "${rangeError}" --span "${root}/a.e" 3 2)
check(2 "" "${rangeError}" --span "${root}/a.e" -1 0)
check(2 "" "${rangeError}" --span "${root}/a.e" 0 2147483648)
check(2 "" "${rangeError}" --span "${root}/a.e" invalid 0)

set(input "${root}/input.txt")
file(WRITE "${root}/old.sdf3" "syntax Test\nstart S\nsorts S\n")
check(1 "" "${root}/old.sdf3: expected .e syntax source\n" --syntax "${root}/old.sdf3")
function(parse_case rules text status out err)
    file(WRITE "${grammar}" "syntax Test\nsorts S\nstart S\n${rules}\n")
    file(WRITE "${input}" "${text}")
    check("${status}" "${out}" "${err}" --parse "${grammar}" "${input}")
endfunction()

set(expr [=[tokens
LAYOUT = [\ \t\n]
Number = [0-9]+
rules
S.Add = S "+" S
S = Number]=])
parse_case("${expr}" " 12 +\n34 " 0 "accepted\n" "")
parse_case("${expr}" "1+2+3" 1 "" "${input}:1:1: ambiguous input\n")
parse_case("${expr}" "1+\nx" 1 "" "${input}:2:1: unexpected input\n")
parse_case("${expr}" "1+" 1 "" "${input}:1:3: unexpected input\n")
parse_case("tokens\nS = S \"a\"\nS =" "" 0 "accepted\n" "")
parse_case("tokens\nS = S \"a\"\nS =" "aaa" 0 "accepted\n" "")
parse_case("tokens\nS = A\nS = B\nA = \"x\"\nB = \"x\"" "x" 1 "" "${input}:1:1: ambiguous input\n")
parse_case("tokens\nS = S\nS =" "" 1 "" "zero-width recursion through Test.S\n")
parse_case("tokens\nS = A \"b\"\nS = \"ac\"\nA = A\nA = \"a\"" "ac" 1 "" "zero-width recursion through Test.A\n")
parse_case("rules\nS = \"中\"* \"!\"?" "中中!" 0 "accepted\n" "")
parse_case("tokens\nS = Missing" "" 1 "" "${grammar}:5:1 (Test): unknown sort Missing\n")
parse_case("tokens\nS = [z-a]" "" 1 "" "${grammar}:5:1 (Test): reversed character range\n")
parse_case("tokens\nS = [a-ca]" "a" 0 "accepted\n" "")
parse_case("tokens\nS = \"!\" A\nA = A A\nA = \"x\"" "!xxx" 1 "" "${input}:1:2: ambiguous input\n")
check(2 "" "${usage}" --parse "${grammar}" "${input}" --recover -1)
check(2 "" "${usage}" --parse "${grammar}" "${input}" --start)
check(2 "" "${usage}" --parse "${grammar}" "${input}" --scope Test 3 1)
check(2 "" "${usage}" --parse "${grammar}" "${input}" --ast --tree)
check(2 "" "${usage}" --parse "${grammar}" "${input}" --ast --recover 1)
file(WRITE "${grammar}" "syntax Test\nsorts S\nstart S\nrules S.X = \"x\"\n")
file(WRITE "${input}" "x")
file(APPEND "${grammar}" "bind node Test.S.X Elite.Identifier name x\n")
check(0 "Elite.Identifier(name=\"x\")\n" "" --parse "${grammar}" "${input}" --ast)
set(one "Elite.Identifier(name=\"x\")\n")
check(0 "${one}${one}" "" --ast "${grammar}" "${input}" -- "${input}")
check(1 "${one}" "${root}/missing: cannot read source\n"
    --parse "${grammar}" "${input}" --ast -- "${root}/missing" "${input}")
check(2 "" "${usage}" --ast "${grammar}" "${input}" --)
check(2 "" "${usage}" --parse "${grammar}" "${input}" --ast --scope Test 0 1 -- "${input}")
file(APPEND "${grammar}" "bind node Test.S.X Elite.Identifier name y\n")
check(1 "" "${grammar}:6:1 (Test): duplicate AST constructor binding Test:Test.S.X\n" --parse "${grammar}" "${input}" --ast)

check(2 "" "${usage}" --check)
check(2 "" "${usage}" --check "${input}" --bogus)

file(WRITE "${program}" "func main() -> Int { return unknown; }")
check(1 "" "${program}: 1:29: Unbound variable: unknown\n" --diagnostics=plain --check "${program}")
check(1 "" "${program}:1:29: error: Unbound variable: unknown\n1 | func main() -> Int { return unknown; }\n  |                             ^~~~~~~\n" --diagnostics=pretty --check "${program}")
check(2 "" "${usage}" --diagnostics=invalid --check "${program}")
file(WRITE "${program}" [=[
func main() -> Int {
    let n: Int;
    let i = 0;
    do {
        i = i + 1;
        if (i < 2) { continue; }
        n = 40;
        break;
    } while (true);
    do { n = n + 1; } until (n == 42);
    return n;
}
]=])
check(42 "" "" --run "${program}")

# Standalone scripts share ordinary function lowering, including cleanups.
file(WRITE "${program}" "let n = 40; { defer n += 2; } return n;")
check(42 "" "" --run "${program}")
file(WRITE "${program}" "let n = 40; n += 2;")
check(0 "" "" --run "${program}")

# Unused syntax remains unevaluated even through a nested macro invocation.
file(WRITE "${program}" [=[
macro twice(x) { return x + x; }
macro forward(n, ignored) { return @twice(n); }
func main() -> Int { return @forward(21, missing()); }
]=])
check(42 "" "" --run "${program}")

file(WRITE "${program}" [=[
func main() -> Int {
    let f: Fn(Int, Int) = (x: Int) => { let twice = x + x; return twice; };
    return f(21);
}
]=])
check(42 "" "" --run "${program}")

# Save the tail before cleanup, and resolve names at registration time.
file(WRITE "${program}" [=[
func main() -> Int {
    let n = 0;
    let saved = { defer n *= 2; defer n += 1; let n = 40; n };
    return saved + n;
}
]=])
check(42 "" "" --run "${program}")

# Receiver evaluation precedes named arguments and runs exactly once.
file(WRITE "${program}" [=[
func score(x: Int, gain: Int = 2, delta: Int = 1) -> Int { return x * gain + delta; }
func main() -> Int {
    let n = 20;
    let result = (n++).score(delta: n - 19);
    if (n != 21) { return 0; }
    return result;
}
]=])
check(42 "" "" --run "${program}")

# Reopened namespaces and hidden locals have distinct lexical bindings.
file(WRITE "${program}" [=[
namespace calc { func next(n: Int) -> Int { return n + 1; } }
namespace calc { func twice(n: Int) -> Int { return next(next(n)); } }
func main() -> Int {
    let n = 2;
    namespace {
        let n = 38;
        @public let value = calc.twice(n);
    }
    return n + value;
}
]=])
check(42 "" "" --run "${program}")

# An explicit Void return and falling off the end both run defer exactly once.
file(WRITE "${program}" [=[
func add(p: *Int) -> Void { *p += 1; }
func work(p: *Int, stop: Bool) -> Void {
    defer add(p);
    if (stop) { return; }
    let f: Fn(*Int, Void) = (q: *Int) => { *q += 2; };
    f(p);
}
func main() -> Int {
    let x = 38;
    work(&x, true);
    work(&x, false);
    return x;
}
]=])
check(42 "" "" --run "${program}")

file(WRITE "${program}" [=[
func order(x: String, y: String) -> Bool {
    return x < y && y > x && x <= x && y >= y && !(y < x);
}
func main() -> Int {
    if (order("ab", "abc") && order("z", "zz")) { return 42; }
    return 0;
}
]=])
check(42 "" "" --run "${program}")

# Exit annotations run after body defers, in reverse modifier order.
file(WRITE "${program}" [=[
func putchar(n: Int) -> Int;
@enter @first @second func work() -> Int { defer done(); return 42; }
annotation @enter = onEnter(begin);
annotation @first = onExit(one);
annotation @second = onExit(two);
func begin() -> Void { putchar(65); }
func done() -> Void { putchar(66); }
func two() -> Void { putchar(67); }
func one() -> Void { putchar(68); }
func main() -> Int { return work(); }
]=])
check(42 "ABCD" "" --run "${program}")

# A lexical rename inside a source lambda must preserve an escaping capture.
file(WRITE "${program}" [=[
func answer() -> Fn(Int, Int) {
    namespace {
        let n = 40;
        @public let add: Fn(Int, Int) = (x: Int) => x + n;
    }
    return add;
}
func main() -> Int { let f = answer(); return f(2); }
]=])
check(42 "" "" --run "${program}")

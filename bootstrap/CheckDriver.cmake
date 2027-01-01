# Run outside the checkout even when the build directory lives inside it.
function(check status out err)
    execute_process(COMMAND "${DRIVER}" ${ARGN} WORKING_DIRECTORY "/"
        RESULT_VARIABLE actual OUTPUT_VARIABLE stdout ERROR_VARIABLE stderr)
    if(NOT actual STREQUAL status OR NOT stdout STREQUAL out OR NOT stderr STREQUAL err)
        message(FATAL_ERROR "${ARGN} returned ${actual}, expected ${status}\nstdout=[${stdout}] expected=[${out}]\nstderr=[${stderr}] expected=[${err}]")
    endif()
endfunction()

set(usage "usage: elite-bootstrap --help | --version | --sources <directory> | --locate <file> <byte-offset> | --span <file> <start> <end> | --deps <entry> | --sdf <file> | --parse <grammar> <file> | --ast <grammar> <file> | --check <grammar> <entry> | --types <grammar> <entry>\n")
check(0 "${usage}" "" --help)
check(0 "Elite bootstrap driver B0\n" "" --version)
check(2 "" "${usage}")
check(2 "" "${usage}" --unknown)
check(2 "" "${usage}" --sources)
check(2 "" "${usage}" --help extra)

set(root "${CMAKE_CURRENT_BINARY_DIR}/bootstrap driver")
file(MAKE_DIRECTORY "${root}/nested.e")
file(WRITE "${root}/nested.e/hidden.e" "")
file(WRITE "${root}/ignored.txt" "")
file(WRITE "${root}/z.e" "")
file(WRITE "${root}/a.e" "中\r\nxy\n")
file(CREATE_LINK "${root}/a.e" "${root}/alias.e" SYMBOLIC)
check(0 "a.e\nz.e\n" "" --sources "${root}")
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

set(grammar "${root}/grammar.sdf3")
set(input "${root}/input.txt")
function(parse_case rules text status out err)
    file(WRITE "${grammar}" "module Test\ncontext-free start-symbols S\n${rules}\n")
    file(WRITE "${input}" "${text}")
    check("${status}" "${out}" "${err}" --parse "${grammar}" "${input}")
endfunction()

set(expr [=[lexical syntax
LAYOUT = [\ \t\n]
Number = [0-9]+
context-free syntax
S.Add = S "+" S
S = Number]=])
parse_case("${expr}" " 12 +\n34 " 0 "accepted\n" "")
parse_case("${expr}" "1+2+3" 1 "" "${input}:1:1: ambiguous input\n")
parse_case("${expr}" "1+\nx" 1 "" "${input}:2:1: unexpected input\n")
parse_case("${expr}" "1+" 1 "" "${input}:1:3: unexpected input\n")
parse_case("lexical syntax\nS = S \"a\"\nS =" "" 0 "accepted\n" "")
parse_case("lexical syntax\nS = S \"a\"\nS =" "aaa" 0 "accepted\n" "")
parse_case("lexical syntax\nS = A\nS = B\nA = \"x\"\nB = \"x\"" "x" 1 "" "${input}:1:1: ambiguous input\n")
parse_case("lexical syntax\nS = S\nS =" "" 1 "" "${input}:1:1: ambiguous input\n")
parse_case("lexical syntax\nS = A \"b\"\nS = \"ac\"\nA = A\nA = \"a\"" "ac" 0 "accepted\n" "")
parse_case("context-free syntax\nS = \"中\"* \"!\"?" "中中!" 0 "accepted\n" "")
parse_case("lexical syntax\nS = Missing" "" 1 "" "${grammar}: invalid or unsupported grammar\n")
parse_case("lexical syntax\nS = [z-a]" "" 1 "" "${grammar}: invalid or unsupported grammar\n")
parse_case("lexical syntax\nS = [a-ca]" "a" 0 "accepted\n" "")
parse_case("lexical syntax\nS = \"!\" A\nA = A A\nA = \"x\"" "!xxx" 1 "" "${input}:1:2: ambiguous input\n")

# Parse through the same SDF declaration reader as --sdf.
parse_case("lexical syntax S = [a-z]+ // letters\nS = \"if\" {reject}" "if" 1 "" "${input}:1:3: unexpected input\n")
parse_case("lexical syntax S = [a-z]+\nS = \"if\" {reject}" "iffy" 0 "accepted\n" "")
parse_case("lexical syntax\nID = [a-z]+\nS = ID ID\nlexical restrictions\nID -/- [a-z]" "ab" 1 "" "${input}:1:3: unexpected input\n")
parse_case("lexical syntax\nS = [\\x41-\\x5A]" "Z" 0 "accepted\n" "")
parse_case("lexical syntax\nN = [0-9]+\ncontext-free syntax\nS = {N \",\"}+" "1,2,3" 0 "accepted\n" "")
set(operators [=[lexical syntax
N = [0-9]+
context-free syntax
S = N
S.Add = S "+" S {group Sum, left}
S.Mul = S "*" S {group Product, left}
S = "(" S ")" {bracket}
context-free priorities
Product > Sum]=])
parse_case("${operators}" "(1+2)*3+4*5+6" 0 "accepted\n" "")

# Reject import cycles and malformed operator tables before parsing input.
file(WRITE "${root}/Other.sdf3" "module Other\nimports Test\n")
file(WRITE "${root}/Test.sdf3" "module Test\nimports Other\ncontext-free start-symbols S\nlexical syntax S = \"x\"\n")
check(1 "" "${root}/Test.sdf3: invalid or unsupported grammar\n" --parse "${root}/Test.sdf3" "${input}")
parse_case("${operators}\nSum > Product" "1" 1 "" "${grammar}: invalid or unsupported grammar\n")

set(work "${CMAKE_CURRENT_BINARY_DIR}/elp cases")
file(MAKE_DIRECTORY "${work}/std" "${work}/extension" "${work}/client")
set(fixtures "${CMAKE_CURRENT_LIST_DIR}/fixtures/packages")
function(elite expected)
    execute_process(COMMAND "${ELITE}" ${ARGN} WORKING_DIRECTORY "${work}"
        RESULT_VARIABLE status ERROR_VARIABLE error OUTPUT_VARIABLE output)
    if(NOT "${status}" STREQUAL "${expected}")
        message(FATAL_ERROR "${ARGN} returned ${status}: ${error} ${output}")
    endif()
    set(log "${error}${output}" PARENT_SCOPE)
endfunction()

# The consumer's import root has no source copy of any published module.
elite(0 --lib "${root}/library/ownership" -o loans.elp)
elite(0 --inspect loans.elp)
foreach(key ir/check.e grammar/Ownership.sdf3 semantic/ownership)
    if(NOT log MATCHES "${key}")
        message(FATAL_ERROR "Missing record ${key}: ${log}")
    endif()
endforeach()
file(WRITE "${work}/client/ok.e" "import loans;
func main() -> Int { let x = 42; let view = ref x; return view; }")
file(WRITE "${work}/client/bad.e" "import loans;
func main() -> Int { let x = 42; let y := x; return x; }")
elite(0 --check client/ok.e)
elite(1 --check client/bad.e)
if(NOT log MATCHES "use after move")
    message(FATAL_ERROR "Expected packaged policy rejection: ${log}")
endif()
elite(0 --lib "${fixtures}/tools" -o tools.elp)
elite(0 --lib "${fixtures}/std/math" -o std/math.elp)
file(COPY "${fixtures}/app/main.e" DESTINATION "${work}/client")
elite(0 --check client/main.e)

# A new spelling and its runtime implementation both come from this package.
file(WRITE "${work}/extension/demo.e" "func twice(x: Int) -> Int { return x + x; }")
file(WRITE "${work}/extension/Double.sdf3" [=[module Double
imports Elite
// @ir Twice call twice
context-free syntax
  Expr.Twice = "twice!" "(" Expr ")" {group Call}
]=])
elite(0 --lib extension -o extra.elp)
file(WRITE "${work}/client/custom.e" "import extra; func main() -> Int { return twice!(21); }")
elite(0 --check client/custom.e)
# Both grammar and Elite transformation must work without the source package.
elite(0 --lib "${root}/examples/syntax/transform" -o transform.elp)
configure_file("${root}/examples/syntax/rewrite.e" "${work}/client/rewrite.e" COPYONLY)
elite(0 --check client/rewrite.e)

# Generated declarations should be published once, without also saving
# the expansion requests as residual syntax.
elite(0 --lib "${root}/examples/syntax/records" -o records.elp)
file(MAKE_DIRECTORY "${work}/producer")
file(WRITE "${work}/producer/api.e" [=[
import records;
record Answer(Int) via answer;
record Nested(Answer) via nested;
getter Nested.value as unwrap;
]=])
elite(0 --lib producer/api.e -o generatedRecords.elp)
elite(0 --inspect generatedRecords.elp)
if(log MATCHES "ast/api.e" OR NOT log MATCHES "ir/api.e")
    message(FATAL_ERROR "Expected generated records in typed IR only: ${log}")
endif()
file(WRITE "${work}/client/boxes.e" [=[
import generatedRecords;
func readBox(x: Nested) -> Int { return unwrap(x).value; }
func main() -> Int { return readBox(nested(answer(42))); }
]=])
elite(0 --check client/boxes.e)
file(WRITE "${work}/producer/wrapped.e" [=[
import records;
record Wrapper(Int) via wrap;
macro wrappedValue(x) { return wrap(x).value; }
]=])
elite(0 --lib producer/wrapped.e -o wrappers.elp)
elite(0 --inspect wrappers.elp)
if(NOT log MATCHES "ast/wrapped.e" OR NOT log MATCHES "ir/wrapped.e")
    message(FATAL_ERROR "Expected a residual macro and generated IR: ${log}")
endif()
file(WRITE "${work}/client/useWrapper.e" "import wrappers; func main() -> Int { return @wrappedValue(42); }")
elite(0 --check client/useWrapper.e)
file(WRITE "${work}/client/duplicate.e" "import records; struct Answer {} record Answer(Int) via answer;")
elite(1 --check client/duplicate.e)
if(NOT log MATCHES "Duplicate.*Answer")
    message(FATAL_ERROR "Generated symbols bypassed duplicate checks: ${log}")
endif()
file(WRITE "${work}/client/unknown.e" "import records; record Answer(Int) via answer; getter Answer.other as read;")
elite(1 --check client/unknown.e)
if(NOT log MATCHES "Unknown getter field: Answer.other")
    message(FATAL_ERROR "Missing generator diagnostic: ${log}")
endif()
# Invalid generator output must fail at expansion, before ordinary translation.
file(MAKE_DIRECTORY "${work}/invalidGenerator")
file(WRITE "${work}/invalidGenerator/Bad.sdf3" [=[module Bad
imports Elite
// @ir BadDecl declarations badDecl
context-free syntax
  Stmt.BadDecl = "badDecl!" Name ";"
]=])
file(WRITE "${work}/invalidGenerator/bad.e" [=[
func badDecl(n: Syntax) -> Syntax { return quote { 1; }; }
]=])
file(WRITE "${work}/client/invalidDecl.e" "import invalidGenerator; badDecl! Test;")
elite(1 --check client/invalidDecl.e)
if(NOT log MATCHES "Expected a type, function or constant declaration")
    message(FATAL_ERROR "Non-declaration output accepted: ${log}")
endif()
elite(0 --lib "${root}/examples/generics/operations.e")
file(READ "${root}/examples/generics/main.e" app)
file(WRITE "${work}/client/generic.e" "${app}")
elite(0 --check client/generic.e)
# Only counters imports the policy. The caller has no loan syntax enabled.
elite(0 --lib "${root}/examples/ownership/interop/counters.e" -o counters.elp)
elite(0 --lib "${root}/examples/ownership/interop/legacy.e" -o legacy.elp)
configure_file("${work}/loans.elp" "${work}/ownership.elp" COPYONLY)
configure_file("${root}/examples/ownership/interop/main.e" "${work}/client/plain.e" COPYONLY)
elite(0 --check client/plain.e)
if(jit)
    elite(42 --run client/plain.e)
    elite(42 --run client/ok.e)
    elite(12 --run client/main.e)
    elite(42 --run client/custom.e)
    elite(42 --run client/rewrite.e)
    elite(42 --run client/boxes.e)
    elite(42 --run client/useWrapper.e)
    elite(42 --run client/generic.e)
endif()
if(native)
    elite(0 --build client/generic.e -o consumer)
    execute_process(COMMAND "${work}/consumer" RESULT_VARIABLE status)
    if(NOT status EQUAL 42)
        message(FATAL_ERROR "ELP executable returned ${status}")
    endif()
endif()
file(WRITE "${work}/broken.elp" "ELP")
elite(1 --inspect broken.elp)
if(NOT log MATCHES "invalid header")
    message(FATAL_ERROR "Invalid header not diagnosed")
endif()

# Ordinary bodies must not survive as AST. A mixed unit keeps just its macro.
elite(0 --inspect operations.elp)
if(log MATCHES "ast/" OR NOT log MATCHES "ir/operations.e")
    message(FATAL_ERROR "Expected an IR-only generic unit: ${log}")
endif()
set(elp "${CMAKE_CURRENT_LIST_DIR}/fixtures/elp")
elite(0 --lib "${elp}/mixed.e")
elite(0 --lib "${elp}/data.e")
file(WRITE "${work}/client/useMixed.e" [=[import mixed;
func main() -> Int { return @twiceMacro(10) + compileValue(10) + plus(1); }
]=])
file(WRITE "${work}/client/closure.e" "import data; func main() -> Int { return answer(); }")
elite(0 --check client/useMixed.e)
elite(0 --check client/closure.e)
file(WRITE "${work}/client/private.e" "import mixed; func main() -> Int { return mixed.twice(21); }")
elite(1 --check client/private.e)

# Rebind a generic descriptor and a nested compile-time dependency across archives.
file(MAKE_DIRECTORY "${work}/producer")
file(WRITE "${work}/producer/base.e" [=[
func identity(T: Type, x: T) -> T { return x; }
@comptime func bump(x: Int) -> Int { return x + 2; }
]=])
file(WRITE "${work}/producer/bridge.e" [=[
import base;
@comptime func outer(x: Int) -> Int { return bump(x); }
func wrap(x: Int) -> Int { return identity(Int, x); }
]=])
elite(0 --lib producer/base.e)
elite(0 --lib producer/bridge.e)
file(WRITE "${work}/client/cross.e" "import bridge; func main() -> Int { return wrap(outer(40)); }")
elite(0 --check client/cross.e)
if(jit)
    elite(42 --run client/useMixed.e)
    elite(42 --run client/closure.e)
    elite(42 --run client/cross.e)
    elite(0 --emit-llvm client/useMixed.e)
    if(log MATCHES "compileValue")
        message(FATAL_ERROR "Host function leaked into runtime module")
    endif()
endif()

# Even when its name is unchanged, a dependency with a new signature cannot
# silently bind an existing call to a different ABI.
file(WRITE "${work}/producer/base.e" [=[
func identity(x: Float) -> Float { return x; }
@comptime func bump(x: Int) -> Int { return x + 2; }
]=])
elite(0 --lib producer/base.e)
elite(1 --check client/cross.e)
if(NOT log MATCHES "incompatible function identity")
    message(FATAL_ERROR "Expected signature mismatch, got ${log}")
endif()

# Preserve raw callback types across ELP import alongside standard library calls.
file(MAKE_DIRECTORY "${work}/callback-src/lib")
file(WRITE "${work}/callback-src/lib/callbacks.e" [=[
import std.math;
func printf(format: String, ...) -> Int;
func invoke(f: CFn(Int, Int), x: Int) -> Int { return f(x); }
func increment(n: Int) -> Int { return n + 1; }
func result() -> Int { return invoke(increment, std.math.min(41, 43)); }
]=])
# Use an isolated import root so the std/math fixture above cannot shadow std.math.
file(MAKE_DIRECTORY "${work}/callback-root/app")
elite(0 --lib callback-src/lib/callbacks.e -o callback-root/callbacks.elp)
file(WRITE "${work}/callback-root/app/main.e" "import callbacks; func main() -> Int { return result(); }")
elite(0 --check callback-root/app/main.e)
if(jit)
    elite(42 --run callback-root/app/main.e)
endif()

# Reuse the producer’s instance and instantiate a new type from the archive.
file(WRITE "${work}/producer/entries.e" [=[
struct Pair(T: Type, U: Type) { let x: T; let y: U; }
specialize Score = Pair(Int, Int);
func sum(p: Score) -> Int { return p.x + p.y; }
func total(p: Pair(Int, Int)) -> Int { return p.x + p.y; }
]=])
elite(0 --lib producer/entries.e -o entries.elp)
file(WRITE "${work}/client/entries_test.e" [=[
import entries;
func main() -> Int {
    let p = Score(30, 8);
    p.y += 2;
    let q: entries.Pair(Int, Int) = entries.Pair(1, 1);
    let flag = entries.Pair(Bool, Int)(true, 42);
    if (!flag.x || flag.y != 42) { return 0; }
    return sum(p) + total(q);
}
]=])
elite(0 --check client/entries_test.e)
if(jit)
    elite(42 --run client/entries_test.e)
endif()

# Inspect the same post-expansion graph in LLVM-enabled and front-end-only builds.
elite(0 --emit-ir client/generic.e)
set(graph "${log}")
foreach(fragment "BoundGenericExpr" "TypeViewExpr" "CompareExpr : Bool Equal"
                 "signature=elite[Type, T, T] -> T" "BinaryExpr : Int32 Add")
    string(FIND "${graph}" "${fragment}" pos)
    if(pos EQUAL -1)
        message(FATAL_ERROR "Missing typed IR fragment ${fragment}")
    endif()
endforeach()
string(REGEX MATCH "FunctionDecl [^\n]*operations[.]elp/operations[.]e::@combine#[0-9]+" decl "${graph}")
string(REPLACE "FunctionDecl " "" symbol "${decl}")
string(FIND "${graph}" "GenericCallExpr : Int32 ${symbol} " call_pos)
if(NOT decl OR call_pos EQUAL -1)
    message(FATAL_ERROR "Generic call does not identify the imported definition")
endif()
elite(0 --emit-ir client/generic.e)
if(NOT graph STREQUAL log)
    message(FATAL_ERROR "IR numbering changed across compiler processes")
endif()
elite(0 --emit-ir client/useMixed.e)
if(log MATCHES "compileValue|twiceMacro" OR NOT log MATCHES "DirectCallExpr : Int32 [^ \n]*::@twice#")
    message(FATAL_ERROR "Expected the expanded macro to reference its private helper")
endif()

# Only the consumer defines the generic. Both its constraint and inference
# policy come from archives, with no source dependency on the import path.
set(predicates "${root}/examples/inference/predicates")
elite(0 --lib "${predicates}/widths.e")
elite(0 --lib "${root}/library/inference")
file(COPY "${predicates}/ops.e" DESTINATION "${work}/client")
configure_file("${predicates}/main.e" "${work}/client/predicates.e" COPYONLY)
elite(0 --check client/predicates.e)
if(jit)
    elite(42 --run client/predicates.e)
    elite(0 --emit-llvm client/predicates.e)
    if(log MATCHES "Word|BoxedField|BoxOf|AllOf|AnyOf")
        message(FATAL_ERROR "Compile-time predicate leaked into runtime module")
    endif()
endif()

# One client with a source provider, then only a compiled archive.
file(MAKE_DIRECTORY "${work}/template-source" "${work}/template-bin")
file(COPY "${root}/examples/stdlib/stack.e" "${root}/examples/stdlib/templates.e"
     DESTINATION "${work}/template-source")
file(COPY "${root}/examples/stdlib/templates.e" DESTINATION "${work}/template-bin")
elite(0 --lib template-source/stack.e -o template-bin/stack.elp)
elite(0 --inspect template-bin/stack.elp)
if(NOT log MATCHES "ast/stack.e")
    message(FATAL_ERROR "Missing template syntax in archive: ${log}")
endif()
foreach(dir template-source template-bin)
    elite(0 --check ${dir}/templates.e)
    if(jit)
        elite(42 --run ${dir}/templates.e)
    endif()
endforeach()

file(WRITE "${work}/producer/cells.e" [=[
template Cell(T: Type) { struct Self { let value: T; } }
template Shell(T: Type) {
    specialize __Inner = Cell(T);
    struct Self { let item: __Inner; }
    func makeSelf(v: T) -> Self { return Self(__Inner(v)); }
}
specialize DefaultCell = Cell(Int);
func readDefault(v: DefaultCell) -> Int { return v.value; }
]=])
elite(0 --lib producer/cells.e -o cells.elp)
file(WRITE "${work}/client/check_cells.e" [=[
import cells;
template Cell(T: Type) { struct Self { let other: T; } }
specialize Local = Cell(Int);
specialize Remote = cells.Cell(Int);
func main() -> Int {
    let nested = cells.Shell(Int)(10);
    let x = Local(10);
    let y = Remote(10);
    return nested.item.value + x.other + y.value + readDefault(DefaultCell(12));
}
]=])
elite(0 --check client/check_cells.e)
if(jit)
    elite(42 --run client/check_cells.e)
endif()

file(WRITE "${work}/client/other.e" "template Cell(T: Type) { struct Self { let n: T; } }")
file(WRITE "${work}/client/ambiguous_template.e" [=[
import cells;
import other;
specialize Bad = Cell(Int);
]=])
elite(1 --check client/ambiguous_template.e)
if(NOT log MATCHES "Ambiguous template: Cell")
    message(FATAL_ERROR "Missing template ambiguity diagnostic: ${log}")
endif()
file(WRITE "${work}/client/qualified_template.e" [=[
import cells;
import other;
specialize A = cells.Cell(Int);
specialize B = other.Cell(Int);
func main() -> Int { let a = A(40); let b = B(2); return a.value + b.n; }
]=])
elite(0 --check client/qualified_template.e)
if(jit)
    elite(42 --run client/qualified_template.e)
endif()

# Only the archive is visible to the consumer. All array work folds in the front end.
elite(0 --lib "${root}/examples/comptime/table.e" -o table.elp)
configure_file("${root}/examples/comptime/main.e" "${work}/client/table_test.e" COPYONLY)
elite(0 --emit-ir client/table_test.e)
if(NOT log MATCHES "IntegerConstant : Int32 42" OR log MATCHES "DirectCallExpr .*::@(score|buildTable)#")
    message(FATAL_ERROR "Expected array evaluation to fold to 42: ${log}")
endif()
if(jit)
    elite(42 --run client/table_test.e)
endif()
file(WRITE "${work}/client/table_bad.e" [=[import table;
func read(col: Int) -> Int {
    let a = buildTable(20);
    return a[0, col];
}
func main() -> Int { return eval(read(2)); }
]=])
elite(1 --check client/table_bad.e)
if(NOT log MATCHES "Compile-time evaluation: array index out of bounds")
    message(FATAL_ERROR "Expected per-axis bounds check: ${log}")
endif()

# Fold a whole record and a projected array, but retain the runtime lookup.
elite(0 --lib "${root}/examples/comptime/records/config.e" -o config.elp)
configure_file("${root}/examples/comptime/records/main.e" "${work}/client/generated.e" COPYONLY)
elite(0 --emit-ir client/generated.e)
if(log MATCHES "DirectCallExpr [^\n]*::@makeConfig#" OR NOT log MATCHES "DirectCallExpr [^\n]*::@lookup#")
    message(FATAL_ERROR "Incorrect staged record call: ${log}")
endif()
if(jit)
    elite(42 --run client/generated.e)
endif()

# Type generators can inspect a caller-defined record and pass scalars to private helpers.
elite(0 --lib "${root}/examples/comptime/types/shapes.e" -o shapes.elp)
configure_file("${root}/examples/comptime/types/main.e" "${work}/client/type_test.e" COPYONLY)
elite(0 --emit-ir client/type_test.e)
string(FIND "${log}" "signature=elite[[Int32; 2, 2]] -> Int32" grid)
if(grid EQUAL -1 OR log MATCHES "::@(firstField|square|matrix)#")
    message(FATAL_ERROR "Expected only the generated type in runtime IR: ${log}")
endif()
if(jit)
    elite(42 --run client/type_test.e)
endif()
file(WRITE "${work}/client/typed.e" [=[import shapes;
struct Row { let valid: Bool; let item: Int; }
let Grid = matrix(Row, 2 - 1, 2);
func read(a: [Int; 2, 2]) -> Int { return a[1, 1]; }
func main() -> Int {
    let a: Grid = [[0, 0], [0, 42]];
    return read(a);
}
]=])
elite(0 --check client/typed.e)
function(reject_type expression diagnostic)
    file(WRITE "${work}/client/bad_type.e"
        "import shapes; struct Row { let x: Int; } func test(n: Int) -> Int { let M = ${expression}; return 0; }")
    elite(1 --check client/bad_type.e)
    if(NOT log MATCHES "${diagnostic}")
        message(FATAL_ERROR "Unexpected type generator error: ${log}")
    endif()
endfunction()
reject_type("matrix(Row, 1, 2)" "Field index out of bounds")
reject_type("matrix(Int, 0, n)" "cannot access runtime storage")
reject_type("matrix(Int, 0, true)" "Scalar argument type mismatch")
reject_type("arrayOf(Int, -1)" "non-negative fixed array length")
reject_type("shapes.square(Int, 2)" "Unknown function")

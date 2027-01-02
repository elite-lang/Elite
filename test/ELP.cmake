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

# One import brings the code and syntax of a module into scope together.
file(READ "${root}/test/fixtures/Power.e" power)
file(WRITE "${work}/combined/Power.e" "struct Number { let value: Int; }\n${power}\nfunc base() -> Int { return Number(2).value; }")
elite(0 --check combined/Power.e)
file(WRITE "${work}/combined/mixed.e" "import Power; func main() -> Int { return base() ** 5; }")
elite(32 --run combined/mixed.e)
file(APPEND "${work}/combined/Power.e" [=[

func local() -> Int { return base() ** 3; }
// syntax Ignored { }
syntax Twice {
    use Elite
    bind ir Twice call twice
    rules
        Expr.Twice = "twice!" "(" Expr ")" {group Call}
}
func twice(x: Int) -> Int { return x + x; }
]=])
elite(0 --lib combined/Power.e -o packed.elp)
file(WRITE "${work}/client/usePacked.e" "import packed; func main() -> Int { return twice!(base() ** 4) + local(); }")
elite(40 --run client/usePacked.e)
file(WRITE "${work}/combined/Old.sdf3" "syntax Old\nuse Elite\n")
elite(1 --check combined/Old.sdf3)
file(WRITE "${work}/combined/legacy.e" "import Old; func main() -> Int { return 0; }")
elite(1 --check combined/legacy.e)

# The consumer's import root has no source copy of any published module.
elite(0 --lib "${root}/library/ownership" -o loans.elp)
elite(0 --inspect loans.elp)
foreach(key ir/check.e grammar/Ownership.e semantic/ownership)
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
file(WRITE "${work}/extension/Double.e" [=[syntax Double {
use Elite
bind ir Twice call twice
rules
  Expr.Twice = "twice!" "(" Expr ")" {group Call}
}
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
file(WRITE "${work}/invalidGenerator/Notation.e" [=[syntax Bad {
use Elite
bind ir BadDecl declarations badDecl
rules
  Stmt.BadDecl = "badDecl!" Name ";"
}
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

# Descriptor inference must work with no AST for the generic declaration.
file(WRITE "${work}/client/inferred.e" [=[
import base;
func main() -> Int { return base.identity(21) + base.identity(Int, 21); }
]=])
elite(0 --check client/inferred.e)
if(jit)
    elite(42 --run client/inferred.e)
endif()

# The archive has no source AST. All three uses share the same concrete
# declaration, and a side-effecting runtime input is evaluated once.
file(WRITE "${work}/client/builder.e" [=[
import base;
func main() -> Int {
    let fn = irNewFunction(Int);
    let x = fn.parameter(Int);
    fn.ret(fn.inline(base.identity, fn.call(base.identity, x)));
    let generated = functionOf(fn.build());
    let n = 20;
    let result = generated(n++);
    return result + $(base.identity(1)) + base.identity(n);
}
]=])
elite(0 --emit-ir client/builder.e)
string(REGEX MATCHALL "FunctionDecl [^\n]*builder[$][0-9]+" targets "${log}")
list(LENGTH targets target_count)
if(NOT target_count EQUAL 1)
    message(FATAL_ERROR "Expected one concrete ELP target: ${log}")
endif()
if(jit)
    elite(42 --run client/builder.e)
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
string(FIND "${graph}" "BoundGenericExpr : c[Int32, Int32] -> Int32 ${symbol} " bound_pos)
string(FIND "${graph}" "IntegerConstant : Int32 12" folded_pos)
if(NOT decl OR bound_pos EQUAL -1 OR folded_pos EQUAL -1)
    message(FATAL_ERROR "Imported combine is missing its shared entry or known-call specialization")
endif()
elite(0 --emit-ir client/generic.e)
if(NOT graph STREQUAL log)
    message(FATAL_ERROR "IR numbering changed across compiler processes")
endif()
elite(0 --emit-ir client/useMixed.e)
if(log MATCHES "compileValue|twiceMacro" OR NOT log MATCHES "DirectCallExpr : Int32 [^\n]*::@twice#")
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
    # Qualified and unqualified references to the same declaration share
    # its instance, even if the builtin type argument uses another spelling.
    file(WRITE "${work}/${dir}/identity.e" [=[
import stack;
func read(s: Stack(Int)) -> Int { return s.topOr(0); }
func main() -> Int {
    let s = stack.Stack(Int32)();
    s.push(42);
    return read(s);
}
]=])
    elite(0 --check ${dir}/identity.e)
    if(jit)
        elite(42 --run ${dir}/identity.e)
    endif()
    elite(0 --check ${dir}/templates.e)
    if(jit)
        elite(42 --run ${dir}/templates.e)
    endif()
endforeach()

file(WRITE "${work}/producer/fixed.e" [=[
template Fixed(T: Type, n: Int, enabled: Bool, tag: String, gain: Float32) {
    struct Self { let values: [T; n]; }
    func last(x: Self) -> T {
        if (enabled && tag == "ok" && gain == 0.5) { return x.values[n - 1]; }
        return x.values[0];
    }
}
]=])
elite(0 --lib producer/fixed.e -o fixed.elp)
file(WRITE "${work}/client/fixed_values.e" [=[
import fixed;
func read(b: Fixed(Int, 2, true, "ok", 0.5)) -> Int { return b.last(); }
func main() -> Int {
    const n = 1 + 1;
    return read(fixed.Fixed(Int32, n, true, "o" + "k", 0.5)([0,42]));
}
]=])
elite(0 --check client/fixed_values.e)
if(jit)
    elite(42 --run client/fixed_values.e)
endif()

# A generated method must retain its array even if the producer is replayed.
file(WRITE "${work}/producer/table.e" [=[
template Table(T: Type, rows: Int, values: [T; rows, rows]) {
    struct Self { let index: Int; }
    func get(t: Self) -> Int { return values[t.index, 0]; }
}
specialize Answer = Table(Int, 1 + 1, [[0, 1], [6 * 7, 2]]);
func answer() -> Int { return Answer(1).get(); }
]=])
elite(0 --lib producer/table.e -o table.elp)
file(WRITE "${work}/client/table_values.e" [=[
import table;
func main() -> Int {
    let x = table.Table([[0, 1], [42, 2]])(1);
    if (x.get() != table.answer()) { return 0; }
    return x.get();
}
]=])
elite(0 --check client/table_values.e)
if(jit)
    elite(42 --run client/table_values.e)
endif()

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
file(WRITE "${work}/client/distinct_templates.e" [=[
import cells;
import other;
func read(x: cells.Cell(Int)) -> Int { return x.value; }
func bad(x: other.Cell(Int32)) -> Int { return read(x); }
]=])
elite(1 --check client/distinct_templates.e)
if(NOT log MATCHES "Argument type mismatch")
    message(FATAL_ERROR "Different template declarations must stay distinct: ${log}")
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

# The input layout belongs to the client. The generator itself is available only in the archive.
set(projection "${root}/examples/comptime/projection")
elite(0 --lib "${projection}/projection.e" -o projection.elp)
configure_file("${projection}/main.e" "${work}/client/project.e" COPYONLY)
elite(0 --emit-ir client/project.e)
string(REGEX MATCHALL "StructDecl [^\n]*@sample#[0-9]+, @valid#[0-9]+" projected "${log}")
list(LENGTH projected count)
if(NOT count EQUAL 1)
    message(FATAL_ERROR "Expected one shared projection layout: ${log}")
endif()
if(jit)
    elite(42 --run client/project.e)
endif()

# A layout in the published IR must match a fresh call to the restored generator.
file(WRITE "${work}/producer/numbered.e" [=[
func numbered(T: Type) -> Type { return recordOf("item", T, "number", Int); }
let Entry = numbered(Int);
func total(e: Entry) -> Int { return e.item + e.number; }
]=])
elite(0 --lib producer/numbered.e -o numbered.elp)
elite(0 --inspect numbered.elp)
if(NOT log MATCHES "ir/numbered.e")
    message(FATAL_ERROR "Missing generated record IR")
endif()
file(WRITE "${work}/client/numbered_test.e" [=[import numbered;
let Item = numbered(Int);
func main() -> Int { return total(Item(40, 2)); }
]=])
elite(0 --check client/numbered_test.e)
if(jit)
    elite(42 --run client/numbered_test.e)
endif()
reject_type("recordOf(\"a\", Int, \"a\", Bool)" "Duplicate field")
reject_type("recordOf(\"a-b\", Int)" "valid field name")
reject_type("recordOf(\"x\", Int, \"y\")" "name and type pairs")
reject_type("recordOf(\"x\", Void)" "Void field")

# Filter and rename fields from a client type in a generator-only library.
set(columns "${root}/examples/comptime/columns")
elite(0 --lib "${columns}/columns.e" -o columns.elp)
configure_file("${columns}/main.e" "${work}/client/columns_test.e" COPYONLY)
elite(0 --emit-ir client/columns_test.e)
if(NOT log MATCHES "StructDecl [^\n]*@tick_start#[0-9]+, @tick_stop#[0-9]+" OR
   log MATCHES "@tick_valid#|::@integers#")
    message(FATAL_ERROR "Expected only the two projected integer fields: ${log}")
endif()
if(jit)
    elite(42 --run client/columns_test.e)
endif()
reject_type("recordOf(fields())" "nonempty Fields")
reject_type("recordOf(fields(Row).append(\"x\", Int))" "Duplicate field")
reject_type("recordOf(fields().append(\"a-b\", Int))" "valid field name")
reject_type("recordOf(fields().append(\"n\", Int)[0].offset)" "Field offset requires a record layout")

# The logical code model is written in Elite. Its metadata records must
# survive publication even though they have no runtime StructDecl.
elite(0 --check "${root}/examples/compiler/inspect.e")
elite(0 --check "${root}/examples/compiler/imports.e")
elite(0 --check "${root}/examples/compiler/schema.e")
elite(0 --check "${root}/examples/compiler/typed.e")
file(MAKE_DIRECTORY "${work}/compiler")
elite(0 --lib "${root}/library/compiler/model.e" -o compiler/model.elp)
configure_file("${root}/examples/compiler/inspect.e" "${work}/client/inspect_code.e" COPYONLY)
elite(0 --emit-ir client/inspect_code.e)
if(log MATCHES "FunctionInfo|NodeInfo|::@describeFunction#|::@adjust#")
    message(FATAL_ERROR "Compile-time descriptions leaked into runtime IR: ${log}")
endif()
file(WRITE "${work}/client/model_types.e" [=[import compiler.model;
func main() -> Int {
    if (compiler.model.describeFloat(Float64).bits == 64 &&
        !describeInteger(UInt32).signed) { return 42; }
    return 0;
}
]=])
elite(0 --check client/model_types.e)
configure_file("${root}/examples/compiler/imports.e" "${work}/client/imports.e" COPYONLY)
elite(0 --emit-ir client/imports.e)
if(log MATCHES "ImportInfo|ImportList|::@directImports#")
    message(FATAL_ERROR "Import metadata leaked into runtime IR: ${log}")
endif()
file(WRITE "${work}/client/import_order.e" [=[import compiler.model;
func verify(source: Syntax) -> Syntax {
    let deps = directImports(source);
    if (deps.count != 3 || importAt(deps, 0).path != "missing.a" ||
        importAt(deps, 1).path != "missing.b" || importAt(deps, 2).path != "missing.a" ||
        importAt(deps, 0).node.line >= importAt(deps, 2).node.line) {
        return syntaxError("Incorrect direct imports");
    }
    return importAt(deps, 0).node.syntax;
}
func main() -> Int {
    let first = verify(quote {
        import missing.a;
        func nested() -> Int { import missing.inner; return 0; }
        import missing.b;
        import missing.a;
    });
    return first.line;
}
]=])
elite(0 --check client/import_order.e)

# The manifest uses logical names only. No dependency files are installed.
elite(0 --check "${root}/examples/compiler/packages.e")
configure_file("${root}/examples/compiler/packages.e" "${work}/client/packages.e" COPYONLY)
elite(0 --check client/packages.e)
if(jit)
    elite(4 --run client/packages.e)
endif()
function(reject_manifest entries reason)
    file(WRITE "${work}/client/bad_manifest.e"
        "import compiler.model; func main() -> Int {
            let manifest = quote { func packages() -> Void { ${entries} } };
            let plan = packageOrder(bodyOf(describeFunction(manifest[0])), \"app\");
            return plan.childCount;
        }")
    elite(1 --check client/bad_manifest.e)
    string(FIND "${log}" "${reason}" found)
    if(found LESS 0)
        message(FATAL_ERROR "Expected ${reason}, got ${log}")
    endif()
endfunction()
reject_manifest([[{ "app"; import a; } { "a"; import b; } { "b"; import a; }]]
                "Import cycle: app -> a -> b -> a")
reject_manifest([[{ "app"; import app; }]] "Import cycle: app -> app")
reject_manifest([[{ "app"; import a; } { "a"; import missing; }]] "Missing package: app -> a -> missing")
reject_manifest([[{ "app"; } { "app"; }]] "Duplicate package: app")
reject_manifest([[{ "app"; return 0; }]] "Expected only imports after package name: app")
reject_manifest([[{}]] "Expected a nonempty package block")
reject_manifest([[{ import a; }]] "Expected a package name")

file(WRITE "${work}/client/bad_index.e" [=[import compiler.model;
func main() -> Int {
    let bad = importAt(directImports(quote {}), 0);
    return 0;
}
]=])
elite(1 --check client/bad_index.e)
if(NOT log MATCHES "Import index out of range")
    message(FATAL_ERROR "Expected import bounds diagnostic: ${log}")
endif()
if(jit)
    elite(42 --run client/inspect_code.e)
    elite(42 --run client/model_types.e)
    elite(42 --run client/imports.e)
endif()
file(WRITE "${work}/client/model_bad.e" [=[import compiler.model;
func main() -> Int { let bad = describeFunction(quote { 42 }); return 0; }
]=])
elite(1 --check client/model_bad.e)
if(NOT log MATCHES "describeFunction expects a function declaration")
    message(FATAL_ERROR "Expected the Elite view's own diagnostic: ${log}")
endif()

# Inspect bound code through an Elite library with no source on the import path.
elite(0 --lib "${root}/library/compiler/ir.e" -o compiler/ir.elp)
# Nested compiler/ir directories are namespaces, so compiler.ir resolves to the library.
configure_file("${work}/compiler/ir.elp" "${work}/library/compiler/ir.elp" COPYONLY)
# Ordinary eval opts in through a direct import, including from binary packages.
elite(0 --lib "${root}/library/compiler/evaluator.e" -o library/compiler/evaluator.elp)
# Both public and qualified imports must resolve without a source checkout.
configure_file("${work}/library/compiler/evaluator.elp" "${work}/compiler/evaluator.elp" COPYONLY)
configure_file("${root}/examples/compiler/eval.e" "${work}/client/eval.e" COPYONLY)
elite(0 --emit-ir client/eval.e)
if(NOT log MATCHES "IntegerConstant : Int32 42" OR log MATCHES "DirectCallExpr")
    message(FATAL_ERROR "Expected folded sum calls: ${log}")
endif()
# The generator must resolve nested calls using imports visible at the call site.
file(WRITE "${work}/client/libsum.e" [=[func twice(x: Int) -> Int { return x * 2; }
func answer(x: Int) -> Int { return twice(x + 1); }
]=])
elite(0 --lib client/libsum.e -o arithmetic.elp)
file(WRITE "${work}/client/eval_scoped.e" [=[func main() -> Int {
    import library.compiler.evaluator;
    import arithmetic;
    return eval(answer(20));
}
]=])
elite(0 --emit-ir client/eval_scoped.e)
if(NOT log MATCHES "IntegerConstant : Int32 42")
    message(FATAL_ERROR "Expected a folded block-local package call: ${log}")
endif()
file(WRITE "${work}/client/eval_types.e" [=[import library.compiler.evaluator;
func valid(x: Int) -> Bool { return x > 3; }
func yes() -> Bool { return eval(valid(5)); }
func label() -> String { return eval("hello"); }
func scale() -> Float64 { return eval(1.5 * 2.0); }
func main() -> Int { return eval(6 * 7); }
]=])
elite(0 --emit-ir client/eval_types.e)
foreach(result "BoolConstant : Bool true" "StringConstant : String" "FloatConstant : Float64 3")
    if(NOT log MATCHES "${result}")
        message(FATAL_ERROR "Missing scalar eval result ${result}: ${log}")
    endif()
endforeach()
file(WRITE "${work}/client/eval_zero.e" [=[import library.compiler.evaluator; func main() -> Int { return eval(1 / 0); }
]=])
elite(1 --check client/eval_zero.e)
if(NOT log MATCHES "ir.elp" OR NOT log MATCHES "division by zero")
    message(FATAL_ERROR "Expected a diagnostic from the packaged Elite evaluator: ${log}")
endif()
# Compare the same expressions with and without the bootstrap evaluator.
set(arithmetic_cases [=[func small() -> Int8 { return eval(Int8(-128) / Int8(3)); }
func neg() -> Int { return eval(-127 % 3); }
func large() -> UInt64 { return eval(UInt64(18446744073709551615) / UInt64(3)); }
func main() -> Int { return eval(127 / 3); }
func top() -> UInt64 { return eval(UInt64(18446744073709551615) / UInt64(1)); }
func min() -> Int64 { return eval(Int64(-9223372036854775808) / Int64(1)); }
func high() -> UInt64 { return eval(UInt64(18446744073709551615) % UInt64(9223372036854775808)); }
func fraction() -> Float64 { return eval(7.0 / 2.0); }
func negativeDivisor() -> Int16 { return eval(Int16(123) / Int16(-4)); }
func bothNegative() -> Int32 { return eval(-123 / -4); }
func smallDividend() -> Int32 { return eval(-3 % -7); }
func byMinusOne() -> Int32 { return eval(-42 / -1); }
func highQuotient() -> UInt64 { return eval(UInt64(18446744073709551615) / UInt64(2)); }
func wrapAdd() -> Int8 { return eval(Int8(127) + Int8(1)); }
func wrapSub() -> UInt16 { return eval(UInt16(0) - UInt16(1)); }
func wrapMul() -> UInt64 { return eval(UInt64(18446744073709551615) * UInt64(3)); }
func wrapNeg() -> Int64 { return eval(-Int64(-9223372036854775808)); }
func shiftSigned() -> Int8 { return eval(Int8(-125) >> Int8(3)); }
func shiftUnsigned() -> UInt64 { return eval(UInt64(18446744073709551615) >> UInt64(63)); }
func shiftLeft() -> Int32 { return eval(1 << 31); }
func bits() -> UInt8 { return eval((~UInt8(7) & UInt8(127)) | (UInt8(1) ^ UInt8(3))); }
]=])
file(WRITE "${work}/client/arithmetic_host.e" "${arithmetic_cases}")
file(WRITE "${work}/client/arithmetic_elite.e" "import library.compiler.evaluator;
${arithmetic_cases}")
foreach(engine host elite)
    elite(0 --emit-ir client/arithmetic_${engine}.e)
    string(REGEX MATCHALL "(Integer|Float)Constant : [A-Za-z0-9]+ [-0-9.]+" values_${engine} "${log}")
endforeach()
list(LENGTH values_host arithmetic_count)
if(NOT arithmetic_count EQUAL 21 OR NOT values_host STREQUAL values_elite)
    message(FATAL_ERROR "Arithmetic mismatch: ${values_host} vs ${values_elite}")
endif()
foreach(expr "Int8(1) << Int8(8)" "Int8(1) >> Int8(-1)" "UInt64(1) >> UInt64(64)")
    file(WRITE "${work}/client/shift_invalid.e"
        "import library.compiler.evaluator; func main() -> Int { return Int(eval(${expr})); }")
    elite(1 --check client/shift_invalid.e)
    if(NOT log MATCHES "ir.elp" OR NOT log MATCHES "invalid shift count")
        message(FATAL_ERROR "Expected Elite shift diagnostic for ${expr}: ${log}")
    endif()
endforeach()
foreach(expr "Int8(-128) % Int8(-1)" "Int64(-9223372036854775808) / Int64(-1)")
    file(WRITE "${work}/client/div_overflow.e"
        "import library.compiler.evaluator; func main() -> Int { return Int(eval(${expr})); }")
    elite(1 --check client/div_overflow.e)
    if(NOT log MATCHES "ir.elp" OR NOT log MATCHES "signed division overflow")
        message(FATAL_ERROR "Expected Elite signed overflow for ${expr}: ${log}")
    endif()
endforeach()
configure_file("${root}/examples/compiler/eval_aggregate.e" "${work}/client/eval_aggregate.e" COPYONLY)
elite(0 --emit-ir client/eval_aggregate.e)
if(NOT log MATCHES "ConstructExpr : Scores" OR NOT log MATCHES "IntegerConstant : Int32 21"
   OR log MATCHES "DirectCallExpr")
    message(FATAL_ERROR "Expected a constant record containing an array: ${log}")
endif()
file(WRITE "${work}/client/eval_array.e" [=[import library.compiler.evaluator;
func items() -> [Int; 2] { return eval([40 + 2, 3]); }
]=])
elite(0 --emit-ir client/eval_array.e)
if(NOT log MATCHES "IntegerConstant : Int32 42" OR log MATCHES "BinaryExpr")
    message(FATAL_ERROR "Expected a folded array: ${log}")
endif()
file(WRITE "${work}/client/eval_incomplete.e" [=[import library.compiler.evaluator;
func make() -> [Int; 2] {
    let a: [Int; 2];
    a[0] = 1;
    return a;
}
func test() -> [Int; 2] { return eval(make()); }
]=])
elite(1 --check client/eval_incomplete.e)
if(NOT log MATCHES "Uninitialized IR read")
    message(FATAL_ERROR "Expected incomplete array rejection in Elite: ${log}")
endif()
# A replacement evaluator cannot pass a residual expression through as a constant.
file(WRITE "${work}/compiler/evaluator.e" [=[func evaluateBoundIR(input: IRNode) -> IRNode {
    return input;
}
]=])
file(WRITE "${work}/client/eval_bad.e" [=[import compiler.evaluator; func main() -> Int { return eval(40 + 2); }
]=])
elite(1 --check client/eval_bad.e)
if(NOT log MATCHES "Expected an eval constant of the original type")
    message(FATAL_ERROR "Expected rejection of residual eval result: ${log}")
endif()
file(WRITE "${work}/client/eval_bad_record.e" [=[import compiler.evaluator;
struct Box { let values: [Int; 2]; }
func make() -> Box { return eval(Box([1, 40 + 2])); }
]=])
elite(1 --check client/eval_bad_record.e)
if(NOT log MATCHES "Expected an eval constant of the original type")
    message(FATAL_ERROR "Expected rejection of a residual nested expression: ${log}")
endif()
file(REMOVE "${work}/compiler/evaluator.e")
configure_file("${root}/examples/compiler/fold.e" "${work}/client/fold.e" COPYONLY)
elite(0 --emit-ir client/fold.e)
if(NOT log MATCHES "IntegerConstant : Int32 42" OR log MATCHES "::@foldIRInt#")
    message(FATAL_ERROR "Expected a folded Int from packaged compiler.ir: ${log}")
endif()
configure_file("${root}/test/fixtures/Power.e" "${work}/Power.e" COPYONLY)
configure_file("${root}/examples/compiler/fold_match.e" "${work}/client/fold_match.e" COPYONLY)
file(WRITE "${work}/client/fold_once.e" [=[import compiler.ir;
func f() -> Int {
    let i = 1;
    let x = match i++ { 0 => 0, 1 => 40, _ => 1 };
    return x + i;
}
func invoke() -> Int { return f(); }
func main() -> Int {
    let fn = irFunction(irOf(invoke));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
]=])
file(WRITE "${work}/client/fold_jump.e" [=[import compiler.ir;
func f() -> Int {
    let sum = 0;
    for (let i = 0; i < 4; i++) {
        defer sum = sum * 2;
        {
            defer sum = sum + 1;
            match i {
                0 => { continue; },
                1 => { break; },
                _ => { sum = 100; }
            }
        }
    }
    return sum * 7;
}
func invoke() -> Int { return f(); }
func main() -> Int {
    let fn = irFunction(irOf(invoke));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
]=])
set(cleanup_case [=[import compiler.ir;
func check(x: Int) -> Void {
    if (x > 0) { return; }
    let bad = 1 / x;
}
func work(x: Int) -> Int {
    let n = 0;
    defer check(n);
    let b = if (x == 0) { defer n = 2; n + 40 } else { 1 / x };
    return b + n;
}
func invoke() -> Int { return work(0); }
func main() -> Int {
    let fn = irFunction(irOf(invoke));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
]=])
file(WRITE "${work}/client/fold_void.e" "${cleanup_case}")
foreach(case match once jump void)
    elite(0 --emit-ir client/fold_${case}.e)
    if(NOT log MATCHES "IntegerConstant : Int32 42")
        message(FATAL_ERROR "Expected folded control flow in ${case}: ${log}")
    endif()
endforeach()
# Computing the result must not skip a failing deferred call on the return edge.
string(REPLACE "defer check(n);" "defer check(0);" bad_cleanup "${cleanup_case}")
file(WRITE "${work}/client/fold_bad_cleanup.e" "${bad_cleanup}")
elite(1 --check client/fold_bad_cleanup.e)
if(NOT log MATCHES "division by zero")
    message(FATAL_ERROR "Expected a deferred call diagnostic: ${log}")
endif()
configure_file("${root}/examples/compiler/fold_aggregate.e" "${work}/client/fold_aggregate.e" COPYONLY)
# A sibling write on the RHS must survive, and the target index must run exactly once.
file(WRITE "${work}/client/fold_path.e" [=[import compiler.ir;
struct Cell { let n: Int; }
func make(x: Int) -> Cell { return Cell(x); }
func calc() -> Int {
    let a = [make(3), make(4)];
    let i = 0;
    a[i++].n = (a[1].n = 17) + 4;
    let old = a[0].n++;
    if (i != 1 || old != 21) { return 0; }
    return a[0].n + a[1].n + make(1).n + len(a);
}
func invoke() -> Int { return calc(); }
func main() -> Int {
    let fn = irFunction(irOf(invoke));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
]=])
set(matrix_case [=[import compiler.ir;
func make(x: Int) -> [Int; 2, 2] {
    let a: [Int; 2, 2] = [[1,2],[3,4]];
    a[1,0] = x;
    return a;
}
func invoke() -> [Int; 2, 2] { return make(40); }
func main() -> Int {
    let fn = irFunction(irOf(invoke));
    let arr = foldIRValue(irReturnValue(irBody(fn)[0]));
    return eval(arr.element(2).value + arr.element(1).value);
}
]=])
file(WRITE "${work}/client/fold_matrix.e" "${matrix_case}")
configure_file("${root}/examples/compiler/fold_partial.e" "${work}/client/fold_partial.e" COPYONLY)
# Replay the declaration to simulate loop re-entry. Only slot 1 is initialized this time.
file(WRITE "${work}/client/fold_missing.e" [=[import compiler.ir;
func sample() -> Int {
    let a: [Int; 2];
    a[0] = 1;
    a[1] = 2;
    return a[0];
}
func main() -> Int {
    let body = irBody(irFunction(irOf(sample)));
    let env = body.newFrame;
    let decl = execIRStmt(body[0], env);
    let first = execIRStmt(body[1], env);
    let reset = execIRStmt(body[0], env);
    let second = execIRStmt(body[2], env);
    return evalIRValue(irReturnValue(body[3]), env).value;
}
]=])
elite(1 --check client/fold_missing.e)
if(NOT log MATCHES "Uninitialized IR read")
    message(FATAL_ERROR "Expected a fresh partial array after redeclaration: ${log}")
endif()
foreach(case aggregate partial path matrix)
    elite(0 --emit-ir client/fold_${case}.e)
    if(NOT log MATCHES "IntegerConstant : Int32 42" OR log MATCHES "::@foldIRValue#")
        message(FATAL_ERROR "Expected folded aggregate result for ${case}: ${log}")
    endif()
endforeach()
# Evaluate coordinates once in source order and use the second extent as stride.
file(WRITE "${work}/client/eval_grid.e" [=[import library.compiler.evaluator;
func compute() -> Int {
    let a: [Int; 2, 3] = [[1,2,3],[4,5,6]];
    let i = 1;
    a[i++,i++] += 6;
    return a[5] + i * 10;
}
func main() -> Int { return eval(compute()); }
]=])
elite(0 --emit-ir client/eval_grid.e)
if(NOT log MATCHES "IntegerConstant : Int32 42")
    message(FATAL_ERROR "Expected a single update at offset 5: ${log}")
endif()
# An invalid first coordinate must prevent evaluation of 1 / zero.
file(WRITE "${work}/client/eval_order.e" [=[import library.compiler.evaluator;
func bad(i: Int, zero: Int) -> Int {
    let a: [Int; 2, 3] = [[1,2,3],[4,5,6]];
    return a[i,1 / zero];
}
func main() -> Int { return eval(bad(2, 0)); }
]=])
file(WRITE "${work}/client/eval_wide_index.e" [=[import library.compiler.evaluator;
func get(i: UInt64) -> Int {
    let a = [10,20];
    return a[i];
}
func main() -> Int { return eval(get(UInt64(18446744073709551615))); }
]=])
foreach(case order wide_index)
    elite(1 --check client/eval_${case}.e)
    if(NOT log MATCHES "ir.elp" OR NOT log MATCHES "array index out of bounds" OR log MATCHES "division by zero")
        message(FATAL_ERROR "Expected Elite array bounds error for ${case}: ${log}")
    endif()
endforeach()
# [0,2] would flatten to an in-range offset but violates the second dimension.
string(REPLACE "a[1,0] = x;" "let i = 2; a[0,i] = x;" bad_matrix "${matrix_case}")
file(WRITE "${work}/client/fold_bad_matrix.e" "${bad_matrix}")
elite(1 --check client/fold_bad_matrix.e)
if(NOT log MATCHES "array index out of bounds")
    message(FATAL_ERROR "Expected dimension bounds check: ${log}")
endif()
configure_file("${root}/examples/compiler/fold_scalar.e" "${work}/client/fold_numeric.e" COPYONLY)
elite(0 --emit-ir client/fold_numeric.e)
if(NOT log MATCHES "FloatConstant : Float64 42")
    message(FATAL_ERROR "Expected a Float64 result from String and UInt16 operands: ${log}")
endif()
file(WRITE "${work}/client/fold_widths.e" [=[import compiler.ir;
import Power;
func bump(x: UInt64) -> UInt64 {
    let i = x;
    i++;
    return i;
}
func narrow(x: Int16) -> Int16 { return x + Int16(1); }
func round(x: Float32) -> Float32 { return (x + Float32(1)) - x; }
func calculate() -> Int {
    if (bump(UInt64(18446744073709551615)) != UInt64(0)) { return 1; }
    let counter = UInt8(0);
    let previous = counter--;
    if (previous != UInt8(0) || counter != UInt8(255)) { return 4; }
    if (narrow(Int16(32767)) >= Int16(0)) { return 2; }
    if (round(Float32(16777216)) != Float32(0)) { return 3; }
    return Int(UInt8(3) ** UInt8(6)) - 175;
}
func invoke() -> Int { return calculate(); }
func main() -> Int {
    let fn = irFunction(irOf(invoke));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
]=])
elite(0 --emit-ir client/fold_widths.e)
if(NOT log MATCHES "IntegerConstant : Int32 42")
    message(FATAL_ERROR "Expected width-preserving integer and Float32 arithmetic: ${log}")
endif()
set(string_case [=[import compiler.ir;
func extract(s: String) -> String {
    let t: String;
    t = s[UInt16(1):];
    if (len(t) == 3 && t[UInt16(0)] == Byte(97)) { return t[:2] + "!"; }
    return "wrong";
}
func compute() -> String { return extract("zabc"); }
func main() -> String {
    let fn = irFunction(irOf(compute));
    return foldIRScalar(irReturnValue(irBody(fn)[0])).value;
}
]=])
file(WRITE "${work}/client/fold_string.e" "${string_case}")
elite(0 --emit-ir client/fold_string.e)
if(NOT log MATCHES "StringConstant : String \"ab!\"")
    message(FATAL_ERROR "Expected a folded String slice: ${log}")
endif()
string(REPLACE "UInt16(0)" "UInt16(3)" bad_index "${string_case}")
file(WRITE "${work}/client/fold_bad_index.e" "${bad_index}")
elite(1 --check client/fold_bad_index.e)
if(NOT log MATCHES "String index out of bounds")
    message(FATAL_ERROR "Expected a String bounds diagnostic: ${log}")
endif()
file(WRITE "${work}/client/fold_range.e" [=[import compiler.ir;
func narrow(x: Float64) -> UInt8 { return UInt8(x); }
func invoke() -> UInt8 { return narrow(300.0); }
func main() -> UInt8 {
    let fn = irFunction(irOf(invoke));
    return foldIRScalar(irReturnValue(irBody(fn)[0])).value;
}
]=])
elite(1 --check client/fold_range.e)
if(NOT log MATCHES "numeric conversion out of range")
    message(FATAL_ERROR "Expected a numeric conversion diagnostic: ${log}")
endif()
file(WRITE "${work}/client/fold_power.e" [=[import compiler.ir;
import Power;
func power() -> Int { return 3 ** 20; }
func main() -> Int {
    let fn = irFunction(irOf(power));
    let folded = foldIRInt(irReturnValue(irBody(fn)[0]));
    return folded.value;
}
]=])
elite(0 --emit-ir client/fold_power.e)
if(NOT log MATCHES "IntegerConstant : Int32 -808182895")
    message(FATAL_ERROR "Expected wrapped Int power from compiler.ir: ${log}")
endif()
configure_file("${root}/examples/compiler/fold_call.e" "${work}/client/fold_call.e" COPYONLY)
elite(0 --emit-ir client/fold_call.e)
if(NOT log MATCHES "IntegerConstant : Int32 42" OR log MATCHES "::@foldIRCallInt#")
    message(FATAL_ERROR "Expected folded call without evaluating the unused division: ${log}")
endif()
file(WRITE "${work}/client/fold_branch.e" [=[import compiler.ir;
func choose(x: Int, y: Int) -> Int {
    let delta = x - y;
    if (delta == 0) { return 1 / delta; }
    if (delta < 0) { return 0; } else { return delta + delta; }
}
func invoke() -> Int { return choose(25, 4); }
func main() -> Int {
    let call = irCall(irReturnValue(irBody(irFunction(irOf(invoke)))[0]));
    return foldIRCallInt(irFunction(irOf(choose)), call).value;
}
]=])
elite(0 --emit-ir client/fold_branch.e)
if(NOT log MATCHES "IntegerConstant : Int32 42")
    message(FATAL_ERROR "Expected fallthrough and else in a folded call: ${log}")
endif()
file(WRITE "${work}/client/fold_wrong.e" [=[import compiler.ir;
func f(x: Int) -> Int { return x; }
func g(x: Int) -> Int { return x + 1; }
func invoke() -> Int { return f(41); }
func main() -> Int {
    let call = irCall(irReturnValue(irBody(irFunction(irOf(invoke)))[0]));
    return foldIRCallInt(irFunction(irOf(g)), call).value;
}
]=])
elite(1 --check client/fold_wrong.e)
if(NOT log MATCHES "IR call target does not match function")
    message(FATAL_ERROR "Expected rejection of a different function with the same signature: ${log}")
endif()
file(WRITE "${work}/client/fold_write.e" [=[import compiler.ir;
func update(x: Int) -> Int { let y = x; y = y + 1; return y; }
func invoke() -> Int { return update(41); }
func main() -> Int {
    let call = irCall(irReturnValue(irBody(irFunction(irOf(invoke)))[0]));
    return foldIRCallInt(irFunction(irOf(update)), call).value;
}
]=])
elite(0 --emit-ir client/fold_write.e)
if(NOT log MATCHES "IntegerConstant : Int32 42")
    message(FATAL_ERROR "Expected folded write result: ${log}")
endif()
file(WRITE "${work}/client/fold_nested.e" [=[import compiler.ir;
func value() -> Int { return 21; }
func twice() -> Int { return 2 * value(); }
func main() -> Int {
    let fn = irFunction(irOf(twice));
    let folded = foldIRInt(irReturnValue(irBody(fn)[0]));
    return folded.value;
}
]=])
elite(0 --emit-ir client/fold_nested.e)
if(NOT log MATCHES "IntegerConstant : Int32 42")
    message(FATAL_ERROR "Expected folded nested result: ${log}")
endif()
configure_file("${root}/test/fixtures/ir_scalars.e" "${work}/client/ir_scalars.e" COPYONLY)
elite(0 --emit-ir client/ir_scalars.e)
if(NOT log MATCHES "IntegerConstant : Int32 42" OR log MATCHES "IRFrame|::@evalIRScalar#")
    message(FATAL_ERROR "Expected Bool call and value-producing postfix to fold to 42: ${log}")
endif()
if(jit)
    elite(42 --run client/ir_scalars.e)
endif()
configure_file("${root}/examples/compiler/fold_loop.e" "${work}/client/fold_loop.e" COPYONLY)
elite(0 --emit-ir client/fold_loop.e)
if(NOT log MATCHES "IntegerConstant : Int32 42" OR log MATCHES "IRFrame|::@execIRStmt#")
    message(FATAL_ERROR "Expected folded loops and nested calls: ${log}")
endif()
# Distinct IR nodes for the same parameter share one slot. Identically named
# parameters from different functions must never alias, even in a shared frame.
file(WRITE "${work}/client/frame_slots.e" [=[import library.compiler.ir;
func first(x: Int) -> Int { return x; }
func second(x: Int) -> Int { return x; }
func main() -> Int {
    let a = irOf(first);
    let b = irOf(second);
    let frame = a.newFrame;
    let one = bindIRSlot(frame, a.parameterRef(0), irConstant(10));
    let two = bindIRSlot(frame, b.parameterRef(0), irConstant(22));
    let update = bindIRSlot(frame, a.parameterRef(0), irConstant(20));
    let left = evalIRInt(irReturnValue(irBody(irFunction(a))[0]), frame);
    let right = evalIRInt(irReturnValue(irBody(irFunction(b))[0]), frame);
    return eval(left.value + right.value);
}
]=])
elite(0 --emit-ir client/frame_slots.e)
if(NOT log MATCHES "IntegerConstant : Int32 42")
    message(FATAL_ERROR "Unexpected frame slots result: ${log}")
endif()
file(WRITE "${work}/client/frame_run.e" [=[import library.compiler.evaluator;
func combine(x: Int, y: Int) -> Int {
    let result = x;
    for (let i = 0; i < 3; i++) {
        let x = i + y;
        result += x;
    }
    return result + x;
}
func test() -> Int {
    let n = 7;
    let r = combine(n++, n++);
    return r + n - 8;
}
func main() -> Int { return eval(test()); }
]=])
elite(0 --emit-ir client/frame_run.e)
if(NOT log MATCHES "IntegerConstant : Int32 42")
    message(FATAL_ERROR "Unexpected frame run result: ${log}")
endif()
file(WRITE "${work}/client/frame_type.e" [=[import library.compiler.ir;
func first(x: Int) -> Int { return x; }
func main() -> Int {
    let a = irOf(first);
    let frame = a.newFrame;
    let bad = bindIRSlot(frame, a.parameterRef(0), irConstant(true));
    return 0;
}
]=])
elite(1 --check client/frame_type.e)
if(NOT log MATCHES "Expected a value matching the IR variable type")
    message(FATAL_ERROR "Expected frame type diagnostic: ${log}")
endif()
file(WRITE "${work}/client/frame_unbound.e" [=[import library.compiler.ir;
func first(x: Int) -> Int { return x; }
func main() -> Int {
    let a = irOf(first);
    let frame = a.newFrame;
    let bad = evalIRInt(irReturnValue(irBody(irFunction(a))[0]), frame);
    return 0;
}
]=])
elite(1 --check client/frame_unbound.e)
if(NOT log MATCHES "Unbound IR variable: x")
    message(FATAL_ERROR "Expected frame unbound diagnostic: ${log}")
endif()
file(WRITE "${work}/client/fold_recursive.e" [=[import compiler.ir;
func rec(n: Int) -> Int {
    let saved: Int; saved = n;
    if (n == 0) { return 0; }
    let child = rec(n - 1);
    return child + saved + n;
}
func compute() -> Int { return rec(6); }
func main() -> Int {
    let fn = irFunction(irOf(compute));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
]=])
file(WRITE "${work}/client/fold_control.e" [=[import compiler.ir;
func run(n: Int) -> Int {
    let x = 0;
    do { x++; } until(x == 3);
    do { x++; } while(x < 5);
    while(true) {
        x++;
        if (x == n) { break; }
    }
    for (let i = 0; i < 3; i++) {
        if (i == 1 && x == 7) { return x * 6; }
    }
    return 0;
}
func compute() -> Int { return run(7); }
func main() -> Int {
    let fn = irFunction(irOf(compute));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
]=])
file(WRITE "${work}/client/fold_shadow.e" [=[import compiler.ir;
func run(n: Int) -> Int {
    let total = 0;
    let x = 13;
    for (let i = 0; i < n; i++) {
        let x = i + 1;
        for (let j = 0; j < x; j++) {
            if (j == 2) { break; }
            total += x;
        }
    }
    if (false && 1 / 0 == 1) { return 0; }
    return total + x;
}
func compute() -> Int { return run(5); }
func main() -> Int {
    let fn = irFunction(irOf(compute));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
]=])
# The discarded call must consume i++ once. Then old is 3, assigned and i are 5.
file(WRITE "${work}/client/fold_scalar.e" [=[import compiler.ir;
func positive(x: Int) -> Bool { return x > 0; }
func accept(enabled: Bool, x: Int) -> Bool {
    let valid = false;
    valid = positive(x);
    return enabled == valid;
}
func helper(x: Int) -> Int { return 12 / x; }
func run() -> Int {
    let i = 2;
    helper(i++);
    let old = i++;
    let assigned = (i = i + 1);
    let flag: Bool;
    flag = true;
    if (accept(flag, assigned) && (false || positive(old))) {
        return old * 10 + assigned + i + 2;
    }
    return 0;
}
func compute() -> Int { return run(); }
func main() -> Int {
    let fn = irFunction(irOf(compute));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
]=])
# Compare host eval with the packaged Elite evaluator on the same function.
# Neither the source expression nor its callees contain the expected literal.
file(WRITE "${work}/client/fold_parity.e" [=[import compiler.ir;
func check(x: Int) -> Bool { return x > 0; }
func parity(on: Bool, n: Int) -> Bool {
    let own = !on;
    if (n == 0) { return own; }
    let child = parity(own, n - 1);
    return own != child;
}
func pair(a: Int, b: Int) -> Int { return a * 10 + b; }
func run() -> Int {
    let i = 3;
    let j = 0;
    pair(0, i++);
    // Left-to-right arguments must pass the old 4 and assigned 2.
    let value = pair(i--, (j = (i = i - 1)));
    let gate = true;
    // Both skipped operands would change the final check.
    if (gate || check(i++)) {
        if (!gate && check(j++)) { return 1; }
    }
    for (let k = 0; k < 3; k++) {
        if (k == 1) { continue; }
        i++;
    }
    if (!parity(false, 2) && gate && i == 4 && j == 2) { return value; }
    return 0;
}
func compute() -> Int { return run(); }
func host() -> Int { return eval(compute()); }
func main() -> Int {
    let fn = irFunction(irOf(compute));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
]=])
elite(0 --emit-ir client/fold_parity.e)
foreach(entry host main)
    if(NOT log MATCHES "ReturnStmt [^\r\n]*::@${entry}#[0-9]+ (%[0-9]+) ")
        message(FATAL_ERROR "Missing ${entry} return: ${log}")
    endif()
    set(value "${CMAKE_MATCH_1}")
    if(NOT log MATCHES "${value} = IntegerConstant : Int32 42( |\n)")
        message(FATAL_ERROR "${entry} did not fold to 42: ${log}")
    endif()
endforeach()
file(WRITE "${work}/client/fold_discard.e" [=[import compiler.ir;
func divide(x: Int) -> Int { return 1 / x; }
func run() -> Int { divide(0); return 1; }
func invoke() -> Int { return run(); }
func main() -> Int {
    let fn = irFunction(irOf(invoke));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
]=])
elite(1 --check client/fold_discard.e)
if(NOT log MATCHES "division by zero")
    message(FATAL_ERROR "Discarded call was not evaluated: ${log}")
endif()
foreach(case recursive control shadow scalar)
    elite(0 --emit-ir client/fold_${case}.e)
    if(NOT log MATCHES "IntegerConstant : Int32 42")
        message(FATAL_ERROR "Expected folded ${case} result: ${log}")
    endif()
endforeach()
file(WRITE "${work}/client/fold_limit.e" [=[import compiler.ir;
func spin() -> Int { while (true) {} return 0; }
func invoke() -> Int { return spin(); }
func main() -> Int {
    let fn = irFunction(irOf(invoke));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
]=])
elite(1 --check client/fold_limit.e)
if(NOT log MATCHES "step limit exceeded|IR inspection limit exceeded|Compile-time evaluation limit")
    message(FATAL_ERROR "Expected a bounded IR evaluation: ${log}")
endif()
foreach(example materialize fields multiply compose build_loop make_sum staged_control reuse staged_record staged_array dynamic_index staged_closure inline_return builder_void inline_cleanup)
    configure_file("${root}/examples/compiler/${example}.e" "${work}/client/${example}.e" COPYONLY)
    elite(0 --emit-ir client/${example}.e)
    if(jit)
        elite(42 --run client/${example}.e)
    endif()
endforeach()
function(reject_builder body reason)
    file(WRITE "${work}/client/invalid_builder.e" "func main() -> Int { ${body} return 0; }")
    elite(1 --check client/invalid_builder.e)
    if(NOT log MATCHES "${reason}")
        message(FATAL_ERROR "Unexpected builder diagnostic: ${log}")
    endif()
endfunction()
reject_builder("let a=irNewFunction(Int); let b=irNewFunction(Int); let x=a.parameter(Int); b.ret(x);" "binding outside its scope")
reject_builder("let a=irNewFunction(Int); a.ret(a.constant(true));" "Return type mismatch")
reject_builder("let a=irNewFunction(Int); let x=a.build();" "requires a return")
reject_builder("let a=irNewFunction(Int); a.ret(a.constant(1)); let x=a.parameter(Int);" "already completed")
reject_builder("let a=irNewFunction(Int); a.end();" "No open FunctionBuilder region")
file(WRITE "${work}/producer/staged.e" "@runtime func inc(x: Int) -> Int { return x + 1; }")
elite(0 --lib producer/staged.e -o staged.elp)
file(WRITE "${work}/client/stage.e" "import staged; func main() -> Int { return eval(inc(41)); }")
elite(1 --check client/stage.e)
if(NOT log MATCHES "Cannot execute @runtime")
    message(FATAL_ERROR "Lost runtime stage across package boundary: ${log}")
endif()
configure_file("${root}/examples/compiler/typed.e" "${work}/client/typed_ir.e" COPYONLY)
elite(0 --emit-ir client/typed_ir.e)
if(log MATCHES "IRFunctionInfo|IRCallInfo|::@replaceIR#")
    message(FATAL_ERROR "IR reflection leaked into runtime code")
endif()
file(WRITE "${work}/producer/typedOps.e" [=[
func increment(n: Int) -> Int { return n + 1; }
func compute() -> Int { return increment(40); }
]=])
elite(0 --lib producer/typedOps.e -o typedOps.elp)
file(WRITE "${work}/client/copy_import.e" [=[import typedOps;
func main() -> Int {
    let copy = functionOf(irOf(typedOps.compute));
    return copy() + 1;
}
]=])
elite(0 --emit-ir client/copy_import.e)
if(jit)
    elite(42 --run client/copy_import.e)
endif()
file(WRITE "${work}/client/fold_import.e" [=[import compiler.ir;
import typedOps;
func invoke() -> Int { return typedOps.increment(typedOps.compute()); }
func main() -> Int {
    let fn = irFunction(irOf(invoke));
    return foldIRInt(irReturnValue(irBody(fn)[0])).value;
}
]=])
elite(0 --emit-ir client/fold_import.e)
if(NOT log MATCHES "IntegerConstant : Int32 42")
    message(FATAL_ERROR "Expected nested calls through ELP bindings: ${log}")
endif()
file(WRITE "${work}/producer/otherOps.e" "func increment(n: Int) -> Int { return n + 1; }")
elite(0 --lib producer/otherOps.e -o otherOps.elp)
file(WRITE "${work}/client/closure.e" [=[import compiler.ir;
import typedOps;
import otherOps;
func root() -> Int {
    return typedOps.increment(typedOps.compute()) + otherOps.increment(0);
}
func inspected(n: IRNode) -> IRNode {
    let functions = n.directCallClosure;
    if (functions.length != 4 || !functions[0].sameBinding(n) ||
        !functions[1].sameBinding(irOf(typedOps.increment)) ||
        !functions[2].sameBinding(irOf(typedOps.compute)) ||
        !functions[3].sameBinding(irOf(otherOps.increment))) {
        return syntaxError("Unexpected direct call closure");
    }
    let body = irBody(irFunction(functions[2]));
    let nested = irReturnValue(irStatement(body, 0));
    if (!nested.callee.sameBinding(functions[1])) { return syntaxError("Lost call resolver"); }
    return foldIRInt(nested);
}
func main() -> Int { return inspected(irOf(root)).value; }
]=])
elite(0 --emit-ir client/closure.e)
if(NOT log MATCHES "IntegerConstant : Int32 41")
    message(FATAL_ERROR "Expected a folded nested ELP dependency: ${log}")
endif()
file(WRITE "${work}/client/closure_copy.e" [=[import compiler.ir;
func loop(n: Int) -> Int {
    if (n < 1) { return 5; }
    return loop(n - 1);
}
func rewritten(n: IRNode) -> IRNode {
    let fn = irFunction(n);
    let branch = irStatement(irBody(fn), 0);
    let old = irReturnValue(irStatement(branch.thenBranch, 0));
    let copy = replaceIR(fn, old, irConstant(42));
    let functions = copy.node.directCallClosure;
    if (functions.length != 1) { return syntaxError("Duplicate recursive root"); }
    let first = irStatement(functions[0].body, 0);
    return irReturnValue(irStatement(first.thenBranch, 0));
}
func main() -> Int { return rewritten(irOf(loop)).value; }
]=])
elite(0 --emit-ir client/closure_copy.e)
if(NOT log MATCHES "IntegerConstant : Int32 42")
    message(FATAL_ERROR "Expected the rewritten recursive entry: ${log}")
endif()
file(WRITE "${work}/client/no_body.e" [=[
func external(x: Int) -> Int;
func caller() -> Int { return external(1); }
func main() -> Int {
    let functions = irOf(caller).directCallClosure;
    return functions.length;
}
]=])
elite(1 --check client/no_body.e)
if(NOT log MATCHES "Missing body in direct call closure: external")
    message(FATAL_ERROR "Expected an unresolved body diagnostic: ${log}")
endif()
file(WRITE "${work}/client/bound.e" [=[import compiler.ir;
import typedOps;
import otherOps;
func main() -> Int {
    let body = irBody(irFunction(irOf(typedOps.compute)));
    let call = irCall(irReturnValue(body[0]));
    if (call.node.sameBinding(irOf(typedOps.increment)) &&
        !call.node.sameBinding(irOf(otherOps.increment)) &&
        irFunction(irOf(local)).hasBody &&
        describeIR(body).kind == "BlockStmt") { return 42; }
    return 0;
}
func local(x: Int) -> Int { return x + 1; }
]=])
elite(0 --check client/bound.e)
if(jit)
    elite(42 --run client/typed_ir.e)
    elite(42 --run client/bound.e)
endif()
file(WRITE "${work}/client/call_ir.e" [=[import compiler.ir;
func apply(f: Fn(Int, Int)) -> Int { return f(40); }
func identity(T: Type, x: T) -> T { return x; }
func compute() -> Int { return identity(Int, 42); }
func checkedArgument(fn: IRNode, kind: String, expected: Int) -> IRNode {
    let body = irBody(irFunction(fn));
    let call = irCall(irReturnValue(body[0]));
    let arg = irArgument(call, 0);
    if (call.node.kind != kind || call.argumentCount != 1 ||
        !sameType(call.result, Int) || arg.value != expected) {
        return syntaxError("Unexpected reflected call");
    }
    if (kind == "IndirectCallExpr" && (call.node.hasBinding || call.target != "")) {
        return syntaxError("Unexpected indirect binding");
    }
    if (kind == "GenericCallExpr" && !call.node.sameBinding(irOf(identity))) {
        return syntaxError("Missing generic binding");
    }
    return arg;
}
func main() -> Int {
    let indirect = checkedArgument(irOf(apply), "IndirectCallExpr", 40);
    let generic = checkedArgument(irOf(compute), "GenericCallExpr", 42);
    return generic.value;
}
]=])
elite(0 --check client/call_ir.e)
foreach(index -1 1)
    file(WRITE "${work}/client/bad_argument.e" "import compiler.ir;
func apply(f: Fn(Int, Int)) -> Int { return f(40); }
func main() -> Int {
    let body = irBody(irFunction(irOf(apply)));
    let arg = irArgument(irCall(irReturnValue(body[0])), ${index});
    return 0;
}")
    elite(1 --check client/bad_argument.e)
    if(NOT log MATCHES "IR argument index out of bounds")
        message(FATAL_ERROR "Expected argument bounds rejection: ${log}")
    endif()
endforeach()
configure_file("${CMAKE_CURRENT_LIST_DIR}/fixtures/ir_flow.e" "${work}/client/ir_flow.e" COPYONLY)
elite(0 --check client/ir_flow.e)
if(jit)
    elite(42 --run client/ir_flow.e)
endif()

function(reject_ir_access access diagnostic)
    file(WRITE "${work}/client/bad_access.e" "import compiler.ir;
func choose(n: Int) -> Int {
    if (n < 0) { return 0; }
    return match n { 1 => 40, _ => 42 };
}
func main() -> Int {
    let body = irBody(irFunction(irOf(choose)));
    let expr = irReturnValue(body.statement(1));
    let bad = ${access};
    return 0;
}")
    elite(1 --check client/bad_access.e)
    if(NOT log MATCHES "${diagnostic}")
        message(FATAL_ERROR "Expected ${diagnostic} for ${access}: ${log}")
    endif()
endfunction()
reject_ir_access("body.statement(-1)" "IR statement index out of bounds")
reject_ir_access("body.statement(0).elseBranch" "Unavailable IR property elseBranch on IfStmt")
reject_ir_access("expr.caseBody(2)" "IR case index out of bounds")
reject_ir_access("expr.casePattern(1)" "Default IR case has no pattern")
reject_ir_access("expr.element(0)" "Unavailable IR method element on MatchExpr")
reject_ir_access("irExpression(body)" "Expected an IR expression")
file(WRITE "${work}/client/bad_ir.e" [=[import compiler.ir;
func f() -> Int { return 7; }
func main() -> Int {
    let fn = irFunction(irOf(f));
    let body = irBody(fn);
    let bad = replaceIR(fn, irReturnValue(body[0]), irConstant(true));
    return 0;
}
]=])
elite(1 --check client/bad_ir.e)
if(NOT log MATCHES "rewrite changes expression type or category")
    message(FATAL_ERROR "Expected typed replacement rejection: ${log}")
endif()
file(WRITE "${work}/client/cycle_ir.e" "func main() -> Int { let n = irOf(main); return 0; }")
elite(1 --check client/cycle_ir.e)
if(NOT log MATCHES "Cyclic IR inspection")
    message(FATAL_ERROR "Expected cyclic inspection rejection: ${log}")
endif()
file(WRITE "${work}/client/foreign_ir.e" [=[
func f() -> Int { return 7; }
func g() -> Int { return 9; }
func main() -> Int {
    let fn = irOf(f);
    let other = irOf(g);
    let bad = fn.replacing(other[0][0][0], irConstant(42));
    return 0;
}
]=])
elite(1 --check client/foreign_ir.e)
if(NOT log MATCHES "IR expression does not belong to this function")
    message(FATAL_ERROR "Expected foreign expression rejection: ${log}")
endif()
if(native)
    elite(0 --build client/typed_ir.e -o typed_consumer)
    execute_process(COMMAND "${work}/typed_consumer" RESULT_VARIABLE status)
    if(NOT status EQUAL 42)
        message(FATAL_ERROR "Typed IR executable returned ${status}")
    endif()
endif()

# A record produced inside the package and the same application in the
# consumer must use one nominal type even with different constant expressions.
file(WRITE "${work}/producer/buffers.e" [=[
struct Buffer(T: Type, n: Int) { let data: [T; n]; }
func read(x: Buffer(Int, 2)) -> Int { return x.data[1]; }
]=])
elite(0 --lib producer/buffers.e -o buffers.elp)
file(WRITE "${work}/client/buffer_user.e" [=[
import buffers;
func main() -> Int {
    let b = buffers.Buffer(Int, 1+1)([0,42]);
    return buffers.read(b);
}
]=])
elite(0 --check client/buffer_user.e)
if(jit)
    elite(42 --run client/buffer_user.e)
endif()

# A function passed to a residual template must retain its package identity.
file(WRITE "${work}/providers/operations.e" "func twice(n: Int) -> Int { return n + n; }")
file(WRITE "${work}/providers/transform.e" [=[
template Apply(f: Fn(Int, Int)) {
    func Self(n: Int) -> Int { return f(n); }
}
]=])
elite(0 --lib providers/operations.e -o operations.elp)
elite(0 --lib providers/transform.e -o transform.elp)
file(WRITE "${work}/client/qualified.e" [=[
import operations;
import transform;
func twice(n: Int) -> Int { return 0; }
specialize Double = Apply(operations.twice);
func main() -> Int { return Double(21); }
]=])
elite(42 --run client/qualified.e)

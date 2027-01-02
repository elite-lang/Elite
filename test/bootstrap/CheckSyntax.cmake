cmake_minimum_required(VERSION 3.20)
set(grammar "${CMAKE_CURRENT_LIST_DIR}/../../src/Parser/Elite.e")
set(work "${CMAKE_CURRENT_BINARY_DIR}/bootstrap syntax")
file(MAKE_DIRECTORY "${work}")

function(check name source)
    set(path "${work}/${name}.e")
    file(WRITE "${path}" "${source}")
    execute_process(COMMAND "${ELITE}" --run "${path}" RESULT_VARIABLE reference)
    execute_process(COMMAND "${DRIVER}" --emit-llvm "${grammar}" "${path}"
        OUTPUT_FILE "${path}.ll" COMMAND_ERROR_IS_FATAL ANY)
    execute_process(COMMAND "${JIT}" "${path}.ll" RESULT_VARIABLE actual TIMEOUT 5)
    if(NOT reference STREQUAL "42" OR NOT actual STREQUAL "42")
        message(FATAL_ERROR "${name}: expected 42, Stage 0 ${reference}, bootstrap ${actual}")
    endif()
endfunction()

function(reject body reason)
    set(path "${work}/invalid.e")
    file(WRITE "${path}" "func main() -> Int { ${body} }")
    execute_process(COMMAND "${DRIVER}" --check "${grammar}" "${path}"
        RESULT_VARIABLE status ERROR_VARIABLE error)
    if(NOT status STREQUAL "1" OR NOT error MATCHES "invalid.e:1:[0-9]+: .*${reason}")
        message(FATAL_ERROR "${body}: expected ${reason}, got ${status} ${error}")
    endif()
endfunction()

reject([=[let a = quote { missing }; return $(a[0]);]=] "index out of bounds")
reject([=[let a: [Syntax; 2] = [quote { 1 }]; return 0;]=] "initializer type")
reject([=[let a = quote { 1 + 2 }; let b = a.withoutChild("left"); return 0;]=] "wrong cardinality")
reject([=[let a = quote { x }; return a.fieldSize("unknown");]=] "unknown syntax field")
reject([=[return $(42);]=] "splice expects Syntax")

reject([=[let a = quote { x }; let b = a.instantiate("z", quote { y }); return 0;]=] "unused syntax placeholder")
reject([=[let a = quote { x }; let b = a.instantiate("x", quote { y }, "x", quote { z }); return 0;]=] "duplicate syntax placeholder")
reject([=[let a = quote { let x: Int; let x: Bool; }; return $(a.symbol("Elite.VarDecl", "x"));]=] "ambiguous syntax symbol")
reject([=[let a: [Syntax; 1] = [quote { 42 }]; return $(a[1]);]=] "index out of bounds")

reject([=[let s = quote { 0 }; s = quote { 42 }; return $(s);]=] "Not writable")
check(loop [=[
func add(s: Syntax) -> Syntax {
    let result = s;
    for (let i = 0; i < 5; i++) {
        if (i == 1) { continue; }
        if (i == 3) { break; }
        result = quote { $(result) + 1 };
    }
    return result;
}
func main() -> Int { return @add(40); }
]=])

check(discarded [=[
func main() -> Int {
    let tree = quote { 40 + missing() };
    return $(tree[0]) + tree.childCount;
}
]=])

check(generator [=[
func count(s: Syntax) -> Int { return s.childCount; }
func main() -> Int { return 40 + count(quote { bad * missing }); }
]=])

check(length [=[
func main() -> Int {
    let a: [Syntax; 2] = [quote { 40 }, quote { 2 }];
    return $(a[0]) + a.length;
}
]=])

check(snapshot [=[
func edit(a: [Syntax; 2]) -> Syntax {
    let b = a;
    b[0] = quote { 41 };
    return quote { $(b[0]) + $(a[0]) };
}
func main() -> Int {
    let a: [Syntax; 2] = [quote { 1 }, quote { 2 }];
    return $(edit(a));
}
]=])

check(replace [=[
func main() -> Int {
    let a = quote { 40 + 1 };
    let b = a.withChild("right", quote { 2 });
    return $(b);
}
]=])

check(sequence [=[
func main() -> Int {
    let a = quote { f(1, 2) };
    let b = a.withoutChild("arguments", 0).appendChild("arguments", quote { 40 });
    let c = b.children("arguments");
    return $(c[0]) + $(c[1]);
}
]=])

check(schema [=[
func main() -> Int {
    let a = quote { f(1, 2) };
    if (a.fieldCount == 2 && a.fieldSize("arguments") == 2 && a.hasField("callee")) { return 42; }
    return 0;
}
]=])

check(symbols [=[
func main() -> Int {
    let a = quote { let z: Int; let a: Bool; };
    return a.symbolCount("Elite.VarDecl", "a") + 41;
}
]=])

check(stable_sort [=[
func main() -> Int {
    let a = quote { let z: Int; let a: Bool; let a: Int; };
    let b = a.sortedByName("statements");
    if (a[0].child("name").text("name") == "z" &&
        b[0].child("name").text("name") == "a" &&
        b[1].child("type").text("name") == "Int") { return 42; }
    return 0;
}
]=])

check(instantiate [=[
func main() -> Int {
    let x = 2;
    let y = 40;
    let a = quote { x - y + 4 };
    let b = a.instantiate("x", quote { y }, "y", quote { x });
    return $(b);
}
]=])

check(rewrite [=[
func plusOne(s: Syntax) -> Syntax { return quote { $(s) + 1 }; }
func main() -> Int {
    let a = quote { 20 + 20 };
    let b = a.rewrite("Elite.IntLiteral", plusOne);
    return $(b);
}
]=])

check(parent [=[
func mark(n: Syntax) -> Syntax {
    if (n.parentKind == "Elite.CallExpr" && n.parentField == "arguments") { return quote { 42 }; }
    return n;
}
func id(x: Int) -> Int { return x; }
func main() -> Int {
    let s = quote { id(missing) };
    let t = s.rewrite("Elite.Identifier", mark);
    return $(t);
}
]=])

check(array_argument [=[
func pick(a: [Syntax; 2]) -> Syntax { return a[a.length - 1]; }
func main() -> Int {
    let a: [Syntax; 2] = [quote { missing }, quote { 42 }];
    return $(pick(a));
}
]=])

check(equality [=[
func main() -> Int {
    let a = quote { 42 };
    if (a.kind == "Elite.IntLiteral" && a.integer("value") == 42 && a.sameTree(quote { 42 })) { return 42; }
    return 0;
}
]=])

check(fields [=[
func main() -> Int {
    let a = quote { f(42) };
    if (a.fieldName(1) == "arguments" && a.fieldType("arguments") == "child") { return $(a.child("arguments")); }
    return 0;
}
]=])

check(catalog [=[
func main() -> Int {
    let tree = quote { func compute() -> Int { return 40 + 2; } };
    let decl = tree.child("statements", 0);
    if (syntaxHasKind("Elite.FunctionDecl") &&
        syntaxFieldCount("Elite.FunctionDecl") == 5 &&
        syntaxFieldName("Elite.FunctionDecl", 0) == "name" &&
        syntaxFieldType("Elite.FunctionDecl", "name") == "child" &&
        syntaxFieldCard("Elite.FunctionDecl", "name") == "one" &&
        syntaxFieldTarget("Elite.FunctionDecl", "name") == "Elite.Identifier" &&
        syntaxFieldMatch("Elite.FunctionDecl", "name") == "exactKind" &&
        syntaxFieldCard("Elite.FunctionDecl", "body") == "optional" &&
        decl.fieldCard("body") == "optional" &&
        decl.fieldTarget("name") == "Elite.Identifier" &&
        decl.fieldMatch("name") == "exactKind" &&
        irHasKind("FunctionDecl") &&
        irFieldCount("FunctionDecl") == 5 &&
        irFieldName("FunctionDecl", 0) == "function" &&
        irFieldName("FunctionDecl", 2) == "body" &&
        syntaxKind(0) == "Elite.Identifier" &&
        irKind(0) == "Module" &&
        syntaxKindCount() > 0 &&
        irKindCount() > 0) {
        return 42;
    }
    return 0;
}
]=])

reject([=[return syntaxFieldCount("Elite.Missing");]=] "Unknown kind")

check(declaration [=[
func main() -> Int {
    let a = quote { let x: Int; };
    if (a.symbol("Elite.VarDecl", "x").child("type").text("name") == "Int") { return 42; }
    return 0;
}
]=])

check(location [=[
func main() -> Int {
    let a = quote { 42 };
    if (a.line == 2 && a.column > 0) { return 42; }
    return 0;
}
]=])

check(rebind [=[
func build(s: Syntax) -> Syntax {
    let r = s;
    r = quote { $(r) + 2 };
    return r;
}
func main() -> Int { return $(build(quote { 40 })); }
]=])

check(shadow [=[
func main() -> Int {
    let x = 40;
    let a = quote { x };
    { let x = 2; return $(a) + x; }
}
]=])

check(stmt [=[
func twice(s: Syntax) -> Syntax { return quote { $(s); $(s); }; }
func main() -> Int { let x = 40; let a = twice(quote { x++; }); $(a); return x; }
]=])

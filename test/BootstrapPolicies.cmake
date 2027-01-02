cmake_minimum_required(VERSION 3.20)
get_filename_component(driver_name "${DRIVER}" NAME)
set(root "${CMAKE_CURRENT_BINARY_DIR}/native policies ${driver_name}")
file(MAKE_DIRECTORY "${root}/guard" "${root}/app" "${root}/relay")
file(WRITE "${root}/guard/extra.e" "func helper() -> Bool { return true; }")
file(WRITE "${root}/relay/lib.e" "import guard; func ok() -> Bool { return true; }")
file(WRITE "${root}/guard/Guard.e" "syntax Guard {\nuse Elite\nbind semantic check acceptNode\n}\n")
function(policy code diagnostic source)
    file(WRITE "${root}/app/main.e" "${source}")
    execute_process(COMMAND "${DRIVER}" --check "${root}/app/main.e"
        RESULT_VARIABLE status ERROR_VARIABLE error OUTPUT_QUIET TIMEOUT 30)
    if(NOT status STREQUAL code OR NOT error MATCHES "${diagnostic}")
        message(FATAL_ERROR "Expected ${code} /${diagnostic}/, got ${status}: ${error}")
    endif()
endfunction()
set(client "import guard; func main() -> Int { return 42; }")
file(WRITE "${root}/guard/rules.e" [=[
func acceptNode(kind: String, ty: String) -> Bool {
    return kind != "IntLiteral" || ty != "Int";
}
]=])
policy(1 "acceptNode rejected IntLiteral" "${client}")
policy(0 "" "import guard; func allowed() -> Bool { return true; }")
policy(0 "" "func main() -> Int { return 42; }")
file(WRITE "${root}/guard/rules.e" "func acceptNode(kind: String) -> Bool { return true; }")
policy(1 "expected public acceptNode" "${client}")
file(WRITE "${root}/guard/rules.e" "func other() -> Bool { return true; }")
policy(1 "missing semantic predicate" "${client}")

file(WRITE "${root}/guard/rules.e" "@private func acceptNode(k: String, t: String) -> Bool { return true; }")
policy(1 "expected public acceptNode" "${client}")
file(WRITE "${root}/guard/rules.e" [=[
func acceptNode(k: String, t: String) -> Bool { return k != "IntLiteral"; }
func acceptNode(k: String) -> Bool { return true; }
]=])
policy(1 "ambiguous semantic predicate" "${client}")
file(WRITE "${root}/guard/rules.e" [=[
func acceptNode(k: String, t: String) -> Bool { return k != "IntLiteral"; }
func deny(k: String, t: String) -> Bool { return k != "ReturnStmt" || t != ""; }
]=])
policy(0 "" "import relay; func main() -> Int { return 42; }")
file(WRITE "${root}/guard/Guard.e" "syntax Guard {\nuse Elite\nbind semantic check deny\nbind semantic check acceptNode\n}\n")
policy(1 "acceptNode rejected IntLiteral" "${client}")
policy(1 "deny rejected ReturnStmt" "import guard; func f() -> Bool { return true; }")
file(WRITE "${root}/guard/Guard.e" "syntax Guard {\nuse Elite\nbind semantic check acceptNode\n}\n")
file(WRITE "${root}/guard/rules.e" [=[
func acceptNode(k: String, t: String) -> Bool { return k != "VarDecl" || t != "Int"; }
]=])
policy(1 "acceptNode rejected VarDecl" "import guard; func f() -> Int { let x = 1; return x; }")
# A same-named predicate in another package is a separate rule.
file(MAKE_DIRECTORY "${root}/second")
file(WRITE "${root}/second/Second.e" "syntax Second {\nuse Elite\nbind semantic check acceptNode\n}\n")
file(WRITE "${root}/second/rules.e" [=[
func acceptNode(k: String, t: String) -> Bool { return k != "BoolLiteral" || t != "Bool"; }
]=])
policy(1 "acceptNode rejected BoolLiteral" "import guard; import second; func f() -> Bool { return true; }")
policy(0 "" "import guard; import second; func f() -> Int { return 1; }")
foreach(bad "check" "check a b" "check 123" "ownership extra" "unknown")
    file(WRITE "${root}/guard/Guard.e" "syntax Guard {\nuse Elite\nbind semantic ${bad}\n}\n")
    policy(1 "unsupported semantic capability" "${client}")
endforeach()

foreach(provider loansA loansB)
    file(MAKE_DIRECTORY "${root}/${provider}")
    file(WRITE "${root}/${provider}/${provider}.e" "syntax ${provider} {\nuse Elite\nbind semantic ownership\n}\n")
    file(WRITE "${root}/${provider}/rules.e" "func ownerRead(state: Int) -> Int { return state; }")
endforeach()
policy(1 "Conflicting ownership providers" "import loansA; import loansB; func f() -> Int { return 1; }")
file(WRITE "${root}/relay/lib.e" "import loansA; func other() -> Int { let x = 1; return x; }")
policy(0 "" "import relay; import loansB; func f() -> Int { let y = 1; return y; }")

# The same Elite rule package must affect the generated executable on both hosts.
set(sample "${CMAKE_CURRENT_LIST_DIR}/../examples/semantic")
file(COPY "${CMAKE_CURRENT_LIST_DIR}/../library/semantic" DESTINATION "${root}")
file(READ "${sample}/guard/Guard.e" grammar)
file(READ "${sample}/guard/rules.e" rules)
file(READ "${sample}/app/main.e" program)
file(WRITE "${root}/guard/Guard.e" "${grammar}")
file(WRITE "${root}/guard/rules.e" "${rules}")
policy(0 "" "${program}")
function(expect_run expected)
    if(DEFINED CAN_RUN AND NOT CAN_RUN)
        return()
    endif()
    execute_process(COMMAND "${DRIVER}" --run "${root}/app/main.e"
        RESULT_VARIABLE status ERROR_VARIABLE error TIMEOUT 30)
    if(NOT status STREQUAL expected)
        message(FATAL_ERROR "Expected rewritten program to return ${expected}, got ${status}: ${error}")
    endif()
endfunction()
expect_run(42)
policy(1 "inspect rejected Identifier" "import guard; func main() -> Int { let y = 1; return y; }")
file(WRITE "${root}/guard/Guard.e" "syntax Guard {\nuse Elite\nbind semantic rewrite change\n}\n")
function(bad_edit expression diagnostic)
    file(WRITE "${root}/guard/rules.e" "import semantic;
@comptime func change(n: Int) -> Int {
    if (semanticText(n, \"kind\") == \"IntLiteral\") { return ${expression}; }
    return n;
}")
    policy(1 "${diagnostic}" "${client}")
endfunction()
bad_edit("semanticBuild(\"Bool\", 1, 0)" "Semantic IR type mismatch")
bad_edit("semanticBuild(\"+\", n, n)" "Duplicated semantic IR input")
bad_edit("semanticBuild(\"+\", n, -1)" "Invalid semantic IR handle")
bad_edit("0" "Invalid semantic IR handle")
bad_edit("semanticBuild(\"bad\", n, n)" "Unsupported semantic IR operation")
file(WRITE "${root}/guard/Guard.e" "syntax Guard {\nuse Elite\nbind semantic check inspect\n}\n")
file(WRITE "${root}/guard/rules.e" [=[
import semantic;
@comptime func inspect(n: Int) -> Bool { return semanticBuild("Int", 1, 0) != 0; }
]=])
policy(1 "Read-only semantic check" "${client}")

file(WRITE "${root}/guard/Guard.e" "syntax Guard {\nuse Elite\nbind semantic rewrite change\n}\n")
file(WRITE "${root}/guard/rules.e" [=[
import semantic;
@comptime func change(n: Int) -> Int {
    if (semanticText(n, "kind") == "BinaryExpr" && semanticText(n, "op") == "+") {
        let left = semanticInt(n, "left", 0);
        let right = semanticInt(n, "right", 0);
        return semanticBuild("*", left, right);
    }
    return n;
}
]=])
policy(0 "" "import guard; func main() -> Int { let x = 6; return x + 7; }")
expect_run(42)
file(WRITE "${root}/guard/rules.e" [=[
import semantic;
@comptime func change(n: Int) -> Int {
    if (semanticText(n, "kind") == "BoolLiteral") { return semanticBuild("Bool", 1, 0); }
    return n;
}
]=])
policy(0 "" "import guard; func main() -> Int { if (false) { return 17; } return 2; }")
expect_run(17)
file(WRITE "${root}/guard/Guard.e" "syntax Guard {\nuse Elite\nbind semantic check inspect\n}\n")
file(WRITE "${root}/guard/rules.e" [=[
import semantic;
@comptime func inspect(n: Int) -> Bool {
    if (semanticText(n, "kind") != "CallExpr") { return true; }
    let fn = semanticInt(n, "binding", 0);
    let root = semanticInt(n, "root", 0);
    return fn != 0 && semanticText(fn, "name") == "read" &&
        semanticInt(root, "importCount", 0) > 0 &&
        semanticInt(root, "import", 0) != 0 && semanticInt(root, "count", 0) > 1;
}
]=])
policy(0 "" "import guard; func read() -> Int { return 1; } func main() -> Int { return read(); }")

file(WRITE "${root}/guard/rules.e" [=[
import semantic;
@comptime func inspect(n: Int) -> Bool {
    if (semanticText(n, "kind") != "VarDecl") { return true; }
    let record = semanticInt(n, "typeDecl", 0);
    return record != 0 && semanticText(record, "name") == "Point";
}
]=])
policy(0 "" "import guard; struct Point { let x: Int; } func main() -> Int { let p = Point(1); return p.x; }")

# A Stage 0 archive must contain the rewritten client, not the pre-pass image.
if(driver_name STREQUAL "elite")
    file(MAKE_DIRECTORY "${root}/bake" "${root}/consumer")
    file(WRITE "${root}/guard/Guard.e" "${grammar}")
    file(WRITE "${root}/guard/rules.e" "${rules}")
    file(WRITE "${root}/bake/producer.e" "${program}")
    file(WRITE "${root}/consumer/check.e" "import baked; func other() -> Int { return 0; }")
    execute_process(COMMAND "${DRIVER}" --lib "${root}/bake" -o "${root}/baked.elp"
        COMMAND_ERROR_IS_FATAL ANY TIMEOUT 30)
    execute_process(COMMAND "${DRIVER}" --emit-ir "${root}/consumer/check.e"
        COMMAND_ERROR_IS_FATAL ANY OUTPUT_VARIABLE ir TIMEOUT 30)
    if(NOT ir MATCHES "IntegerConstant : Int32 40" OR NOT ir MATCHES "BinaryExpr : Int32 Add")
        message(FATAL_ERROR "Lost semantic rewrite during package publication: ${ir}")
    endif()
endif()

# The generated record participates in a signature declared in the client.
file(MAKE_DIRECTORY "${root}/flow")
file(READ "${sample}/flow/Flow.e" flow_grammar)
file(READ "${sample}/flow/rules.e" flow_rules)
file(READ "${sample}/generated/main.e" flow_program)
file(WRITE "${root}/flow/Flow.e" "${flow_grammar}")
file(WRITE "${root}/flow/rules.e" "${flow_rules}")
policy(0 "" "${flow_program}")
expect_run(42)
policy(1 "FlowInput" "func bad(x: FlowInput) -> Int { return 0; }")
file(WRITE "${root}/flow/rules.e" [=[
@public func buildFlow(unit: Syntax) -> Syntax {
    return quote { func invalid() -> Int { return true; } };
}
]=])
policy(1 "mismatch|expected Int|Expected Int" "import flow; func main() -> Int { return 0; }")

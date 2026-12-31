set(root "${CMAKE_CURRENT_BINARY_DIR}/variable_flow_cases")
file(MAKE_DIRECTORY "${root}/app" "${root}/dataflow")
configure_file("${PACKAGE}/rules.e" "${root}/dataflow/rules.e" COPYONLY)

function(check_case name body expected)
    set(path "${root}/app/${name}.e")
    file(WRITE "${path}" "${imports}\nfunc f(flag: Bool) -> Int { ${body} }\n")
    execute_process(COMMAND "${ELITE}" --check "${path}" RESULT_VARIABLE status ERROR_VARIABLE error)
    if(expected STREQUAL "ok")
        if(NOT status EQUAL 0)
            message(FATAL_ERROR "${name}: ${error}")
        endif()
    elseif(NOT status EQUAL 1 OR NOT error MATCHES "${expected}")
        message(FATAL_ERROR "${name}: expected ${expected}, got ${status} ${error}")
    endif()
endfunction()

set(bad "possibly uninitialized variable: x")
check_case(direct "let x: Int; return x;" "${bad}")
check_case(rhs "let x: Int; x = x + 1; return x;" "${bad}")
check_case(update "let x: Int; x++; return 0;" "${bad}")
check_case(pointer "let x: *Int; return *x;" "${bad}")
check_case(shadow "let x: Int; if (flag) { let x = 1; } return x;" "${bad}")
check_case(one_arm "let x: Int; if (flag) { x = 1; } return x;" "${bad}")
check_case(two_arms "let x: Int; if (flag) { x = 1; } else { x = 2; } return x;" ok)
check_case(early_return "let x: Int; if (flag) { return 0; } else { x = 2; } return x;" ok)
check_case(zero_iterations "let x: Int; while (flag) { x = 2; break; } return x;" "${bad}")
check_case(post_test "let x: Int; do { x = 2; } while (flag); return x;" ok)
check_case(post_break "let x: Int; do { if (flag) { break; } x = 2; } while (flag); return x;" "${bad}")
check_case(unreachable "let x: Int; return 0; return x;" ok)
check_case(deferred "let x: *Int; defer delete x; if (flag) { return 0; } x = new Int(3); return 1;" "${bad}")
check_case(deferred_ok "let x: *Int; defer delete x; x = new Int(3); return 1;" ok)
check_case(plain "let x = 1; x = 2; return x;" ok)
set(imports "import dataflow;")
check_case(policy_ok "let x = 1; if (flag) { x = 2; } return x;" ok)
check_case(policy_dead "if (flag) { return 0; } let x = 1; x = 2; return x;" "rejected access to x")

# Query all three analyses from an independently supplied Elite policy.
file(WRITE "${root}/dataflow/rules.e" [=[
func checkAccess(name: string, kind: Int, assigned: Bool, liveAfter: Bool,
                 definitions: Int, uses: Int) -> Bool {
    if (name != "x") { return true; }
    if (kind == 2) { return liveAfter && uses == 1; }
    if (kind == 3) { return assigned && !liveAfter && definitions == 2; }
    return true;
}
]=])
check_case(query_join "let x: Int; if (flag) { x = 1; } else { x = 2; } return x;" ok)
check_case(query_single "let x = 1; return x;" "rejected access to x")
file(WRITE "${root}/dataflow/rules.e" "func checkAccess() -> Bool { return true; }")
check_case(bad_signature "return 0;" "Expected dataflow.checkAccess")

file(WRITE "${root}/dataflow/rules.e" [=[
func checkAccess(name: string, kind: Int, assigned: Bool, liveAfter: Bool,
                 definitions: Int, uses: Int) -> Bool { return true; }
func checkValue(name: string, kind: Int, known: Bool, low: Int, high: Int, escapes: Bool) -> Bool {
    if (name == "local") { return !escapes; }
    if (name == "escaped") { return escapes; }
    if (kind != 3) { return true; }
    if (name == "answer") { return known && low == 42 && high == 42; }
    if (name == "joined") { return known && low == 2 && high == 7; }
    if (name == "unknown") { return !known; }
    return true;
}
]=])
check_case(arithmetic "let x = 5; let answer = x * 8 + 2; return answer;" ok)
check_case(wrong "let answer = 41; return answer;" "rejected value of answer")
check_case(hull "let joined = 2; if (flag) { joined = 7; } return joined;" ok)
check_case(overflow "let big = 2147483647; let unknown = big + 1; return unknown;" ok)
check_case(alias "let unknown = 2; let p = &unknown; *p = 5; return unknown;" ok)
check_case(local_address "let local = 2; let p = &local; return *p;" ok)
check_case(no_escape "let escaped = 2; return escaped;" "rejected value of escaped")
set(imports "import dataflow; func consume(ptr: *Int) -> Int { return *ptr; }")
check_case(call_escape "let escaped = 2; let p = &escaped; let q = p; return consume(q);" ok)

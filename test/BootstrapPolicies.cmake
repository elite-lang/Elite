cmake_minimum_required(VERSION 3.20)
set(root "${CMAKE_CURRENT_BINARY_DIR}/typed policies")
file(MAKE_DIRECTORY "${root}/guard" "${root}/app")
file(WRITE "${root}/guard/Guard.sdf3" "module Guard\nimports Elite\n// @semantic check acceptNode\n")
function(policy code diagnostic source)
    file(WRITE "${root}/app/main.e" "${source}")
    execute_process(COMMAND "${DRIVER}" --check "${root}/app/main.e"
        RESULT_VARIABLE status ERROR_VARIABLE error TIMEOUT 30)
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

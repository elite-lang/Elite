set(root "${CMAKE_CURRENT_BINARY_DIR}/inference_cases")
file(MAKE_DIRECTORY "${root}/app" "${root}/inference")
configure_file("${PACKAGE}/rules.e" "${root}/inference/rules.e" COPYONLY)

function(check_case name source expected)
    set(path "${root}/app/${name}.e")
    file(WRITE "${path}" "${source}\n")
    execute_process(COMMAND "${ELITE}" --check "${path}" RESULT_VARIABLE status ERROR_VARIABLE error)
    if(expected STREQUAL "ok")
        if(NOT status EQUAL 0)
            message(FATAL_ERROR "${name}: ${error}")
        endif()
    elseif(NOT status EQUAL 1 OR NOT error MATCHES "${expected}")
        message(FATAL_ERROR "${name}: expected ${expected}, got ${status} ${error}")
    endif()
endfunction()

set(use "import inference;")
check_case(strict "func f(x: Int) -> Int64 { return x; }" "Return type mismatch")
check_case(scope "func f(x: Int) -> Int64 { import inference; return x; }" ok)
check_case(no_leak "func f(x: Int) -> Int64 { { import inference; let y: Int64 = x; } return x; }" "Return type mismatch")
check_case(narrow "${use} func f(x: Int64) -> Int { return x; }" "No implicit conversion")
check_case(sign "${use} func f(x: Int16) -> UInt32 { return x; }" "No implicit conversion")
check_case(real "${use} func f(x: Int) -> Float32 { return x; }" "No implicit conversion")
check_case(mixed "${use} func f(x: UInt64, y: Int64) -> Int64 { return x + y; }" "No lossless common type")
check_case(explicit "${use} func f(x: Int64) -> Int { return cast(Int, x); }" ok)
check_case(missing "${use} func f() -> Int { let g = (x: _) => x; return g(0); }" "Cannot infer lambda parameter")
check_case(nominal "${use} enum E { A } func f() -> Int { return E.A; }" "Return type mismatch")
check_case(context "${use} func f() -> Int64 { let g: Fn(Int, Int64) = (x: _) => x; return g(42); }" ok)
check_case(constant "${use} const x: Int16 = 1; const y: Int64 = x; func f() -> Int64 { return y; }" ok)
check_case(operands "${use} func f(a: Int16, b: UInt16) -> Int { let x = a+b; let y = b+a; return x+y; }" ok)

set(generic "func id(T: Type, x: T) -> T { return x; }")
check_case(identity "${use} ${generic} func f() -> Bool { return id(true); }" ok)
check_case(duplicate_generic "${use} ${generic} func id(U: Type, x: U) -> U { return x; }" "Duplicate generic signature")
check_case(unbound "${use} func f(T: Type, x: Int) -> Int { return x; }" "Cannot infer unused")
check_case(reject_constraint "${use} func f(T: Type(Integer), x: T) -> T { return x; }
    func test() -> Float { return f(1.5); }" "No matching overload")
check_case(conflicting "${use} func f(T: Type, x: T, y: T) -> T { return x; }
    func test() -> Int { return f(1, true); }" "No matching overload")
check_case(not_selected "${use} func f(T: Type, x: T) -> T { return missing(); }
    func f(x: Int) -> Int { return x; } func test() -> Int { return f(1); }" ok)
check_case(fold_generic "${use} ${generic} func test() -> Int { return eval(id(42)); }" ok)
set(callback "func invoke(T: Type, f: Fn(T, T), x: T) -> T { return f(x); }")
check_case(nested_duplicate "${use} ${callback}
    func invoke(U: Type, g: Fn(U, U), y: U) -> U { return g(y); }" "Duplicate generic signature")
check_case(callback_conflict "${use} ${callback}
    func test() -> Bool { return invoke((n: Int) => true, 1); }" "No matching overload")
check_case(callback_narrow "${use} ${callback}
    func test(x: Int64) -> Int { return invoke((n: Int) => n, x); }" "No matching overload")
check_case(callback_constraint "${use} func run(T: Type(Integer), f: Fn(T)) -> T { return f(); }
    func test(f: Fn(Bool)) -> Bool { return run(f); }" "No matching overload")
check_case(array_shape "${use} func head(T: Type, a: [T; 2]) -> T { return a[0]; }
    func test(a: [Int; 3]) -> Int { return head(a); }" "No matching overload")
check_case(pointer_access "${use} func read(T: Type, p: *T) -> T { return *p; }
    func test(p: *const Int) -> Int { return read(p); }" "No matching overload")
check_case(closure_chain "${use}
    func chain(T: Type, U: Type, V: Type, g: Fn(U, V), f: Fn(T, U), x: T) -> V { return g(f(x)); }
    func test() -> Bool { return chain((y: _) => !y, (x: _) => x == 0, 1); }" ok)
check_case(nested_only "${use}
    func call(T: Type, U: Type, f: Fn(Fn(T, U)), x: T) -> U { let g = f(); return g(x); }
    func test(f: Fn(Fn(Int, Bool))) -> Bool { return call(f, 42); }" ok)
set(picks "func pick(x: Int) -> Int { return 1; } func pick(x: Int64) -> Int { return 2; }")
check_case(plain_overloads "${picks}" ok)
check_case(staged_overload "${use} @comptime func twice(x: Int) -> Int { return x + x; }
    func twice(x: Float) -> Float { return x + x; } func f() -> Int { return twice(21); }" ok)
check_case(duplicate "${use} ${picks} func pick(y: Int) -> Bool { return true; }" "Duplicate overload")
check_case(no_fit "${use} ${picks} func f() -> Int { return pick(true); }" "No matching overload")
check_case(bare "${use} ${picks} func f() -> Int { let g = pick; return g(1); }" "Ambiguous function reference")
check_case(equal "${use} func f(a: Int, b: Int64) -> Int { return 0; }
    func f(a: Int64, b: Int) -> Int { return 1; }
    func test() -> Int { return f(1,2); }" "Ambiguous overload")
check_case(visibility "${use} ${picks} @private func pick(x: Bool) -> Int { return 0; }" ok)
check_case(fwd "${use} func test() -> Int { return pick(2); } ${picks}" ok)
file(READ "${PACKAGE}/rules.e" rules)
string(REPLACE "Numeric" "ProjectNumber" custom "${rules}")
string(REPLACE "return base + kind;" "return base;" custom "${custom}")
file(WRITE "${root}/inference/rules.e" "${custom}")
set(project_fn "func number(T: Type(ProjectNumber), x: T) -> T { return x; }")
check_case(project_accept "${use} ${project_fn} func f() -> Int { return number(1); }" ok)
check_case(project_reject "${use} ${project_fn} func f() -> Bool { return number(true); }" "No matching overload")
check_case(project_rank "${use} ${project_fn} func number(x: Int) -> Int { return x; }
    func f() -> Int { return number(1); }" "Ambiguous overload")
string(REPLACE "return (cost + converted + defaults) * 3;" "return 0;" rules "${rules}")
file(WRITE "${root}/inference/rules.e" "${rules}")
check_case(custom_rank "${use} ${picks} func f() -> Int { return pick(1); }" "Ambiguous overload")

# Replace just the Elite rule. Every safe widening can be denied or reprioritized.
set(rule "func implicitCost(s: Int, b: Int, d: Int, w: Int) -> Int")
file(WRITE "${root}/inference/rules.e" "${rule} { return -1; }")
check_case(deny "${use} func f(x: Int) -> Int64 { return x; }" "No implicit conversion")
file(WRITE "${root}/inference/rules.e" "${rule} { return 1; }")
check_case(tie "${use} func f(x: UInt16, y: Int16) -> Int { return x + y; }" "Ambiguous common type")
check_case(unsafe "${use} func f(x: Int64) -> Int { return x; }" "No implicit conversion")
file(WRITE "${root}/inference/rules.e" "${rule} { if (w == 64 && d == 0) { return 1; } return 5; }")
# Preferring Int64 changes the inferred result and makes an Int32 return unsafe.
check_case(rank "${use} func f(x: UInt16, y: Int16) -> Int { return x + y; }" "No implicit conversion from Int64 to Int32")
file(WRITE "${root}/inference/rules.e" "func implicitCost() -> Bool { return false; }")
check_case(signature "${use} func f(x: Int) -> Int64 { return x; }" "Expected inference.implicitCost")

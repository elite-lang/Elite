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
# Literal ranges and context must participate in overload selection without
# admitting narrowing conversions from nonliteral values.
set(small "func take(n: Int16) -> Int { return 42; } func take(n: Bool) -> Int { return 0; }")
check_case(strict_literal "${small} func f() -> Int { return take(42); }" ok)
check_case(literal "${use} ${small} func f() -> Int { return take(-32768); }" ok)
check_case(literal_range "${use} ${small} func f() -> Int { return take(32768); }" "No matching overload: take")
check_case(nonliteral "${use} ${small} func f(n: Int) -> Int { return take(n); }" "No matching overload: take")
check_case(widen_literal "${use} func f(n: Int16) -> Int { return n + 40000; }" ok)
check_case(wide_literal "${use} func take(n: UInt64) -> Int { return 42; }
    func take(n: Bool) -> Int { return 0; } func f() -> Int { return take(18446744073709551615); }" ok)
check_case(local_hole "${use} func f() -> Int { let y: _ = 42; return y; }" ok)
check_case(local_missing "${use} func f() -> Int { let y: _; return y; }" "Cannot infer type")
set(zero "func zero(T: Type(Integer)) -> T { return 0; }")
check_case(result_only "${use} ${zero} func f() -> Int64 { return zero(); }" ok)
check_case(result_missing "${use} ${zero} func f() -> Int { let x = zero(); return x; }" "No matching overload: zero")
check_case(result_constraint "${use} ${zero} func f() -> Bool { return zero(); }" "No matching overload: zero")
check_case(result_nested "${use} func pair(T: Type) -> [T; 2] { return [1,2]; }
    func f() -> [Int16; 2] { return pair(); }" ok)
check_case(ref_generic "${use} ${generic} func f() -> Int { let g: Fn(Int, Int) = id; return g(1); }" ok)
check_case(ref_conflict "${use} ${generic} func f() -> Bool { let g: Fn(Int, Bool) = id; return g(1); }" "No overload matches Fn")
check_case(ref_constraint "${use} func id(T: Type(Integer), x: T) -> T { return x; }
    func f() -> Bool { let g: Fn(Bool, Bool) = id; return g(true); }" "No overload matches Fn")
check_case(callback_choice "${use} func apply(f: Fn(Int, Int), x: Int) -> Int { return f(x); }
    func apply(f: Fn(Bool, Bool), x: Bool) -> Bool { return f(x); }
    func test() -> Int { return apply((x: _) => x, 42); }" ok)
check_case(callback_tie "${use} func apply(f: Fn(Int, Int)) -> Int { return f(1); }
    func apply(f: Fn(Bool, Bool)) -> Int { return 0; }
    func test() -> Int { return apply((x: _) => x); }" "Ambiguous overload")
check_case(literal_result "${use} ${generic} func f() -> Int16 { return id(42); }" ok)
check_case(literal_fixed "${use} func take(T: Type, a: T, b: T) -> T { return a; }
    func f(x: Int16) -> Int16 { return take(42, x); }" ok)
check_case(generic_lambda_choice "${use}
    func apply(T: Type, U: Type, f: Fn(T, U), x: T) -> U { return f(x); }
    func apply(f: Fn(Bool, Bool), x: Bool) -> Bool { return f(x); }
    func test() -> Int { let a = apply((x: _) => x + 1, 41); return a; }" ok)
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
string(REPLACE "let bits = bitWidth(src);" "if (sameType(src, UInt16)) { return -1; } let bits = bitWidth(src);" custom "${rules}")
file(WRITE "${root}/inference/rules.e" "${custom}")
check_case(reflect_deny "${use} func f(x: UInt16) -> Int { return x; }" "No implicit conversion")
check_case(reflect_allow "${use} func f(x: Int16) -> Int { return x; }" ok)
check_case(reflect_float "${use} func f(x: Float32) -> Float64 { return x; }" ok)
check_case(reflect_int_float "${use} func f(x: Int16) -> Float32 { return x; }" ok)
check_case(unsigned_accept "${use} func id(T: Type(Unsigned), x: T) -> T { return x; }
    func f(x: UInt32) -> UInt32 { return id(x); }" ok)
check_case(unsigned_reject "${use} func id(T: Type(Unsigned), x: T) -> T { return x; }
    func f(x: Bool) -> Bool { return id(x); }" "No matching overload")
check_case(floating_accept "${use} func id(T: Type(Floating), x: T) -> T { return x; }
    func f(x: Float32) -> Float32 { return id(x); }" ok)
# Change only promotion ranking. The same safe direct conversions remain available.
string(REPLACE "return total;" "if (sameType(target, Int64)) { return cast(Int64, 0); } return total;" custom "${rules}")
file(WRITE "${root}/inference/rules.e" "${custom}")
check_case(promote_wide "${use} func f(x: UInt16, y: Int16) -> Int { return x+y; }" "No implicit conversion from Int64 to Int32")
check_case(promote_reverse "${use} func f(x: UInt16, y: Int16) -> Int { return y+x; }" "No implicit conversion from Int64 to Int32")
check_case(promote_direct "${use} func f(x: UInt16) -> Int { return x; }" ok)
check_case(promote_generic "${use} func pick(T: Type, a: T, b: T) -> T { return a; }
    func f(x: UInt16, y: Int16) -> Int { return pick(x,y); }" "No implicit conversion from Int64 to Int32")
string(REPLACE "return total;" "return cast(Int64, -1);" custom "${rules}")
file(WRITE "${root}/inference/rules.e" "${custom}")
check_case(promote_reject "${use} func f(x: UInt16, y: Int16) -> Int { return x+y; }" "No lossless common type")
check_case(promote_same "${use} func f(x: Int) -> Int { return x+x; }" ok)
string(REPLACE "total: Int64, target: Type" "total: Int, target: Type" custom "${rules}")
file(WRITE "${root}/inference/rules.e" "${custom}")
check_case(promote_signature "${use} func f(x: UInt16, y: Int16) -> Int { return x+y; }" "Expected inference.promotionRank")
file(WRITE "${root}/inference/rules.e" "${rules}")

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

file(WRITE "${root}/inference/rules.e" "${rule} { return 1; }
    func promotionRank(total: Int64, family: Int, bits: Int) -> Int64 {
        if (family == 0 && bits == 32) { return cast(Int64, 0); }
        return total;
    }")
check_case(legacy_promotion "${use} func f(x: UInt16, y: Int16) -> Int { return x+y; }" ok)

file(READ "${PACKAGE}/rules.e" rules)
file(WRITE "${root}/inference/rules.e" "${rules}")
set(box "struct Box { let value: Int; }")
set(member "func get(T: Type(Member(value, Int)), x: T) -> Int { return x.value; }")
check_case(field "${use} ${box} ${member} func f() -> Int { return get(Box(42)); }" ok)
check_case(field_missing "${use} struct X { let n: Int; } ${member}
    func f() -> Int { return get(X(42)); }" "No matching overload: get")
check_case(field_wrong "${use} struct X { let value: Bool; } ${member}
    func f() -> Int { return get(X(true)); }" "No matching overload: get")
check_case(field_lambda "${use} ${box} struct X { let n: Int; }
    func read(f: Fn(Box, Int)) -> Int { return f(Box(42)); }
    func read(f: Fn(X, Int)) -> Int { return f(X(0)); }
    func test() -> Int { return read((x: _) => x.value); }" ok)
check_case(operator_builtin "${use} func add(T: Type(Integer, Operator(Add)), x: T) -> T { return x+x; }
    func f() -> Int { return add(21); }" ok)
check_case(operator_missing "${use} ${box} func sum(T: Type(Operator(Add)), x: T) -> T { return x; }
    func f() -> Box { return sum(Box(0)); }" "No matching overload: sum")
check_case(operator_result "${use} ${box} operator +(x: Box, y: Box) -> Int { return x.value+y.value; }
    func sum(T: Type(Operator(Add)), x: T) -> T { return x; }
    func f() -> Box { return sum(Box(0)); }" "No matching overload: sum")
check_case(operator_explicit "${use} ${box} operator +(x: Box, y: Box) -> Int { return x.value+y.value; }
    func sum(T: Type(Operator(Add, Int)), x: T) -> Int { return x+x; }
    func f() -> Int { return sum(Box(21)); }" ok)
check_case(operator_unknown "${use} func f(T: Type(Operator(Unknown)), x: T) -> T { return x; }"
    "Unknown operator constraint")
string(REPLACE "\"Add\"" "\"Combine\"" custom "${rules}")
file(WRITE "${root}/inference/rules.e" "${custom}")
check_case(operator_policy "${use} func sum(T: Type(Operator(Combine)), x: T) -> T { return x+x; }
    func f() -> Int { return sum(21); }" ok)
file(WRITE "${root}/inference/rules.e" "${rules}")
check_case(operator_compare "${use} func less(T: Type(Operator(Less)), a: T, b: T) -> Bool { return a < b; }
    func test() -> Bool { return less(1, 2); }" ok)
check_case(operator_greater_equal "${use} func ge(T: Type(Operator(GreaterEqual)), a: T, b: T) -> Bool { return a >= b; }
    func test() -> Bool { return ge(2, 1); }" ok)
string(REPLACE "return token ==" "return token == \"+\" || token ==" custom "${rules}")
file(WRITE "${root}/inference/rules.e" "${custom}")
check_case(operator_custom_result "${use} func sum(T: Type(Operator(Add)), x: T) -> T { return x+x; }
    func test() -> Int { return sum(21); }" "No matching overload: sum")
check_case(operator_override_result "${use} func sum(T: Type(Operator(Add, Int)), x: T) -> T { return x+x; }
    func test() -> Int { return sum(21); }" ok)
file(WRITE "${root}/inference/rules.e" "${rules}")
check_case(body_generic "${use}
    func run(U: Type, f: Fn(Int, U)) -> U { return f(41); }
    func run(f: Fn(Bool, Bool)) -> Bool { return f(true); }
    func test() -> Int { let n = run((x: _) => x + 1); return n; }" ok)
check_case(operator_fallback "${use} ${box}
    func choose(T: Type(Operator(Add)), x: T) -> Int { return missing(); }
    func choose(T: Type, x: T) -> Int { return 42; }
    func test() -> Int { return choose(Box(1)); }" ok)

set(runners "func run(f: Fn(Int, Int)) -> Int { return f(41); } func run(f: Fn(Bool, Bool)) -> Int { return 0; }")
check_case(call_tie "${use} ${runners} func id(T: Type, n: T) -> T { return n; }
    func f() -> Int { return run((x: _) => id(x)); }" "Ambiguous overload: run")
check_case(call_none "${use} ${runners} func accept(n: String) -> Int { return 0; }
    func f() -> Int { return run((x: _) => accept(x)); }" "No matching overload: run")
check_case(macro_recursive "${use} ${runners} macro loop(x) { return @loop(x); }
    func f() -> Int { return run((x: _) => @loop(x)); }" "Ambiguous overload: run")

set(map_fn "func map(T: Type, U: Type, x: T, f: Fn(T, U)) -> U { return f(x); }")
check_case(callback_result "${use} ${zero} ${map_fn}
    func test() -> Int16 { return map(42, (x: _) => zero()); }" ok)
check_case(callback_inner "${use} ${zero} ${map_fn} ${generic}
    func test() -> Int64 { return map(42, (x: _) => id(zero())); }" ok)
check_case(callback_return_lambda "${use} ${map_fn}
    func test() -> Fn(Int, Int) { return map(42, (x: _) => (y: _) => x + y); }" ok)
check_case(inner_sibling "${use} ${zero}
    func take(T: Type, a: T, b: T) -> T { return a; }
    func test(n: Int16) -> Int16 { let x = take(zero(), n); return x; }" ok)
check_case(inner_missing "${use} ${zero} ${generic}
    func test() -> Int { let n = id(zero()); return n; }" "No matching overload")
check_case(inner_constraint "${use} ${zero} ${generic}
    func test() -> Bool { return id(zero()); }" "No matching overload")
check_case(inner_overload "${use} ${zero}
    func choose(a: Bool) -> Bool { return a; }
    func choose(a: Int16) -> Int16 { return a; }
    func test() -> Int16 { return choose(zero()); }" ok)
check_case(inner_ambiguous "${use} ${zero}
    func choose(a: Int) -> Int { return a; }
    func choose(a: Int16) -> Int16 { return a; }
    func test() -> Int { return choose(zero()); }" "Ambiguous overload: choose")

set(seed "func seed(A: Type, R: Type(Integer), value: A) -> R { return 0; }")
check_case(context_chain "${use} ${seed} ${generic}
    func test() -> Int16 { return id(id(seed(value: true))); }" ok)
check_case(context_operand "${use} ${seed} ${generic}
    func choose(T: Type, a: T, b: T) -> T { return a; }
    func test(n: Int16) -> Int16 { let x = choose(b: id(seed(1)), a: n); return x; }" ok)
check_case(context_constraint "${use} ${seed} ${generic}
    func test() -> Bool { return id(id(seed(true))); }" "No matching overload")
check_case(context_unknown "${use} ${seed} ${generic}
    func test() -> Int { let x = id(seed(1)); return x; }" "No matching overload")
check_case(context_independent "${use} ${generic}
    func test(n: Int16) -> Int16 { let x = id(id(n)); return x; }" ok)
check_case(context_overload "${use} ${seed} ${generic}
    func choose(x: Bool) -> Bool { return x; }
    func choose(x: Int16) -> Int16 { return x; }
    func test() -> Int16 { return choose(id(seed(true))); }" ok)
check_case(context_array "${use} ${generic}
    func pair(T: Type(Integer), n: Int) -> [T; 2] { return [1,2]; }
    func test() -> [Int16; 2] { return id(pair(1)); }" ok)
check_case(context_map "${use} ${seed} ${generic} ${map_fn}
    func test() -> Int16 { return id(map(42, (x: _) => seed(x))); }" ok)

# Packages can extend constraints independently of library/inference.
file(MAKE_DIRECTORY "${root}/widths" "${root}/other" "${root}/ops")
file(WRITE "${root}/widths/rules.e" [=[
    @comptime func Word(family: Int, bits: Int, name: String) -> Bool {
        return family < 2 && bits == 32;
    }
    @comptime func HasValue(T: Type) -> Bool { return hasField(T, "value", Int); }
    @comptime func FirstInt(T: Type) -> Bool {
        if (typeArgumentCount(T) == 0) { return false; }
        return sameType(typeArgument(T, 0), Int);
    }
    @comptime func BadIndex(T: Type) -> Bool { return sameType(typeArgument(T, 2), Int); }
    @private @comptime func Local(T: Type) -> Bool { return true; }
    func NamedBox(f: Int, b: Int, n: String) -> Bool { return f == 3 && n == "Box"; }
    @private func Hidden(f: Int, b: Int, n: String) -> Bool { return true; }
    func Wrong(f: Int, b: Int, n: String) -> Int { return b; }
]=])
file(WRITE "${root}/other/rules.e" [=[
    func Word(f: Int, b: Int, n: String) -> Bool { return f == 0 && b == 16; }
]=])
file(WRITE "${root}/ops/api.e" [=[
    import inference;
    import widths;
    func take(T: Type(widths.Word, Signed), x: T) -> T { return x; }
]=])
set(pred "${use} import ops; import other;")
check_case(predicate_owner "${pred} func f(x: Int) -> Int { return take(x); }" ok)
check_case(predicate_reject "${pred} func f(x: Int16) -> Int16 { return take(x); }" "No matching overload")
check_case(predicate_compound "${pred} func f(x: UInt32) -> UInt32 { return take(x); }" "No matching overload")
check_case(predicate_coexist "${pred} import widths;
    func pick(T: Type(other.Word), x: T) -> Bool { return true; }
    func pick(T: Type(widths.Word), x: T) -> Int { return 42; }
    func f(x: Int16, y: Int) -> Int { if (pick(x)) { return pick(y); } return 0; }" ok)
check_case(predicate_private "${use} import widths;
    func f(T: Type(widths.Hidden), x: T) -> T { return x; }" "Unknown type predicate")
check_case(predicate_signature "${use} import widths;
    func f(T: Type(widths.Wrong), x: T) -> T { return x; }" "Expected widths.Wrong")
check_case(predicate_no_import "${use}
    func f(T: Type(widths.Word), x: T) -> T { return x; }" "Unknown package: widths")
check_case(predicate_named "${use} import widths; struct Box { let value: Int; }
    func get(T: Type(widths.NamedBox, Member(value, Int)), x: T) -> Int { return x.value; }
    func test() -> Int { return get(Box(42)); }" ok)
check_case(predicate_nested "${pred} ${generic} ${zero}
    func test() -> Int { return take(id(zero())); }" ok)
set(reflect "${use} import widths;")
set(value_fn "func get(T: Type(widths.HasValue), x: T) -> Int { return x.value; }")
check_case(reflect_field "${reflect} ${value_fn} struct Data { let value: Int; }
    func test() -> Int { return get(Data(42)); }" ok)
check_case(reflect_field_wrong "${reflect} ${value_fn} struct Data { let value: Bool; }
    func test() -> Int { return get(Data(true)); }" "No matching overload")
check_case(reflect_fallback "${reflect} ${value_fn}
    func get(T: Type, x: T) -> Int { return 42; }
    func test() -> Int { return get(true); }" ok)
set(pair_template "struct Pair(A: Type, B: Type) { let x: A; let y: B; }
    func first(T: Type(widths.FirstInt), p: T) -> Int { return p.x; }")
check_case(reflect_pair "${reflect} ${pair_template}
    func test() -> Int { return first(Pair(Int, Bool)(42, true)); }" ok)
check_case(reflect_pair_wrong "${reflect} ${pair_template}
    func test() -> Int { return first(Pair(Bool, Int)(true, 42)); }" "No matching overload")
check_case(reflect_bounds "${reflect} ${pair_template}
    func bad(T: Type(widths.BadIndex), p: T) -> Int { return 0; }
    func test() -> Int { return bad(Pair(Int, Bool)(42, true)); }" "Type argument index out of bounds")
check_case(reflect_private "${reflect}
    func f(T: Type(widths.Local), x: T) -> T { return x; }" "Unknown type predicate")

file(APPEND "${root}/widths/rules.e" [=[
    @comptime func Field(T: Type, key: String, expected: Type) -> Bool {
        return hasField(T, key, expected);
    }
    @comptime func Is(T: Type, expected: Type) -> Bool {
        return sameType(T, expected);
    }
]=])
set(shape "struct Data { let x: Int; let y: Bool; }")
check_case(param_fields "${reflect} ${shape}
    func pick(T: Type(widths.Field(x, Int), widths.Field(y, Bool)), v: T) -> Int { return v.x; }
    func f() -> Int { return pick(Data(42, true)); }" ok)
check_case(param_name_cache "${reflect} ${shape}
    func f(T: Type(widths.Field(x, Int), widths.Field(y, Int)), v: T) -> T { return v; }
    func test() -> Data { return f(Data(1, true)); }" "No matching overload")
check_case(param_type_cache "${reflect} ${shape}
    func f(T: Type(widths.Field(x, Int), widths.Field(x, Bool)), v: T) -> T { return v; }
    func test() -> Data { return f(Data(1, true)); }" "No matching overload")
check_case(param_local "${reflect} ${shape}
    func f(T: Type(widths.Is(Data)), v: T) -> T { return v; }
    func test() -> Data { return f(Data(1, true)); }" ok)
check_case(param_count "${reflect} func f(T: Type(widths.Field(x)), v: T) -> T { return v; }" "Wrong constraint argument count")
check_case(param_missing "${reflect} func f(T: Type(widths.Is), v: T) -> T { return v; }" "Wrong constraint argument count")
check_case(param_name "${reflect} func f(T: Type(widths.Field(Fn(Int), Int)), v: T) -> T { return v; }" "Expected name for widths.Field.key")
check_case(param_duplicate "${reflect} func f(T: Type(widths.Is(Int), widths.Is(Int)), v: T) -> T { return v; }" "Duplicate generic constraint")
check_case(param_short "${reflect} ${shape}
    func f(T: Type(Member(x)), v: T) -> T { return v; }
    func test() -> Data { return f(Data(1, true)); }" ok)

# Prove the imported Member policy actually controls selection, and keep
# compatibility with packages that predate parameterized predicates.
file(READ "${PACKAGE}/rules.e" defaults)
string(REPLACE "return hasField(T, name, expected);" "return false;" deny "${defaults}")
file(WRITE "${root}/inference/rules.e" "${deny}")
set(field_test "${use} ${shape}
    func get(T: Type(Member(x, Int)), v: T) -> Int { return v.x; }
    func test() -> Int { return get(Data(42, true)); }")
check_case(param_override "${field_test}" "No matching overload")
string(FIND "${defaults}" "@comptime func Member(" start)
string(SUBSTRING "${defaults}" 0 ${start} legacy)
file(WRITE "${root}/inference/rules.e" "${legacy}")
check_case(param_legacy "${field_test}" ok)
file(WRITE "${root}/inference/rules.e" "${defaults}")

# All branches bind eagerly. Only the needed predicates run for each type.
set(combined "${reflect} ${shape}
    func pick(T: Type(AnyOf(AllOf(Integer, Not(Unsigned)), widths.Field(x, Int))), v: T) -> T { return v; }")
check_case(group_first "${combined} func f() -> Int { return pick(1); }" ok)
check_case(group_second "${combined} func f() -> Data { return pick(Data(42, true)); }" ok)
check_case(group_none "${combined} func f(v: UInt32) -> UInt32 { return pick(v); }" "No matching overload")
check_case(group_not "${reflect} func pick(T: Type(Not(AnyOf(Integer, Floating))), v: T) -> T { return v; }
    func f() -> Bool { return pick(true); }" ok)
check_case(group_not_reject "${reflect} func pick(T: Type(Not(AnyOf(Integer, Floating))), v: T) -> T { return v; }
    func f() -> Int { return pick(1); }" "No matching overload")
check_case(group_or_short "${reflect} ${shape}
    func g(T: Type(AnyOf(Member(x), widths.BadIndex)), v: T) -> Int { return 42; }
    func f() -> Int { return g(Data(1, true)); }" ok)
check_case(group_and_short "${reflect} ${shape}
    func g(T: Type(Not(AllOf(Integer, widths.BadIndex))), v: T) -> Int { return 42; }
    func f() -> Int { return g(Data(1, true)); }" ok)
check_case(group_error "${reflect} ${shape}
    func g(T: Type(Not(widths.BadIndex)), v: T) -> Int { return 42; }
    func f() -> Int { return g(Data(1, true)); }" "Type argument index out of bounds")
check_case(group_bind "${reflect} func g(T: Type(AnyOf(Integer, widths.Hidden)), v: T) -> T { return v; }" "Unknown type predicate")
check_case(group_duplicate "${use} func g(T: Type(Integer, AllOf(Signed, Integer)), v: T) -> T { return v; }" "Duplicate generic constraint")
check_case(group_signature "${use}
    func g(T: Type(Integer, Signed), v: T) -> T { return v; }
    func g(T: Type(AllOf(Integer, Signed)), v: T) -> T { return v; }" "Duplicate generic signature")
check_case(group_arity "${use} func g(T: Type(Not(Integer, Signed)), v: T) -> T { return v; }" "Not expects exactly one constraint")
check_case(group_empty "${use} func g(T: Type(AnyOf()), v: T) -> T { return v; }" "AnyOf expects at least one constraint")
check_case(group_ambiguous "${use}
    func g(T: Type(AnyOf(Integer, Floating)), v: T) -> T { return v; }
    func g(T: Type(Not(Unsigned)), v: T) -> T { return v; }
    func f() -> Int { return g(42); }" "Ambiguous overload")

# Higher-order rules run in the library, while child lookups stay with the generic.
file(MAKE_DIRECTORY "${root}/logic")
file(WRITE "${root}/logic/rules.e" [=[
    @comptime func keep(rule: Constraint) -> Constraint { return rule; }
    @comptime func Either(T: Type, a: Constraint, b: Constraint) -> Bool {
        let first: Constraint = keep(a);
        if (first(T)) { return true; }
        return b(T);
    }
    @comptime func None(T: Type, rules: Constraint[]) -> Bool {
        let saved: Constraint[] = rules;
        for (item in saved) {
            if (item(T)) { return false; }
        }
        return true;
    }
    @comptime func FieldWhere(T: Type, key: String, rule: Constraint) -> Bool {
        if (!hasField(T, key)) { return false; }
        return rule(fields(T)[0].type);
    }
]=])
set(logic "${reflect} import logic; ${shape}")
check_case(comb_return "${logic}
    func g(T: Type(logic.Either(widths.Field(x, Int), widths.BadIndex)), v: T) -> T { return v; }
    func f() -> Data { return g(Data(1, true)); }" ok)
check_case(comb_pack "${logic}
    func g(T: Type(logic.None(Integer, Floating, Member(x))), v: T) -> T { return v; }
    func f() -> Bool { return g(true); }" ok)
check_case(comb_reject "${logic}
    func g(T: Type(logic.None(Integer, Member(x), widths.BadIndex)), v: T) -> T { return v; }
    func f() -> Data { return g(Data(1, true)); }" "No matching overload")
check_case(comb_other_type "${logic}
    func g(T: Type(logic.FieldWhere(x, AllOf(widths.Word, Signed))), v: T) -> T { return v; }
    func f() -> Data { return g(Data(1, true)); }" ok)
check_case(comb_distinct "${logic}
    func g(T: Type(logic.Either(Integer, Signed), logic.Either(Floating, Unsigned)), v: T) -> T { return v; }
    func f() -> Int { return g(1); }" "No matching overload")

# Replacing an Elite combinator must change selection without rebuilding C++.
string(REPLACE "return !rule(T);" "return rule(T);" inverted "${defaults}")
file(WRITE "${root}/inference/rules.e" "${inverted}")
check_case(comb_policy "${use} func g(T: Type(Not(Integer)), v: T) -> T { return v; }
    func f() -> Int { return g(1); }" ok)
file(WRITE "${root}/inference/rules.e" "${defaults}")

# Generics are available independently of the numeric conversion policy.
check_case(default_constraint "func only(T: Type(Integer), x: T) -> T { return x; }
    func f() -> Bool { return only(true); }" "No matching overload")
check_case(explicit_constraint "func only(T: Type(Integer), x: T) -> T { return x; }
    func f() -> Bool { return only(Bool, true); }" "Unsatisfied constraint")
check_case(strict_after_constraint "func only(T: Type(Integer), x: T) -> T { return x; }
    func f(x: Int) -> Int64 { return only(x); }" "Return type mismatch")
check_case(shared_with_policy "import inference;
    func id(T: Type, x: T) -> T { if (T == Int) { return x + 1; } return x; }
    func main() -> Int { return id(20) + id(Int, 20); }" ok)
check_case(descriptor_callback "func id(T: Type, x: T) -> T { return x; }
    func f() -> Int { let cb: CFn(Int, Int) = id; return cb(42); }" "C function pointer")
check_case(dynamic_extent "struct Buffer(T: Type, n: Int) { let data: [T; n]; }
    func f(n: Int) -> Int { let B = Buffer(Int, n); return 0; }" "compile-time argument required")

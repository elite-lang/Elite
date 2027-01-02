# Exercise the public import path, including the package's Elite policy code.
set(root "${CMAKE_CURRENT_BINARY_DIR}/ownership_cases")
file(MAKE_DIRECTORY "${root}/app")
file(COPY "${PACKAGE}" DESTINATION "${root}")

function(check_case name body expected)
    set(path "${root}/app/${name}.e")
    file(WRITE "${path}" "import ownership;
struct Point { let x: Int; let y: Int; }
func pair(a: mut ref Int, b: ref Int) -> Int { return a + b; }
func main() -> Int {
    let x = 1;
    ${body}
}
")
    check_result("${name}" "${path}" "${expected}")
endfunction()

function(check_result name path expected)
    execute_process(COMMAND "${ELITE}" --check "${path}" RESULT_VARIABLE status ERROR_VARIABLE error)
    if(expected STREQUAL "ok")
        if(NOT status EQUAL 0)
            message(FATAL_ERROR "${name} should compile: ${error}")
        endif()
    elseif(NOT status EQUAL 1 OR NOT error MATCHES "${expected}")
        message(FATAL_ERROR "${name} expected '${expected}', got ${status}: ${error}")
    endif()
endfunction()

check_case(text_move [=[let s = "small"; let v = view(s); let moved := s; return len(v);]=] "conflicting borrow")
check_case(text_subview [=[let s = "longer than 14 bytes"; let v = view(s); let sub = v[1:]; let moved := s; return len(sub);]=] "conflicting borrow")
check_case(text_last_use [=[let s = "small"; let v = view(s); let n = len(v); let moved := s; return n;]=] "ok")

check_case(shared "let a = ref x; let b = ref x; let n = a + b; x = n; return x;" ok)
check_case(raw_pointer "let p = &x; *p = 2; return *p;" ok)
check_case(exclusive "let r = mut ref x; r += 1; return x;" ok)
check_case(reinitialize "let y := x; x = 2; y := x; return y;" ok)
check_case(index "let a = new Int[2]; defer delete[] a; let r = mut ref a[0]; r = x; return a[0];" ok)
check_case(field "let p = Point(1, 2); let r: mut ref Int = mut ref p.x; r += 2; let q := p; return q.x;" ok)
check_case(pointer "let p = new Int(42); let q := p; defer delete q; return *q;" ok)
check_case(destination "let y = 2; let r = ref y; y := x; return r;" "conflicting borrow for y")
check_case(shadow "let r = ref x; if (x == 1) { let x = 3; x = 4; } return r;" ok)
check_case(moved "let y := x; return x;" "use after move for x")
check_case(write "let r = ref x; x = 2; return r;" "conflicting borrow for x")
check_case(read "let r = mut ref x; return x + r;" "conflicting borrow for x")
check_case(overlap "x := x; return x;" "overlapping move")
check_case(shared_write "let r = ref x; r = 2; return x;" "read-only")
check_case(arguments "return pair(mut ref x, ref x);" "conflicting borrow for x")
check_case(mode "return pair(ref x, ref x);" "expected mut ref")
check_case(branch "if (x == 1) { let y := x; } return x;" "inconsistent ownership")
check_case(loop "while (x > 0) { let y := x; } return x;" "inconsistent ownership")
check_case(do_exit "let v = ref x; do { x = 2; } while (false); return v;" "conflicting borrow for x")
check_case(do_continue "let v = ref x; do { x = 2; continue; } while (v > 0); return x;" "conflicting borrow for x")
check_case(for_continue "let v = ref x; for (let i = 0; i < 2; i += v) { x = 2; continue; } return x;" "conflicting borrow for x")
check_case(for_break "let v = ref x; for (let i = 0; i < 2; i += v) { x = 2; break; } return x;" ok)
# The package declares its capability independently of its import name.
file(MAKE_DIRECTORY "${root}/loans")
file(COPY "${PACKAGE}/" DESTINATION "${root}/loans")
configure_file("${PACKAGE}/Ownership.e" "${root}/loans/Ownership.e" COPYONLY)
file(WRITE "${root}/app/renamed.e" "import loans; func main() -> Int { let x = 1; let y := x; return x; }")
check_result(renamed "${root}/app/renamed.e" "use after move for x")
file(READ "${root}/loans/Ownership.e" policy)
string(REPLACE "bind semantic ownership" "bind semantic custom" policy "${policy}")
file(WRITE "${root}/loans/Ownership.e" "${policy}")
check_result(unknown_capability "${root}/app/renamed.e" "unsupported semantic capability custom")
check_case(loop_condition "let view = ref x; while (view > 0) { x = 0; } return x;" "conflicting borrow for x")
check_case(branch_local "if (x == 1) { let p = new Int(2); delete p; } return x;" ok)
check_case(freed "let p = new Int(1); delete p; return *p;" "use after delete for p")
check_case(deferred "let p = new Int(1); defer delete p; let q := p; return *q;" "use after move for p")

# Only paths reaching the same continuation must agree.
check_case(return_move "if (x == 1) { let y := x; return y; } return x;" ok)
check_case(edge_loan "let v = ref x; if (x == 1) { x = 2; } else { let y = v; } return x;" ok)
check_case(edge_conflict "let v = ref x; if (x == 1) { x = 2; } return v;" "conflicting borrow for x")
check_case(loop_exit "let v = ref x; while (v > 0) { x = 2; break; } return x;" ok)
check_case(loop_continue "let v = ref x; while (v > 0) { x = 2; continue; } return x;" "conflicting borrow for x")
check_case(slice_backedge "let a = [1, 2]; let v = a[:]; while (x > 0) { let n = v[0]; a[0] = n; x = 0; } return x;" "conflicting borrow for a")
check_case(slice_exit "let a = [1, 2]; let v = a[:]; while (x > 0) { let n = v[0]; a[0] = n; break; } return x;" ok)
check_case(loop_local "while (x > 0) { let v = ref x; let n = v; x = n - 1; } return x;" ok)
check_case(loop_backedge "while (x > 0) { let n := x; x = n - 1; continue; } return x;" ok)
check_case(return_cleanup "let p = new Int(1); defer delete p; if (x == 1) { let q := p; return *q; } return *p;" "use after move for p")
check_case(break_cleanup "while (x > 0) { let p = new Int(1); defer delete p; let q := p; break; } return x;" "use after move for p")
check_case(continue_cleanup "while (x > 0) { let p = new Int(1); defer delete p; let q := p; continue; } return x;" "use after move for p")
check_case(slice_branch "let a = [1, 2]; let b = a[:]; if (x == 1) { a[0] = 3; } else { return b[0]; } return a[0];" ok)

# Both directions use the same fixtures. Only the middle module imports the rules.
file(WRITE "${root}/app/checked.e" "import ownership;
func get(n: ref Int) -> Int { return n; }
func inc(n: mut ref Int) -> Int { n += 1; return n; }
func both(a: mut ref Int, b: ref Int) -> Int { return a + b; }
")
file(WRITE "${root}/app/legacy.e" "func inc(p: *Int) -> Int { *p = *p + 1; return *p; }
func get(p: *const Int) -> Int { return *p; }
func escape(p: *Int) -> *Int { return p; }
func release(p: *Int) -> Int { delete p; return 0; }
func copy(p: *Int) -> Int { let q = p; return *q; }
func external(p: *Int) -> Int;
func add(n: Int) -> Int { return n + 1; }
func both(a: *Int, b: *const Int) -> Int { return *a + *b; }
")

function(boundary name imports body expected)
    set(path "${root}/app/${name}.e")
    file(WRITE "${path}" "${imports}
func main() -> Int {
    let x = 41;
    ${body}
}
")
    check_result("${name}" "${path}" "${expected}")
endfunction()

set(plain "import checked;")
set(managed "import ownership; import legacy;")
boundary(implicit "${plain}" "checked.inc(x); return checked.get(x);" ok)
boundary(temporary "${plain}" "return checked.get(40 + 2);" ok)
boundary(named "${plain}" "let y = 1; return checked.both(b: y, a: x);" ok)
boundary(alias "${plain}" "return checked.both(x, x);" "conflicting borrow for x")
boundary(alias_named "${plain}" "return checked.both(b: x, a: x);" "conflicting borrow for x")
boundary(constant "${plain}" "return checked.inc(1);" "Expected writable storage")
boundary(nested "${plain}" "return checked.both(x, checked.inc(x));" "conflicting borrow for x")
boundary(plain_scope "${plain}" "let ref = x; return checked.get(ref);" ok)
boundary(implicit_syntax "${plain}" "let y := x; return y;" "unexpected input")
boundary(no_transitive_rules "${plain}" "return owned();" "Unknown function")
boundary(by_value "${managed}" "let v = ref x; return legacy.add(v);" ok)
boundary(pointer_call "${managed}" "legacy.inc(mut ref x); return legacy.get(ref x);" ok)
boundary(reborrow "${managed}" "let v = mut ref x; legacy.inc(mut ref v); return x;" ok)
boundary(reborrow_alias "${managed}" "let v = mut ref x; return legacy.both(mut ref v, ref x);" "conflicting borrow for x")
boundary(readonly "${managed}" "return legacy.inc(ref x);" "Argument type mismatch")
boundary(escape "${managed}" "let p = legacy.escape(mut ref x); return *p;" "cannot prove non-escaping pointer")
boundary(release "${managed}" "return legacy.release(mut ref x);" "cannot prove non-escaping pointer")
boundary(copy "${managed}" "return legacy.copy(mut ref x);" "cannot prove non-escaping pointer")
boundary(external "${managed}" "return legacy.external(mut ref x);" "Cannot verify pointer lifetime")
boundary(existing_loan "${managed}" "let view = ref x; legacy.inc(mut ref x); return view;" "conflicting borrow for x")
boundary(moved_legacy "${managed}" "let next := x; return legacy.add(x);" "use after move for x")

check_case(slice_last_use "let a = new Int[2]; let b = a[:]; b[1] = 42; let n = a[1]; delete[] a; return n;" ok)
check_case(slice_drop "let a = new Int[2]; let b = a[:]; delete[] a; return b[0];" "conflicting borrow")
check_case(slice_move "let a = [1, 2]; let b = a[:]; let c := a; return len(b);" "conflicting borrow")
check_case(slice_nested "let a = [1, 2]; let b = a[:]; let c = b[1:]; a[1] = 0; return c[0];" "conflicting borrow")
check_case(slice_reborrow "let a = [1, 2]; let b = a[:]; let r = mut ref b[0]; r = 42; return a[0];" ok)
check_case(slice_string "let s = \"abc\"; return len(s[1:]);" ok)

# Overload selection must preserve the original storage for borrow checking.
file(WRITE "${root}/app/overloaded.e" [=[
import ownership;
func change(x: mut ref Int) -> Int { x += 1; return x; }
func change(x: Bool) -> Int { return 0; }
]=])
boundary(overloaded_implicit "import overloaded;" "overloaded.change(x); return x;" ok)
boundary(overloaded_temporary "import overloaded;" "return overloaded.change(1);" "Expected writable storage")
set(overloads "import ownership; import overloaded;")
boundary(overloaded_slice "${overloads}" "let a = [1, x]; let v = a[1:]; overloaded.change(mut ref v[0]); return a[1];" ok)
boundary(overloaded_alias "${overloads}" "let v = ref x; overloaded.change(mut ref x); return v;" "conflicting borrow for x")

# Managed moves keep the same loan and use-after-move checks as plain records.
set(managedBox "import ownership;
lifecycle @drop = onScopeExit(exclusive, 0);
struct Box(T: Type) { let value: T; }
@drop func releaseBox(b: Box(Int)) -> Void {}")
boundary(managed_use "${managedBox}" "let a = Box(Int)(x); let b := a; return a.value;" "use after move for a")
boundary(managed_loan "${managedBox}" "let a = Box(Int)(x); let r = ref a; let b := a; return r.value;" "conflicting borrow for a")
boundary(managed_self "${managedBox}" "let a = Box(Int)(x); a := a; return 0;" "overlapping move")
boundary(managed_branch "${managedBox}" "let a = Box(Int)(x); if (x > 0) { let b := a; } return a.value;" "inconsistent ownership")
boundary(managed_restore "${managedBox}" "let a = Box(Int)(x); { let b := a; a = Box(Int)(b.value); } return a.value;" ok)

set(managedSlots "${managedBox}
struct Slot { let item: Box(Int); }")
boundary(moved_parent "${managedSlots}" "let a = Slot(Box(x)); let b := a; a.item = Box(0); return 0;" "use after move for a")
boundary(borrowed_parent "${managedSlots}" "let a = Slot(Box(x)); let r = ref a; a.item = Box(0); return r.item.value;" "conflicting borrow for a")
boundary(noncopyable_field "${managedSlots}" "let a = Slot(Box(x)); a.item = a.item; return 0;" "requires onBindingCopied")
boundary(moved_element "${managedSlots}" "let a = [Box(x)]; let b = Box(1); a[0] := b; return b.value;" "use after move for b")
boundary(replace_after_move "${managedSlots}" "let a = Slot(Box(x)); let b := a; let old = replace(a.item, Box(0)); return 0;" "use after move for a")
boundary(replace_borrowed "${managedSlots}" "let a = Slot(Box(x)); let r = ref a; replace(a.item, Box(0)); return r.item.value;" "conflicting borrow for a")
boundary(replace_alias "${managedSlots}" "let a = Slot(Box(x)); replace(a.item, a.item); return 0;" "requires onBindingCopied")
boundary(replace_wrong_type "${managedSlots}" "let a = Slot(Box(x)); replace(a.item, Box(true)); return 0;" "Replacement type mismatch")
boundary(replace_shadow "${managedSlots}
func replace(n: Int) -> Int { return n; }" "return replace(x);" ok)
boundary(borrowed_parameter "${managedSlots}
func change(a: Slot) -> Void { a.item = Box(1); }" "return 0;" "owned local storage|read-only access")

# Replacing the rule in the copied Elite package must change the decision.
file(READ "${root}/ownership/check.e" rules)
string(REPLACE "func moveOut(s: Int) -> Int {" "func moveOut(s: Int) -> Int { if (s == 0) { return -3; }" rules "${rules}")
file(WRITE "${root}/ownership/check.e" "${rules}")
check_case(custom_policy "let y := x; return y;" "conflicting borrow for x")

# The framework delegates merge policy to Elite as well as individual accesses.
string(REPLACE "func joinOwner(a: Int, b: Int) -> Int {" "func joinOwner(a: Int, b: Int) -> Int { if (a == b) { return -8; }" rules "${rules}")
file(WRITE "${root}/ownership/check.e" "${rules}")
check_case(custom_join "if (x == 1) { x = 3; } return x;" "inconsistent ownership across paths for x")

file(WRITE "${root}/app/plain.e" "// import ownership;
func main() -> Int { let x = 1; let y := x; return y; }
")
execute_process(COMMAND "${ELITE}" --check "${root}/app/plain.e" RESULT_VARIABLE status ERROR_VARIABLE error)
if(NOT status EQUAL 1 OR NOT error MATCHES "unexpected input")
    message(FATAL_ERROR "Ownership syntax must require an actual import: ${error}")
endif()

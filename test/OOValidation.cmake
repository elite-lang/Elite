set(root "${CMAKE_CURRENT_BINARY_DIR}/oo-validation")
if(DRIVER)
    set(root "${CMAKE_CURRENT_BINARY_DIR}/bootstrap/oo-validation")
endif()
file(MAKE_DIRECTORY "${root}/library/oo")
file(COPY "${SOURCE}/library/oo.sdf3" DESTINATION "${root}/library")
file(COPY "${SOURCE}/library/oo/views.e" DESTINATION "${root}/library/oo")
set(imports "import syntax library.oo;\nimport library.oo.views;\n")

function(reject pattern program)
    file(WRITE "${root}/invalid.e" "${imports}${program}")
    execute_process(COMMAND "${ELITE}" --check "${root}/invalid.e" RESULT_VARIABLE status ERROR_VARIABLE error)
    if(NOT status STREQUAL "1" OR NOT error MATCHES "${pattern}")
        message(FATAL_ERROR "${program} expected ${pattern}, got ${status} ${error}")
    endif()
endfunction()
set(contract "interface I { func get() -> Int; } ")
set(base "class A { func get() -> Int { return 0; } } ")
reject("Missing method" "${contract} class A implements I {}")
reject("Interface signature mismatch" "${contract} class A implements I { func get(x: Int) -> Int { return x; } }")
reject("Missing @override" "${base} class B extends A { func get() -> Int { return 1; } }")
reject("Nothing to override" "class A { @override func get() -> Int { return 1; } }")
reject("Override signature mismatch" "${base} class B extends A { @override func get() -> Bool { return true; } }")
reject("Inheritance cycle" "class B extends A {} class A extends B {}")
reject("Expected base class" "${contract} class A extends I {}")
reject("Expected interface" "${base} class B implements A {}")
reject("Duplicate interface" "${contract} class A implements I, I {}")
reject("Invalid method body" "interface I { func get() -> Int { return 1; } }")
reject("Return type mismatch" "${contract} ${base} func bad() -> I { return A(); }")
reject("Expected member access" "class Bad { func bad() -> Void { delete self; } }")
reject("Unknown method" "${contract} func bad(x: I) -> Int { return x.missing(); }")

reject("No superclass: A" "class A { func get() -> Int { return super.get(); } }")
reject("Unknown method: A.absent" "class A { func get() -> Int { return self.absent(); } }")
reject("Unknown OO type: Missing" "class C extends Missing {}")
reject("Unknown OO type: Absent" "class C implements Absent {}")
reject("Inheritance cycle" "class A extends B {} class B extends C {} class C extends A {}")
reject("Invalid method parameter" "class Bad { func get(self: Int) -> Int { return 1; } }")
reject("Unsupported method modifier" "class Bad { @public func get() -> Int { return 1; } }")
reject("Interface signature mismatch" "interface I { func f(x: Fn(Int, Int)) -> Int; } class C implements I { func f(x: Fn(Bool, Int)) -> Int { return 0; } }")
reject("Invalid or duplicate field" "class A { let x: Int; } class B extends A { let x: Int; }")
reject("Invalid or duplicate field" "${base} class B extends A { let get: Int; }")
reject("Duplicate member" "class A { let x: Int; func x() -> Int { return 1; } }")
reject("Duplicate member" "${base} class B extends A { @override func get() -> Int { return 2; } @override func get() -> Int { return 3; } }")
reject("Duplicate OO type: A" "${base} interface A {}")
reject("Expected member access on super" "class A { func bad() -> Int { return super; } }")

reject("Unknown field" "class A { let n: Int; } func bad() -> Int { let a = A(1); return a.n; }")

file(COPY "${SOURCE}/library/inference" DESTINATION "${root}")
reject("No matching overload" "import inference; ${contract} ${base}
    func read(T: Type(Implements(I)), x: T) -> Int { return 1; }
    func test() -> Int { return read(A()); }")
reject("No matching overload" "import inference; ${base}
    func read(T: Type(Method(get, Fn(Bool))), x: T) -> Int { return 1; }
    func test() -> Int { return read(A()); }")
reject("No matching overload" "import inference; ${base}
    func read(T: Type(Implements(A)), x: T) -> Int { return 1; }
    func test() -> Int { return read(A()); }")
file(WRITE "${root}/traits.e" [=[
@comptime func Wrong(T: Type) -> Bool { return hasMethod(T, "get", Fn(Bool)); }
]=])
reject("No matching overload" "import inference; import traits; ${base}
    func read(T: Type(traits.Wrong), x: T) -> Int { return 1; }
    func test() -> Int { return read(A()); }")

set(imports "import syntax library.oo;\n")
reject("Unknown package: library.oo.views" "class MissingViews {}")

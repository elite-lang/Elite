set(root "${CMAKE_CURRENT_BINARY_DIR}/oo-views")
file(MAKE_DIRECTORY "${root}/library/oo")
file(COPY "${SOURCE}/library/oo.sdf3" DESTINATION "${root}/library")
file(COPY "${SOURCE}/library/oo/views.e" DESTINATION "${root}/library/oo")
set(imports "import syntax library.oo;\nimport library.oo.views;\n")

function(check file expected)
    execute_process(COMMAND "${ELITE}" --run "${file}" RESULT_VARIABLE status ERROR_VARIABLE error)
    if(NOT status STREQUAL expected)
        message(FATAL_ERROR "${file} returned ${status}, expected ${expected}. ${error}")
    endif()
endfunction()
check("${SOURCE}/examples/oo/interfaces.e" 42)

file(WRITE "${root}/shapes.e" "${imports}" [=[
interface Shape { func area() -> Int; }
interface Scale { func scale(by: Int) -> Void; }
class Square extends Rectangle implements Scale, Shape {
    @override func area() -> Int { return super.area() + 1; }
    func scale(by: Int) -> Void { self.size = self.size * by; }
}
class Special extends Square {
    @override func area() -> Int { return super.area() + 2; }
}
class Rectangle implements Shape {
    let size: Int;
    func area() -> Int { return self.size * self.size; }
}
class Holder { let item: Shape; func stored() -> Int { return self.item.area(); } }
class Fixed implements Shape { func area() -> Int { return 3; } }
func build() -> Shape { return Special(3); }
func measure(x: Shape) -> Int { return x.area(); }
]=])
file(WRITE "${root}/app.e" [=[
import shapes;
func main() -> Int {
    let a = Special(3);
    if (Holder(build()).stored() != 12) { return 2; }
    if (Special(3).area() != 12) { return 3; }
    let b: Scale = a;
    let c: Shape = a;
    let d = build();
    let e = d;
    d = Fixed();
    b.scale(2);
    if (measure(e) != 12 || measure(a) != 39) { return 1; }
    return c.area() + d.area();
}
]=])
check("${root}/app.e" 42)

# A typed interface argument selects the overload statically. The chosen
# body still dispatches through the concrete override after a sibling mutates it.
file(WRITE "${root}/overload.e" [=[
import shapes;
func score(v: Shape) -> Int { return v.area(); }
func score(n: Int) -> Int { return n * 3; }
func main() -> Int {
    let item = Special(3);
    let view: Shape = item;
    let writer: Scale = item;
    writer.scale(2);
    return score(view) + score(1);
}
]=])
check("${root}/overload.e" 42)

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

# A projected view skips unrelated slots and preserves parameter order.
file(WRITE "${root}/slots.e" "${imports}" [=[
interface Calculator {
    func subtract(a: Int, b: Int) -> Int;
    func base() -> Int;
}
class Offset implements Calculator {
    let offset: Int;
    func extra() -> Int { return 0; }
    func base() -> Int { return self.offset; }
    func subtract(a: Int, b: Int) -> Int { return a - b; }
}
func main() -> Int {
    let view: Calculator = Offset(2);
    return view.subtract(49, 9) + view.base();
}
]=])
check("${root}/slots.e" 42)

file(WRITE "${root}/dispatch.e" "${imports}" [=[
class Base {
    func value() -> Int { return 40; }
    func add(x: Int, y: Int) -> Int { return x + y; }
}
class Child extends Base {
    @override func value() -> Int { return self.add(super.value(), self.delta()); }
    func delta() -> Int { return 2; }
}
func main() -> Int { let c = Child(); return c.value(); }
]=])
check("${root}/dispatch.e" 42)

reject("No superclass: A" "class A { func get() -> Int { return super.get(); } }")
reject("Unknown method: A.absent" "class A { func get() -> Int { return self.absent(); } }")

# Inherited self calls start at the leaf. super skips a parent without an override.
file(WRITE "${root}/lookup.e" "${imports}" [=[
class Root {
    func value() -> Int { return 40; }
    func read() -> Int { return self.value(); }
}
class Middle extends Root {}
class Leaf extends Middle {
    @override func value() -> Int { return super.value() + 2; }
}
func main() -> Int { let leaf = Leaf(); return leaf.read(); }
]=])
check("${root}/lookup.e" 42)
# The nominal constraint and the method signature are independent.
file(COPY "${SOURCE}/library/inference" DESTINATION "${root}")
file(WRITE "${root}/generic.e" "${imports}" [=[
import inference;
interface Readable { func value() -> Int; }
class Counter implements Readable {
    let n: Int;
    func value() -> Int { return self.n; }
}
func read(T: Type(Implements(Readable), Method(value, Fn(Int))), x: T) -> Int {
    return x.value();
}
func main() -> Int {
    let counter = Counter(21);
    let view: Readable = counter;
    return read(counter) + read(view);
}
]=])
check("${root}/generic.e" 42)
reject("No matching overload" "import inference; ${contract} ${base}
    func read(T: Type(Implements(I)), x: T) -> Int { return 1; }
    func test() -> Int { return read(A()); }")
reject("No matching overload" "import inference; ${base}
    func read(T: Type(Method(get, Fn(Bool))), x: T) -> Int { return 1; }
    func test() -> Int { return read(A()); }")
reject("No matching overload" "import inference; ${base}
    func read(T: Type(Implements(A)), x: T) -> Int { return 1; }
    func test() -> Int { return read(A()); }")

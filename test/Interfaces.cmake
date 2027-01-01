set(root "${CMAKE_CURRENT_BINARY_DIR}/oo-views")
if(DRIVER)
    set(root "${CMAKE_CURRENT_BINARY_DIR}/bootstrap/oo-views")
endif()
file(MAKE_DIRECTORY "${root}/library/oo")
file(COPY "${SOURCE}/library/oo.sdf3" DESTINATION "${root}/library")
file(COPY "${SOURCE}/library/oo/views.e" DESTINATION "${root}/library/oo")
set(imports "import syntax library.oo;\nimport library.oo.views;\n")

function(check file expected)
    if(DRIVER)
        execute_process(COMMAND "${DRIVER}" --build "${SOURCE}/src/Parser/Elite.sdf3" "${file}" -o "${root}/program"
            RESULT_VARIABLE build ERROR_VARIABLE error)
        if(NOT build STREQUAL "0")
            message(FATAL_ERROR "${file} failed to build. ${error}")
        endif()
        execute_process(COMMAND "${root}/program" RESULT_VARIABLE status ERROR_VARIABLE error)
    else()
        execute_process(COMMAND "${ELITE}" --run "${file}" RESULT_VARIABLE status ERROR_VARIABLE error)
    endif()
    if(NOT status STREQUAL expected)
        message(FATAL_ERROR "${file} returned ${status}, expected ${expected}. ${error}")
    endif()
endfunction()
if(DRIVER)
    execute_process(COMMAND "${DRIVER}" --ast "${SOURCE}/src/Parser/Elite.sdf3" "${SOURCE}/examples/oo/interfaces.e"
        RESULT_VARIABLE status OUTPUT_VARIABLE ast ERROR_VARIABLE error)
    if(NOT status STREQUAL "0" OR NOT ast MATCHES "OOClassDecl" OR NOT ast MATCHES "OOInterfaceDecl")
        message(FATAL_ERROR "Cannot parse OO declarations. ${error}")
    endif()
endif()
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
file(WRITE "${root}/traits.e" [=[
@comptime func Readable(T: Type) -> Bool { return hasMethod(T, "value", Fn(Int)); }
]=])
file(WRITE "${root}/generic.e" "${imports}" [=[
import traits;
import inference;
interface Readable { func value() -> Int; }
class Counter implements Readable {
    let n: Int;
    func value() -> Int { return self.n; }
}
func read(T: Type(Implements(Readable), Method(value, Fn(Int)), traits.Readable), x: T) -> Int {
    return x.value();
}
func main() -> Int {
    let counter = Counter(21);
    let view: Readable = counter;
    return read(counter) + read(view);
}
]=])
check("${root}/generic.e" 42)

# Name sorting visits A before its ancestors. Parameter names are not part of a signature.
file(WRITE "${root}/ordered.e" "${imports}" [=[
class A extends B implements I {
    @override func get(n: Int) -> Int { return super.get(n) + 1; }
}
class B extends C {}
class C { func get(value: Int) -> Int { return value; } }
interface I { func get(arg: Int) -> Int; }
func main() -> Int { let x: I = A(); return x.get(41); }
]=])
check("${root}/ordered.e" 42)

# Preserve source field order and inherited defaults even though method
# closures are ordered by name. Both interface and parent views share state.
file(WRITE "${root}/defaults.e" "${imports}" [=[
interface Reader { func read() -> Int; }
class Base implements Reader {
    let z: Int;
    let a: Int = 3;
    func read() -> Int { return self.z * 10 + self.a; }
}
class Child extends Base implements Reader {
    let delta: Int = 1;
    @override func read() -> Int { return super.read() - self.delta; }
}
func main() -> Int {
    let item = Child(4);
    let base: Base = item;
    let view: Reader = base;
    if (Child(2, 8, 3).read() != 25) { return 0; }
    return view.read();
}
]=])
check("${root}/defaults.e" 42)

# A returned view must outlive the containing object across reassignment,
# loop exits and reuse of released instances.
file(WRITE "${root}/lifetime.e" "${imports}" [=[
interface Read { func get() -> Int; }
class Counter implements Read {
    let n: Int = 0;
    let enabled: Bool = true;
    func get() -> Int { if (self.enabled) { return self.n; } return 0; }
    func advance() -> Void { self.n = self.n + 1; }
}
class Box {
    let item: Read;
    func get() -> Read { return self.item; }
}
func make() -> Read {
    let result = Counter(enabled: true, n: 41);
    result.advance();
    return result;
}
func main() -> Int {
    let a = Counter(1);
    let box = Box(make());
    let copy = box.get();
    box = Box(a);
    let n = 0;
    while (n < 1000) {
        let other = Counter(n);
        n++;
        if (n < 100) { continue; }
        if (n > 900) { break; }
        box = Box(other);
    }
    return copy.get();
}
]=])
check("${root}/lifetime.e" 42)

# This case additionally requires the Variant and Result expanders.
if(DRIVER)
    return()
endif()
file(WRITE "${root}/combined.e" "${imports}" [=[
import syntax library.variant;
import syntax library.result;
specialize Number = std.Result(Int, String);
variant Choice { Some(n: Int), None }
class Reader {
    func read(x: Choice) -> Number {
        let n = okNumber(match x { Choice.Some(v) => v, Choice.None => 0 })?;
        return okNumber(n);
    }
}
func main() -> Int {
    let reader = Reader();
    let result = reader.read(Choice.Some(42));
    return result.valueOr(0);
}
]=])
check("${root}/combined.e" 42)

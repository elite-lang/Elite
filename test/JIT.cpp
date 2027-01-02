#include "Elite/JIT/JIT.h"
#include "Parser/EliteGrammar.h"
#include "Translater/IRTranslate.h"
#include "Elite/CodeGen/CFunction.h"
#include <zeroerr.h>

namespace {
using namespace Elite;

TEST_CASE("Native instruction declarations pass inputs and return a register") {
#if defined(__x86_64__) || defined(__i386__)
    auto source = R"(
        @intrinsic("x86.pause") func relax() -> Void;
        @intrinsic("x86.rdtsc") func ticks() -> UInt64;
        @asm("x86:mov $0, $1\nadd $0, $2") func sum(a: Int, b: Int) -> Int;
        func main() -> Int { relax(); ticks(); return sum(20, 22); }
    )";
#elif defined(__aarch64__) || defined(__arm__)
    auto source = R"(
        @intrinsic("arm.yield") func relax() -> Void;
        @asm("arm:add $0, $1, $2") func sum(a: Int, b: Int) -> Int;
        func main() -> Int { relax(); return sum(20, 22); }
    )";
#elif defined(__riscv)
    auto source = R"(
        @intrinsic("riscv.fence") func barrier() -> Void;
        @asm("riscv:add $0, $1, $2") func sum(a: Int, b: Int) -> Int;
        func main() -> Int { barrier(); return sum(20, 22); }
    )";
#endif
#if defined(__x86_64__) || defined(__i386__) || defined(__aarch64__) || defined(__arm__) || defined(__riscv)
    auto syntax = AST::Program(Sdf::eliteParser().parse(source));
    IR::IRContext ctx;
    JIT::Engine jit(Translater::IRTranslate{}.translate(ctx, syntax, "native"));
    CHECK_EQ(jit.run(), 42);
    std::string invalid = source;
    auto begin = invalid.find(':', invalid.find("@asm")) + 1;
    invalid.replace(begin, invalid.find('"', begin) - begin, "badmnemonic $0");
    auto bad = AST::Program(Sdf::eliteParser().parse(invalid));
    IR::IRContext other;
    JIT::Engine broken(Translater::IRTranslate{}.translate(other, bad, "invalid"));
    CHECK_THROWS(broken.run());
#endif
}

TEST_CASE("Invalid builtin declarations fail before LLVM lowering") {
    auto parser = Sdf::eliteParser();
    auto check = [&](const char* source) {
        IR::IRContext ctx;
        Translater::IRTranslate{}.translate(ctx, AST::Program(parser.parse(source)), "invalid");
        return true;
    };
    CHECK_THROWS(check(R"(@intrinsic("unknown") func bad() -> Void;)"));
    CHECK_THROWS(check(R"(@intrinsic("popcount") func bad(x: Int) -> Float;)"));
    CHECK_THROWS(check(R"(@intrinsic("bswap") func bad(x: UInt8) -> UInt8;)"));
    CHECK_THROWS(check(R"(@intrinsic("clz") func bad(x: Int) -> Int { return x; })"));
    CHECK_THROWS(check(R"(@asm("unknown:nop") func bad() -> Void;)"));
    CHECK_THROWS(check(R"(@intrinsic("riscv.rdcycle") func bad() -> Int;)"));
    CHECK_THROWS(check(R"(@intrinsic("riscv.wfi") func bad(x: Int) -> Void;)"));
#if !defined(__riscv)
    CHECK_THROWS(check(R"(@asm("riscv:nop") func bad() -> Void;)"));
#else
    CHECK(check(R"(@intrinsic("riscv.wfi") func waitForInterrupt() -> Void;)"));
#if __riscv_xlen == 64
    CHECK(check(R"(@intrinsic("riscv.rdcycle") func ticks() -> UInt64;)"));
#else
    CHECK(check(R"(@intrinsic("riscv.rdcycle") func ticks() -> UInt32;)"));
#endif
#endif
    CHECK_THROWS(check(R"(@asm("x86:mov $0, $2") func bad(x: Int) -> Int;)"));
    CHECK_THROWS(check(R"(@asm("arm:add $0, $1, $2") func bad(x: Int) -> Int;)"));
}

TEST_CASE("Loop assignments replace owned closures without invalidating older copies") {
    auto parser = Sdf::eliteParser();
    auto syntax = AST::Program(parser.parse(R"(
        func wrap(f: Fn(Int, Int)) -> Fn(Int, Int) { return (x: Int) => f(x) + 1; }
        func make(n: Int) -> Fn(Int, Int) { return wrap((x: Int) => n + x); }
        func main() -> Int {
            let f = make(1);
            let i = 0;
            while (i < 10000) {
                let old = f;
                f = make(i);
                if (i > 0 && old(0) != i) { return 0; }
                i = i + 1;
            }
            return f(0) - 9958;
        }
    )"));
    IR::IRContext ctx;
    JIT::Engine jit(Translater::IRTranslate{}.translate(ctx, syntax, "replace"));
    CHECK_EQ(jit.run(), 42);
}

TEST_CASE("Large closures own captured functions through copies and reassignment") {
    auto parser = Sdf::eliteParser();
    auto syntax = AST::Program(parser.parse(R"(
        func make(a: [Int; 17]) -> Fn(Int, Int) {
            return (x: Int) => a[16] + x;
        }
        func twice(f: Fn(Int, Int)) -> Fn(Int, Int) {
            return (x: Int) => f(f(x));
        }
        func main() -> Int {
            let a: [Int; 17] = [0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,10];
            let f = twice(make(a));
            let copy = f;
            a[16] = 1;
            f = twice(make(a));
            copy = copy;
            return copy(f(20));
        }
    )"));
    IR::IRContext ctx;
    JIT::Engine jit(Translater::IRTranslate{}.translate(ctx, syntax, "large"));
    CHECK_EQ(jit.run(), 42);
}

TEST_CASE("Closure ownership survives deferred deletion and early returns") {
    auto parser = Sdf::eliteParser();
    auto syntax = AST::Program(parser.parse(R"(
        struct Box { let f: Fn(Int, Int); }
        func wrap(f: Fn(Int, Int)) -> Fn(Int, Int) {
            return (x: Int) => f(x) + 1;
        }
        func choose(n: Int) -> Fn(Int, Int) {
            let boxes = new Box[2];
            defer delete[] boxes;
            boxes[0] = Box(wrap((x: Int) => x + n));
            if (n == 40) { return boxes[0].f; }
            let other = wrap(boxes[0].f);
            return other;
        }
        func main() -> Int { return choose(40)(1) + choose(0)(0) - 2; }
    )"));
    IR::IRContext ctx;
    JIT::Engine jit(Translater::IRTranslate{}.translate(ctx, syntax, "cleanup"));
    CHECK_EQ(jit.run(), 42);
}

TEST_CASE("Returned closures snapshot locals and survive copies and higher order calls") {
    auto parser = Sdf::eliteParser();
    auto syntax = AST::Program(parser.parse(R"(
        func make(n: Int) -> Fn(Int, Int) {
            let offset = n + 1;
            let f: Fn(Int, Int) = (x: Int) => n + offset + x;
            offset = 100;
            return f;
        }
        func inc(x: Int) -> Int { return x + 1; }
        func apply(f: Fn(Int, Int), x: Int) -> Int { return f(x); }
        func main() -> Int {
            let a = make(5);
            let copy = a;
            a = make(10);
            return apply(copy, 2) + a(3) + apply(inc, 4);
        }
    )"));
    IR::IRContext ctx;
    JIT::Engine jit(Translater::IRTranslate{}.translate(ctx, syntax, "snapshots"));
    CHECK_EQ(jit.run(), 42);
}

TEST_CASE("Nested returned closures forward captures through intermediate lambdas") {
    auto parser = Sdf::eliteParser();
    auto syntax = AST::Program(parser.parse(R"(
        func curry(a: Int) -> Fn(Int, Fn(Int, Int)) {
            return (b: Int) => (c: Int) => a + b + c;
        }
        func main() -> Int { return curry(10)(12)(20); }
    )"));
    IR::IRContext ctx;
    JIT::Engine jit(Translater::IRTranslate{}.translate(ctx, syntax, "nested"));
    CHECK_EQ(jit.run(), 42);
}

TEST_CASE("JIT matches enum fields, nested expressions and terminating blocks") {
    auto parser = Sdf::eliteParser();
    auto syntax = AST::Program(parser.parse(R"(
        struct Box { let color: Color = Color.Red; }
        enum Color { Red, Green, Blue, }
        func score(b: Box) -> Int {
            match b.color {
                Color.Red => { return 1; },
                Color.Green => { return match b.color == Color.Green { true => 40, false => 0 }; },
                _ => { return 2; },
            }
        }
        func main() -> Int {
            let items: [Int; 1] = [0];
            let n = score(Box(Color.Blue));
            return match score(Box()) {
                1 => score(Box(Color.Green)) + n,
                _ => items[n],
            };
        }
    )"));
    IR::IRContext ctx;
    JIT::Engine jit(Translater::IRTranslate{}.translate(ctx, syntax, "colors"));
    CHECK_EQ(jit.run(), 42);
}

TEST_CASE("JIT executes trusted LLVM assembly and checks the entry ABI") {
    JIT::Engine jit(R"(
        declare i32 @abs(i32)
        define i32 @main() {
            %x = call i32 @abs(i32 -42)
            ret i32 %x
        }
        define double @twice(double %x) {
            %y = fadd double %x, %x
            ret double %y
        }
        define void @write_result(ptr %p) {
            store i32 73, ptr %p
            ret void
        }
    )");
    CHECK_EQ(jit.run(), 42);
    CHECK_EQ(jit.run<double>("twice", 1.25), 2.5);
    CHECK_EQ(jit.run<double>("twice", -3.0), -6.0);
    std::int32_t out = 0;
    jit.run<void>("write_result", &out);
    CHECK_EQ(out, 73);
    CHECK_THROWS(jit.run("abs", 1));
    CHECK_THROWS(jit.run("missing"));
    CHECK_THROWS(jit.run("twice", 1.0));
    CHECK_THROWS(jit.run<double>("twice", 1));
    CHECK_THROWS(jit.run("main", 1));
}

TEST_CASE("JIT lowers and executes typed Elite IR") {
    IR::IRContext ctx;
    IR::IRBuilder ir(ctx);
    const auto& owner = ctx.create<IR::ModuleSymbol>({}, "jit");
    const auto& i64 = ir.types.integer(64);
    CodeGen::CFunction fn(ctx, owner, "square", i64, {{"x", i64}});
    const auto& x = fn.argument(0);
    const auto& square = ir.binary(IR::BinaryOp::Multiply, x, x);
    const auto& body = fn.define({&fn.ret(square)});
    JIT::Engine jit(ctx.create<IR::Module>({}, owner, IR::Declarations{&body}));
    CHECK_EQ(jit.run<std::int64_t>("square", std::int64_t{100000}), 10000000000LL);
}

TEST_CASE("JIT rejects malformed assembly and invalid SSA") {
    CHECK_THROWS((JIT::Engine("bad input"), true));
    CHECK_THROWS((JIT::Engine("define i32 @main() { %x = add i32 %x, 1 ret i32 %x }"), true));
}

TEST_CASE("JIT executes parsed records, named constructors and nested field updates") {
    auto parser = Sdf::eliteParser();
    auto syntax = AST::Program(parser.parse(R"(
        struct Point { let x: Int; let y: Int; }
        struct Row { let tag: Byte = 1; let points: [Point; 2]; }
        func point(x: Int) -> Point { return Point(y: 2, x: x); }
        func sum(p: Point) -> Int { return p.x + p.y; }
        func read(i: Int) -> Int {
            let row = Row(points: [point(10), point(20)]);
            row.points[i].x = row.points[i].x + point(5).x;
            return sum(row.points[i]);
        }
        func main() -> Int { return read(0) + read(1); }
    )"));
    IR::IRContext ctx;
    const auto& module = Translater::IRTranslate{}.translate(ctx, syntax, "records");
    JIT::Engine jit(module);
    CHECK_EQ(jit.run("read", 0), 17);
    CHECK_EQ(jit.run("read", 1), 27);
    CHECK_EQ(jit.run(), 44);
}

TEST_CASE("JIT preserves struct return values while eliding copies") {
    auto parser = Sdf::eliteParser();
    auto run = [&](const char* source) {
        auto syntax = AST::Program(parser.parse(source));
        IR::IRContext ctx;
        JIT::Engine jit(Translater::IRTranslate{}.translate(ctx, syntax, "returns"));
        return jit.run();
    };
    CHECK_EQ(run(R"(
        struct Point { let x: Int; let y: Int; }
        func make(n: Int) -> Point { let p = Point(n, n + 1); return p; }
        func pass(p: Point) -> Int { return p.x + p.y; }
        func main() -> Int {
            let q = make(10);
            let r = q;
            q.x = 1;
            return pass(r) + make(3).x;
        }
    )"), 24);
    CHECK_EQ(run(R"(
        struct Big { let a: Int; let b: Int; let c: Int; let d: Int; let e: Int; }
        func make(n: Int) -> Big { let v = Big(n, n + 1, n + 2, n + 3, n + 4); return v; }
        func wrap(n: Int) -> Big { return make(n); }
        func id(v: Big) -> Big { return v; }
        func pick(flag: Bool) -> Big {
            let x = Big(1, 1, 1, 1, 1);
            let y = Big(2, 2, 2, 2, 2);
            if (flag) { return x; }
            return y;
        }
        func main() -> Int {
            let q = wrap(10);
            q = id(q);
            q = make(8);
            return q.a + wrap(1).e + pick(true).a + pick(false).a;
        }
    )"), 16);
    CHECK_EQ(run(R"(
        struct Buf { let p: *Int; }
        func make() -> Buf { let b = Buf(new Int(7)); return b; }
        func id(v: Buf) -> Buf { return v; }
        func main() -> Int {
            let b = make();
            let c = id(b);
            let n = *c.p;
            delete b.p;
            return n;
        }
    )"), 7);
    CHECK_EQ(run(R"(
        struct Big { let a: Int; let b: Int; let c: Int; let d: Int; let e: Int; }
        func first(T: Type, x: T) -> T { return x; }
        func invoke(f: Fn(Big, Big), x: Big) -> Big { return f(x); }
        func main() -> Int {
            let n = 4;
            let f: Fn(Big) = () => Big(n, n, n, n, n);
            let v = Big(9, 8, 7, 6, 5);
            return f().a + invoke(first(Big), v).e;
        }
    )"), 9);
}

TEST_CASE("JIT reads a recursive record's default null pointer") {
    auto parser = Sdf::eliteParser();
    auto syntax = AST::Program(parser.parse(
        "struct Node { let next: *Node = null; } func next() -> *Node { return Node().next; }"));
    IR::IRContext ctx;
    JIT::Engine jit(Translater::IRTranslate{}.translate(ctx, syntax, "recursive"));
    CHECK(jit.run<void*>("next") == nullptr);
}
}

TEST_CASE("JIT runs module constructors before looking up main") {
    Elite::JIT::Engine engine(R"(
        @result = internal global i32 0
        @llvm.global_ctors = appending global [1 x {i32, ptr, ptr}]
            [{i32, ptr, ptr} {i32 65535, ptr @init, ptr null}]
        define internal void @init() {
            store i32 42, ptr @result
            ret void
        }
        define i32 @main() {
            %x = load i32, ptr @result
            ret i32 %x
        }
    )");
    CHECK_EQ(engine.run(), 42);
}

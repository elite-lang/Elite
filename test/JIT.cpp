#include "Elite/JIT/JIT.h"
#include "Elite/CodeGen/CFunction.h"
#include <zeroerr.h>

namespace {
using namespace Elite;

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
}

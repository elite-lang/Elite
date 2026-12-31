#include "Elite/CodeGen/CFunction.h"
#include "Elite/CodeGen/CodeGen.h"
#include <iostream>

int main() {
    using namespace Elite;
    IR::IRContext ctx;
    IR::IRBuilder ir(ctx);
    const auto& owner = ctx.create<IR::ModuleSymbol>({}, "interop");
    const auto& i8 = ir.types.integer(8);
    const auto& i32 = ir.types.integer(32);
    const auto& real = ctx.create<IR::FloatType>({}, 64);
    const auto& ptr = ctx.create<IR::PointerType>({}, i32, true);
    CodeGen::CFunction callback(ctx, owner, "adjust", i8, {{"x", i8}});
    CodeGen::CFunction compute(ctx, owner, "compute", real,
                               {{"x", i8}, {"scale", real}, {"out", ptr}});
    const auto& adjusted = callback.call({&compute.argument(0)});
    const auto& out = ctx.create<IR::DereferenceExpr>({}, i32, true, compute.argument(2));
    const auto& store = ctx.create<IR::ExprStmt>({}, ir.assign(out, ir.numericCast(adjusted, i32)));
    const auto& product = ir.binary(IR::BinaryOp::Multiply, ir.numericCast(ir.load(out), real),
                                    compute.argument(1));
    const auto& fn = compute.define({&store, &compute.ret(product)});
    const auto& module = ctx.create<IR::Module>({}, owner, IR::Declarations{&fn, &callback.external()});
    std::cout << CodeGen::emitIR(module);
}

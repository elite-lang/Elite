#include "Elite/CodeGen/CFunction.h"
#include "Elite/CodeGen/CodeGen.h"
#include <iostream>

int main(int argc, char**) {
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
    const auto& symbol = ctx.create<IR::TypeSymbol>({}, "Packet", &owner);
    const auto& packet = ir.types.record(symbol);
    const auto& tag = ctx.create<IR::FieldSymbol>({}, "tag", i8, false, &symbol);
    const auto& count = ctx.create<IR::FieldSymbol>({}, "count", i32, true, &symbol);
    const auto& scale = ctx.create<IR::FieldSymbol>({}, "scale", real, false, &symbol);
    const auto& decl = ctx.create<IR::StructDecl>({}, symbol,
        std::vector<const IR::FieldSymbol*>{&tag, &count, &scale});
    ir.types.define(decl);
    CodeGen::CFunction update(ctx, owner, "update", real, {{"p", ir.types.pointer(packet)}});
    const auto& p = ctx.create<IR::DereferenceExpr>({}, packet, true, update.argument(0));
    const auto& dest = ir.field(p, "count");
    const auto& sum = ir.binary(IR::BinaryOp::Add, ir.load(dest),
                                ir.numericCast(ir.load(ir.field(p, "tag")), i32));
    const auto& write = ctx.create<IR::ExprStmt>({}, ir.assign(dest, sum));
    const auto& scaled = ir.binary(IR::BinaryOp::Multiply, ir.load(ir.field(p, "scale")),
                                   ir.numericCast(ir.load(dest), real));
    const auto& updateFn = update.define({&write, &update.ret(scaled)});
    const auto& module = ctx.create<IR::Module>({}, owner,
        IR::Declarations{&fn, &callback.external(), &decl, &updateFn});
    std::cout << (argc > 1 ? CodeGen::emitCHeader(module) : CodeGen::emitIR(module));
}

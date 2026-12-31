#include "Elite/CodeGen/CFunction.h"
#include "Elite/CodeGen/CodeGen.h"
#include "FixtureGrammar.h"
#include <zeroerr.h>

namespace {
using namespace Elite;
using namespace Elite::AST;

TEST_CASE("Parsed program generates verified IR") {
    auto parser = fixtures::compile();
    Program program(parser.parse("{ return 2 + 3 * 4; }"));
    CHECK(CodeGen::emitIR(program).find("ret i32 14") != std::string::npos);
    CHECK_THROWS(CodeGen::emitIR(Program(parser.parse("return x;"))));
    CHECK_THROWS(CodeGen::emitIR(Program(parser.parse("return;"))));
}

TEST_CASE("Functions support forward calls and validate arguments") {
    Registry r;
    registerEliteNodes(r);
    NamedType number(r, "Int");
    Identifier x(r, "x"), inc(r, "inc");
    Parameter param(r, x, number, {});
    BinaryExpr sum(r, "+", x, IntLiteral(r, 1));
    FunctionDecl fn(r, inc, number, {param}, Block(r, {ReturnStmt(r, sum)}), {});
    CallExpr call(r, inc, {IntLiteral(r, 41)});
    FunctionDecl entry(r, Identifier(r, "main"), number, {},
                       Block(r, {ReturnStmt(r, call)}), {});
    auto ir = CodeGen::emitIR(Module(r, {entry, fn}));
    CHECK(ir.find("call i32 @inc(i32 41)") != std::string::npos);
    CHECK(ir.find("add i32") != std::string::npos);
    CHECK_THROWS(CodeGen::emitIR(Module(r, {entry})));
    CHECK_THROWS(CodeGen::emitIR(Module(r, {fn, fn})));
    CHECK_THROWS(CodeGen::emitIR(Module(r, {entry, fn.withParameters(r, {})})));
}
}

namespace {
TEST_CASE("C function IR supports void, unsigned operations and invalid body diagnostics") {
    IR::IRContext ctx;
    IR::IRBuilder ir(ctx);
    const auto& owner = ctx.create<IR::ModuleSymbol>({}, "test");
    const auto& u = ir.types.integer(16, false);
    const auto& nothing = ir.types.primitive(IR::TypeKind::Void);
    CodeGen::CFunction f(ctx, owner, "half", u, {{"n", u}});
    CodeGen::CFunction g(ctx, owner, "notify", nothing, {});
    const auto& half = ir.binary(IR::BinaryOp::Divide, f.argument(0), ir.integer(u, 2));
    const auto& module = ctx.create<IR::Module>({}, owner, IR::Declarations{
        &f.define({&f.ret(half)}), &g.define({&g.ret()})});
    llvm::LLVMContext llvmContext;
    auto result = CodeGen::lower(module, llvmContext);
    REQUIRE(result->getFunction("half") != nullptr);
    CHECK(result->getFunction("half")->hasRetAttribute(llvm::Attribute::ZExt));
    CHECK(CodeGen::emitIR(module).find("udiv i16") != std::string::npos);
    CHECK_THROWS(f.ret());
    CHECK_THROWS(g.ret(half));
    CHECK_THROWS(f.call({}));
    CHECK_THROWS(CodeGen::emitIR(ctx.create<IR::Module>({}, owner, IR::Declarations{&f.define({})})));
}

TEST_CASE("Program generates loops, short circuit conditions and branches") {
    Registry r;
    registerEliteNodes(r);
    Identifier i(r, "i");
    IntLiteral zero(r, 0), one(r, 1);
    VarDecl init(r, i, {}, zero);
    BinaryExpr test(r, "<", i, IntLiteral(r, 5));
    AssignExpr inc(r, "=", i, BinaryExpr(r, "+", i, one));
    BinaryExpr cond(r, "&&", BinaryExpr(r, ">", i, zero), test);
    IfStmt branch(r, cond, ContinueStmt(r), BreakStmt(r));
    ForStmt loop(r, init, test, inc, Block(r, {branch}));
    auto output = CodeGen::emitIR(Program(r, {loop}));
    CHECK(output.find("phi i1") != std::string::npos);
    CHECK(output.find("br label %loop.step") != std::string::npos);
    CHECK(output.find("br label %loop.exit") != std::string::npos);
    CHECK(output.find("ret i32 0") != std::string::npos);
}
}

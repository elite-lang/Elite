#include "Translater/Comptime.h"
#include "IR/Traversal.h"
#include "Elite/CodeGen/CFunction.h"
#include "Elite/CodeGen/CodeGen.h"
#include "Translater/IRTranslate.h"
#include "FixtureGrammar.h"
#include <llvm/IR/Constants.h>
#include <llvm/IR/Instructions.h>
#include <zeroerr.h>

namespace {
using namespace Elite;
using namespace Elite::AST;

TEST_CASE("Closure storage follows layout and escape behavior") {
    auto parser = fixtures::compile();
    auto compile = [&](unsigned count) {
        auto code = "func make(a: [Int; " + std::to_string(count) +
                    "]) -> Fn(Int) { return () => a[0]; } func main() -> Int { return 0; }";
        return CodeGen::emitIR(Program(parser.parse(code)));
    };
    CHECK(compile(16).find("@calloc") == std::string::npos);
    auto escaped = compile(17);
    CHECK(escaped.find("@calloc") != std::string::npos);
    CHECK(escaped.find("@free") != std::string::npos);
    auto local = CodeGen::emitIR(Program(parser.parse(
        "func run(a: [Int; 17]) -> Int { let f: Fn(Int) = () => a[0]; return f() + f(); } "
        "func main() -> Int { return 0; }")));
    CHECK(local.find("env.stack") != std::string::npos);
    CHECK(local.find("@calloc") == std::string::npos);
}

TEST_CASE("Fixed array views use the original storage") {
    auto parser = fixtures::compile();
    auto ir = CodeGen::emitIR(Program(parser.parse(
        "func main() -> Int { let a = [1, 2]; let b = a[1:]; b[0] = 42; return a[1]; }")));
    CHECK(ir.find("@calloc") == std::string::npos);
    CHECK(ir.find("@llvm.memcpy") == std::string::npos);
    CHECK(ir.find("load [2 x i32]") == std::string::npos);
}

TEST_CASE("Rewritten semantic modules lower independently") {
    IR::IRContext ctx;
    IR::IRBuilder b(ctx);
    const auto& owner = ctx.create<IR::ModuleSymbol>({}, "example");
    const auto& i = b.types.integer(32);
    CodeGen::CFunction f(ctx, owner, "answer", i, {});
    const auto& original = b.integer(i, 7);
    const auto& fn = f.define({&f.ret(original)});
    const auto& module = ctx.create<IR::Module>({}, owner, IR::Declarations{&fn});
    const auto& next = IR::rewrite(ctx, module, [&](const IR::IRNode& n) -> const IR::IRNode& {
        if (&n == &original) return b.integer(i, 42);
        return n;
    });
    CHECK(CodeGen::emitIR(dynamic_cast<const IR::Module&>(next)).find("ret i32 42") != std::string::npos);
    CHECK(CodeGen::emitIR(module).find("ret i32 7") != std::string::npos);
}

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
    Parameter param(r, {}, x, number, {});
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

TEST_CASE("Struct layout follows target pointer size, alignment and tail padding") {
    auto parser = fixtures::compile();
    Program root(parser.parse("struct Node { let tag: Byte; let next: *Node; let data: [Byte; 3]; }"));
    IR::IRContext ctx;
    const auto& mod = Translater::IRTranslate{}.translate(ctx, root, "test");
    const auto& record = dynamic_cast<const IR::StructDecl&>(*mod.members.front());
    auto small = CodeGen::layoutOf(record, llvm::DataLayout("e-p:32:32"));
    auto large = CodeGen::layoutOf(record, llvm::DataLayout("e-p:64:64"));
    const std::vector<std::uint64_t> offsets32{0, 4, 8};
    const std::vector<std::uint64_t> offsets64{0, 8, 16};
    CHECK(small.offsets == offsets32);
    CHECK_EQ(small.alignment, 4u);
    CHECK_EQ(small.size, 12u);
    CHECK(large.offsets == offsets64);
    CHECK_EQ(large.alignment, 8u);
    CHECK_EQ(large.size, 24u);
}

#if defined(__linux__) && defined(__x86_64__)
TEST_CASE("Optimized native IR preserves the alignment of string fields after a tag") {
    auto parser = fixtures::compile();
    Program root(parser.parse("struct Entry { let tag: Int; let name: String; } "
                              "func nameOf(e: *Entry) -> String { return e.name; }"));
    IR::IRContext ctx;
    const auto& mod = Translater::IRTranslate{}.translate(ctx, root, "test");
    llvm::LLVMContext context;
    auto module = CodeGen::lower(mod, context);
    CodeGen::optimize(*module, 2);
    auto* entry = llvm::StructType::getTypeByName(context, "Entry");
    REQUIRE(entry != nullptr);
    auto* layout = module->getDataLayout().getStructLayout(entry);
    CHECK_EQ(layout->getElementOffset(1).getFixedValue(), 8u);
}
#endif

TEST_CASE("Dynamic indices are guarded before addressing the array") {
    auto parser = fixtures::compile();
    Program root(parser.parse("func get(a: [Int; 2], i: Int) -> Int { return a[i]; }"));
    auto text = CodeGen::emitIR(root);
    CHECK(text.find("icmp ult") != std::string::npos);
    CHECK(text.find("llvm.trap") != std::string::npos);
    CHECK(text.find("getelementptr inbounds") != std::string::npos);
}

TEST_CASE("Layout rejects oversized records for the selected target") {
    auto parser = fixtures::compile();
    Program root(parser.parse("struct Huge { let a: [Byte; 1073741824]; let b: [Byte; 1073741824]; }"));
    IR::IRContext ctx;
    const auto& mod = Translater::IRTranslate{}.translate(ctx, root, "test");
    const auto& record = dynamic_cast<const IR::StructDecl&>(*mod.members.front());
    CHECK_THROWS(CodeGen::layoutOf(record, llvm::DataLayout("e-p:32:32")));
    CHECK_THROWS(CodeGen::layoutOf(record, llvm::DataLayout("e-p:64:64:64:32")));
    CHECK_EQ(CodeGen::layoutOf(record, llvm::DataLayout("e-p:64:64")).size, 2147483648ULL);
}

TEST_CASE("Empty structs cannot cross the C ABI") {
    IR::IRContext ctx;
    IR::TypeContext types(ctx);
    const auto& owner = ctx.create<IR::ModuleSymbol>({}, "test");
    const auto& symbol = ctx.create<IR::TypeSymbol>({}, "S", &owner);
    const auto& decl = ctx.create<IR::StructDecl>({}, symbol, std::vector<const IR::FieldSymbol*>{});
    types.define(decl);
    CodeGen::CFunction fn(ctx, owner, "external", types.record(symbol), {});
    const auto& module = ctx.create<IR::Module>({}, owner, IR::Declarations{&decl, &fn.external()});
    CHECK_THROWS(CodeGen::emitIR(module));
}
}

TEST_CASE("Each dynamic coordinate is checked before row-major addressing") {
    using namespace Elite;
    auto parser = fixtures::compile();
    AST::Program root(parser.parse(
        "func get(a: [Int; 2, 3], i: Int, j: Int) -> Int { return a[i, j]; }"));
    auto text = CodeGen::emitIR(root);
    auto first = text.find("icmp ult");
    REQUIRE(first != std::string::npos);
    auto second = text.find("icmp ult", first + 1);
    REQUIRE(second != std::string::npos);
    CHECK(second < text.find("getelementptr inbounds"));
    CHECK(text.find("[6 x i32]") != std::string::npos);
}

TEST_CASE("Heap dimensions are checked before allocation and both coordinates before access") {
    using namespace Elite;
    auto parser = fixtures::compile();
    AST::Program root(parser.parse(
        "func get(n: Int, m: Int, i: Int, j: Int) -> Int { "
        "let a = new Int[n,m]; defer delete[] a; return a[i,j]; }"));
    auto text = CodeGen::emitIR(root);
    auto alloc = text.find("call ptr @calloc");
    REQUIRE(alloc != std::string::npos);
    CHECK(text.find("invalid.length") < alloc);
    CHECK(text.find("array.overflow") < alloc);
    auto first = text.find("icmp ult", alloc);
    REQUIRE(first != std::string::npos);
    auto second = text.find("icmp ult", first + 1);
    REQUIRE(second != std::string::npos);
    auto read = text.find("getelementptr inbounds i32", second);
    REQUIRE(read != std::string::npos);
    CHECK(text.find("call void @free", read) != std::string::npos);
}

TEST_CASE("Folded tuple values lower to native aggregates") {
    using namespace Elite::IR;
    IRContext ctx;
    IRBuilder b(ctx);
    auto& i = b.types.integer(32);
    auto& flag = b.types.primitive(TypeKind::Bool);
    auto& pair = b.types.tuple({&i, &flag});
    auto& sum = b.binary(BinaryOp::Add, b.integer(i, 40), b.integer(i, 2));
    auto& value = ctx.create<TupleExpr>({}, pair, Values{&sum, &ctx.create<BoolConstant>({}, flag, true)});
    unsigned budget = 100;
    auto& folded = Elite::Translater::foldValue(ctx, {}, value, {}, budget);
    auto& tuple = dynamic_cast<const TupleExpr&>(folded);
    CHECK_EQ(dynamic_cast<const IntegerConstant&>(*tuple.elements.at(0)).value, 42);
    auto& m = ctx.create<ModuleSymbol>({}, "test");
    auto& f = ctx.create<FunctionSymbol>({}, "pair", b.types.function({}, pair), &m);
    auto& ret = ctx.create<Elite::IR::ReturnStmt>({}, f, &folded);
    auto& body = ctx.create<Elite::IR::BlockStmt>({}, Statements{&ret});
    auto& fn = ctx.create<Elite::IR::FunctionDecl>({}, f, Parameters{}, &body);
    auto& module = ctx.create<Elite::IR::Module>({}, m, Declarations{&fn});
    CHECK(Elite::CodeGen::emitIR(module).find("i32 42, i1 true") != std::string::npos);
}

TEST_CASE("Struct returns avoid temporary slots and extra copies") {
    using namespace Elite;
    auto parser = fixtures::compile();
    auto small = CodeGen::emitIR(AST::Program(parser.parse(R"(
        struct Point { let x: Int; let y: Int; }
        func make(n: Int) -> Point { let p = Point(n, n + 1); return p; }
        func main() -> Int { let q = make(10); return q.x + make(3).x; }
    )")));
    CHECK(small.find("extractvalue %Point") != std::string::npos);
    CHECK(small.find("temporary") == std::string::npos);
    CHECK(small.find("sret") == std::string::npos);

    auto large = CodeGen::emitIR(AST::Program(parser.parse(R"(
        struct Big { let a: Int; let b: Int; let c: Int; let d: Int; let e: Int; }
        func make(n: Int) -> Big { let v = Big(n, n, n, n, n); return v; }
        func wrap(n: Int) -> Big { return make(n); }
        func main() -> Int { let q = wrap(8); return q.a; }
    )")));
    CHECK(large.find("define void @make(ptr sret(%Big)") != std::string::npos);
    CHECK(large.find("v.addr") == std::string::npos);
    CHECK(large.find("call void @make(ptr sret(%Big) %0") != std::string::npos);
    CHECK(large.find("call void @wrap(ptr sret(%Big) %q.addr") != std::string::npos);

    auto branched = CodeGen::emitIR(AST::Program(parser.parse(R"(
        struct Big { let a: Int; let b: Int; let c: Int; let d: Int; let e: Int; }
        func pick(flag: Bool) -> Big {
            let x = Big(1, 1, 1, 1, 1);
            let y = Big(2, 2, 2, 2, 2);
            if (flag) { return x; }
            return y;
        }
        func main() -> Int { return pick(true).a; }
    )")));
    CHECK(branched.find("x.addr") != std::string::npos);
    CHECK(branched.find("y.addr") != std::string::npos);
    CHECK(branched.find("llvm.memcpy") != std::string::npos);
}

TEST_CASE("Signed integer constants keep canonical APInt bits and optimize") {
    auto parser = fixtures::compile();
    auto program = AST::Program(parser.parse(R"(
        func clamp(x: Int) -> Int {
            if (x >= -2147483647) { return x; }
            return 0;
        }
        func main() -> Int { return clamp(-2147483647); }
    )"));
    IR::IRContext ir;
    auto& module = Translater::IRTranslate{}.translate(ir, program, "Elite");
    llvm::LLVMContext context;
    auto lowered = CodeGen::lower(module, context);
    unsigned dirty = 0;
    for (auto& function : *lowered) {
        for (auto& block : function) {
            for (auto& inst : block) {
                for (unsigned i = 0; i < inst.getNumOperands(); ++i) {
                    auto* constant = llvm::dyn_cast<llvm::ConstantInt>(inst.getOperand(i));
                    if (!constant) continue;
                    const auto& value = constant->getValue();
                    const unsigned bits = value.getBitWidth();
                    if (bits == 0 || bits >= 64) continue;
                    const uint64_t raw = *value.getRawData();
                    const uint64_t mask = (uint64_t{1} << bits) - 1;
                    if (raw & ~mask) ++dirty;
                }
            }
        }
    }
    CHECK_EQ(dirty, 0u);
    CHECK(CodeGen::emitIR(module, {}, 1).find("ret i32") != std::string::npos);
}

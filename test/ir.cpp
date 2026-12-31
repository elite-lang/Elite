#include "IR/IRBuilder.h"
#include "AstTestSupport.h"
#include <zeroerr.h>
#include <type_traits>

namespace {
using namespace Elite::IR;

static_assert(!std::is_convertible<const PlaceExpr&, const ValueExpr&>::value,
              "A place needs an explicit read");

TEST_CASE("SemanticIR.SingleEvaluationAndResolvedIdentity") {
    IRContext ctx;
    IRBuilder b(ctx);
    const auto& i32 = b.types.integer(32);
    const auto& next = ctx.create<FunctionSymbol>({}, "next", b.types.function({}, i32));
    const auto& tmp = ctx.create<LocalSymbol>({}, "t", i32);
    const auto& shadow = ctx.create<LocalSymbol>({}, "t", i32);
    const auto& init = b.call(next, {});
    const auto& lhs = b.local(tmp);
    const auto& rhs = b.local(tmp);
    const auto& mul = b.binary(BinaryOp::Multiply, b.load(lhs), b.load(rhs));
    const auto& square = b.let(tmp, init, mul);

    CHECK_EQ(&square.initializer, &init);
    CHECK_EQ(&square.body, &mul);
    CHECK_EQ(&lhs.variable, &rhs.variable);
    CHECK_NE(lhs.variable.id, shadow.id);
    CHECK_EQ(&square.type, &i32);
    CHECK_EQ(&init.function, &next);
}

TEST_CASE("SemanticIR.TypedCallAndRewrite") {
    IRContext ctx;
    IRBuilder b(ctx, Origin{42, 0, "example.e", 1, 3});
    const auto& i32 = b.types.integer(32);
    const auto& i64 = b.types.integer(64);
    const auto& sig = b.types.function({&i64}, i64);
    CHECK_EQ(&sig, &IRBuilder(ctx).types.function({&i64}, i64));
    const auto& f = ctx.create<FunctionSymbol>({}, "foo", sig);
    const auto& x = b.integer(i32, 2);
    const auto& y = b.integer(i64, 1);
    CHECK(throwsInvalidArgument([&] { (void)b.call(f, {}); }));
    CHECK(throwsInvalidArgument([&] { (void)b.call(f, {&x}); }));
    CHECK(throwsInvalidArgument([&] { (void)b.binary(BinaryOp::Add, x, y); }));
    const auto& add = b.binary(BinaryOp::Add, b.numericCast(x, i64), y);
    CHECK_EQ(&b.call(f, {&add}).type, &i64);
    const auto& changed = b.replaceOperands(add, add.left, b.integer(i64, 3));
    CHECK_EQ(changed.origin.generatedFrom, add.id);
    CHECK_EQ(changed.origin.syntaxId, 42u);
    CHECK_EQ(&add.right, &y);
    CHECK_NE(&changed.right, &y);
    CHECK(throwsInvalidArgument([&] { (void)b.replaceOperands(add, x, x); }));
}

TEST_CASE("SemanticIR.PermissionsAndContexts") {
    IRContext ctx, other;
    IRBuilder b(ctx);
    const auto& t = b.types.integer(8);
    const auto& x = b.local(ctx.create<LocalSymbol>({}, "x", t));
    const auto& y = b.local(ctx.create<LocalSymbol>({}, "y", t, true));
    CHECK(throwsInvalidArgument([&] { (void)b.integer(t, 128); }));
    CHECK(throwsInvalidArgument([&] { (void)b.assign(x, b.load(y)); }));
    CHECK(throwsInvalidArgument([&] { (void)b.borrow(x, true); }));
    CHECK(throwsInvalidArgument([&] { (void)IRBuilder(other).load(x); }));
    const auto& foreignType = IRBuilder(other).types.integer(8);
    CHECK(throwsInvalidArgument([&] { (void)ctx.create<TupleType>({}, Types{&foreignType}); }));
    CHECK(throwsInvalidArgument([&] { (void)ctx.create<LocalSymbol>({}, "foreign", foreignType); }));
    CHECK_EQ(&b.borrow(y, true).type, &b.types.reference(t, true));
    CHECK_EQ(&b.assign(y, b.load(x)).target, &y);
}

TEST_CASE("SemanticIR.FunctionAndControlFlow") {
    IRContext ctx;
    IRBuilder b(ctx);
    const auto& module = ctx.create<ModuleSymbol>({}, "example");
    const auto& t = b.types.integer(32);
    const auto& f = ctx.create<FunctionSymbol>({}, "id", b.types.function({&t}, t), &module);
    const auto& p = ctx.create<ParameterSymbol>({}, "x", t, false, &f);
    const auto& label = ctx.create<LabelSymbol>({}, "loop", &f);
    const auto& jump = ctx.create<BreakStmt>({}, label);
    const auto& loop = ctx.create<LoopStmt>({}, label, jump);
    const auto& read = b.load(ctx.create<ParameterRefExpr>({}, p));
    const auto& ret = ctx.create<ReturnStmt>({}, f, &read);
    const auto& body = ctx.create<BlockStmt>({}, Statements{&loop, &ret});
    const auto& decl = ctx.create<FunctionDecl>({}, f, Parameters{&p}, &body);
    CHECK_EQ(ctx.create<Module>({}, module, Declarations{&decl}).members[0], &decl);
    CHECK_EQ(&loop.label, &jump.target);
    CHECK(throwsInvalidArgument([&] { (void)ctx.create<ReturnStmt>({}, f); }));
}

TEST_CASE("SemanticIR.CheckedExtension") {
    IRContext ctx;
    IRBuilder b(ctx);
    const auto& t = b.types.integer(32);
    const auto& op = ctx.create<OperationDescriptor>({}, "SQL.Bind",
        [](const Type& result, const Values& args) {
            return args.size() == 1 && &args[0]->type == &result;
        });
    const auto& expr = ctx.create<ExtensionExpr>({}, t, op, Values{&b.integer(t, 18)});
    CHECK_EQ(expr.operation.effects, Effects::Unknown);
    CHECK(throwsInvalidArgument([&] { (void)ctx.create<ExtensionExpr>({}, t, op, Values{}); }));
}
}

TEST_CASE("SemanticIR.RejectsFieldFromAnotherRecord") {
    using namespace Elite::IR;
    IRContext ctx;
    TypeContext types(ctx);
    const auto& a = ctx.create<TypeSymbol>({}, "A");
    const auto& b = ctx.create<TypeSymbol>({}, "B");
    const auto& record = ctx.create<StructType>({}, a);
    const auto& variable = ctx.create<LocalSymbol>({}, "a", record, true);
    const auto& place = ctx.create<LocalRefExpr>({}, variable);
    const auto& field = ctx.create<FieldSymbol>({}, "x", types.integer(32), true, &b);
    CHECK(throwsInvalidArgument([&] { (void)ctx.create<FieldRefExpr>({}, place, field); }));
}

TEST_CASE("SemanticIR.CompositeTypeIdentity") {
    using namespace Elite::IR;
    IRContext ctx, other;
    TypeContext a(ctx), b(ctx);
    const auto& x = ctx.create<TypeSymbol>({}, "Item");
    const auto& y = ctx.create<TypeSymbol>({}, "Item");
    const auto& item = a.record(x);
    CHECK_EQ(&item, &b.record(x));
    CHECK_NE(&item, &b.record(y));
    CHECK_EQ(&a.pointer(item), &b.pointer(item));
    CHECK_NE(&a.pointer(item), &b.pointer(item, false));
    CHECK_EQ(&a.array(item, 4), &b.array(item, 4));
    CHECK_NE(&a.array(item, 4), &b.array(item, 3));
    CHECK_EQ(&a.tuple({&item, &a.integer(32)}), &b.tuple({&item, &b.integer(32)}));
    CHECK_NE(&a.tuple({&item, &a.integer(32)}), &b.tuple({&b.integer(32), &item}));
    CHECK_THROWS(a.definition(item));
    CHECK_THROWS(a.pointer(TypeContext(other).integer(32)));
    CHECK_THROWS(a.array(a.primitive(TypeKind::Void), 2));
}

TEST_CASE("Rectangular array identity includes the shape") {
    using namespace Elite::IR;
    IRContext ctx;
    TypeContext types(ctx);
    const auto& i = types.integer(32);
    const auto& matrix = types.array(i, Shape{2, 3});
    CHECK_EQ(matrix.length, 6u);
    CHECK_EQ(&matrix, &types.array(i, Shape{2, 3}));
    CHECK_NE(&matrix, &types.array(i, Shape{3, 2}));
    CHECK_NE(&matrix, &types.array(i, 6));
    CHECK_NE(&matrix, &types.array(types.array(i, 3), 2));
    CHECK_THROWS(types.array(i, Shape{UINT64_MAX, 2}));
    CHECK_THROWS(types.array(i, Shape{}));
}

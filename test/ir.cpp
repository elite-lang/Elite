#include "Elite/IR/Binary.h"
#include "IR/DataFlow.h"
#include "IR/Traversal.h"
#include "IR/Schema.h"
#include "IR/IRBuilder.h"
#include "TypeSystem/ConstraintSolver.h"
#include "TypeSystem/InferenceContext.h"
#include "AstTestSupport.h"
#include <zeroerr.h>
#include <type_traits>

namespace {
using namespace Elite::IR;

static_assert(!std::is_convertible<const PlaceExpr&, const ValueExpr&>::value,
              "A place needs an explicit read");

TEST_CASE("TypeSystem.StructuralConstraintsAndRollback") {
    using namespace Elite::TypeSystem;
    IRContext ctx;
    IRBuilder b(ctx);
    const auto& symbol = ctx.create<TypeParameterSymbol>({}, "T");
    const auto& t = ctx.create<TypeParameter>({}, symbol);
    const auto& i16 = b.types.integer(16);
    const auto& i64 = b.types.integer(64);
    const auto& pattern = b.types.function({&t}, t);
    ConstraintSolver solver({&t});
    CHECK(!TypeTerm{pattern}.concrete());
    CHECK(!solver.equal({pattern}, b.types.function({&i16}, i64)));
    CHECK(solver.inputs(0).empty());
    solver.result({t}, i64);
    CHECK_EQ(solver.inputs(0).at(0), &i64);
    CHECK(solver.argument({t}, i16));
    CHECK_EQ(solver.inputs(0).at(0), &i16);
    CHECK(solver.equal({pattern}, b.types.function({&i64}, i64)));
    CHECK_EQ(solver.inputs(0).at(0), &i64);
}

TEST_CASE("TypeSystem.InferenceContextPropagationAndIsolation") {
    using namespace Elite::TypeSystem;
    IRContext ctx;
    IRBuilder b(ctx);
    auto token = [&](const char* name) -> const Type* {
        return &ctx.create<TypeParameter>({}, ctx.create<TypeParameterSymbol>({}, name));
    };
    auto a = token("A"), c = token("C"), d = token("D");
    auto& i32 = b.types.integer(32);
    auto& i64 = b.types.integer(64);
    auto resolve = [](size_t, const Types& types) { return types.size() == 1 ? types.front() : nullptr; };
    InferenceContext first({a, c, d}, resolve);
    first.flow(*a, *c, {ConstraintOrigin::LambdaBody, 0});
    first.flow(*c, *d, {ConstraintOrigin::LambdaBody, 1});
    CHECK(first.solve().failure.has_value());
    CHECK_EQ(first.solve(true).bindings.at(0), a);
    first.result({*d}, i64);
    CHECK_EQ(first.solve().bindings.at(0), &i64);
    CHECK(first.argument({*a}, i32, {ConstraintOrigin::Argument, 2}));
    CHECK_EQ(first.solve(true).bindings.at(0), &i32);
    CHECK_EQ(first.solve(true).bindings.at(2), &i64);

    InferenceContext second({a, c}, resolve);
    second.flow(*a, *c, {ConstraintOrigin::LambdaBody, 0});
    second.flow(*c, *a, {ConstraintOrigin::LambdaBody, 1});
    CHECK(second.solve().failure.has_value());
    CHECK(second.equal({*a}, i32, {ConstraintOrigin::Argument, 2}));
    CHECK_EQ(second.solve().bindings.at(1), &i32);
    CHECK(!second.equal({*a}, i64, {ConstraintOrigin::Argument, 3}));
    auto reason = second.solve().failure.value();
    CHECK_EQ(reason.previous->index, 2u);
    CHECK_EQ(reason.origin->index, 3u);
}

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
    const auto& stmt = ctx.create<ExtensionStmt>({}, expr);
    const auto& next = dynamic_cast<const ExtensionStmt&>(rewrite(ctx, stmt,
        [&](const IRNode& n) -> const IRNode& {
            if (&n == expr.operands.front()) return b.integer(t, 19);
            return n;
        }));
    CHECK_EQ(&next.operation.operation, &op);
    CHECK_EQ(dynamic_cast<const IntegerConstant&>(*next.operation.operands.front()).value, 19);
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

namespace {
using namespace Elite::IR;

TEST_CASE("SemanticIR.WalkOccurrencesAndRewriteSharedNodes") {
    IRContext ctx;
    IRBuilder b(ctx, Origin{37, 0, "walk.e", 3, 7});
    const auto& type = b.types.integer(32);
    const auto& one = b.integer(type, 1);
    const auto& two = b.integer(type, 2);
    const auto& sum = b.binary(BinaryOp::Add, one, two);
    const auto& product = b.binary(BinaryOp::Multiply, sum, sum);
    std::vector<const IRNode*> seen;
    auto record = [&](const IRNode& n) { seen.push_back(&n); };
    walk(product, record);
    std::vector<const IRNode*> pre{&product, &sum, &one, &two, &sum, &one, &two};
    CHECK(seen == pre);
    seen.clear();
    walk(product, record, WalkOrder::PostOrder);
    std::vector<const IRNode*> post{&one, &two, &sum, &one, &two, &sum, &product};
    CHECK(seen == post);
    int count = 0;
    auto unchanged = [&](const IRNode& n) -> const IRNode& { ++count; return n; };
    CHECK_EQ(&rewrite(ctx, product, unchanged), &product);
    CHECK_EQ(count, 4);
    const auto& result = dynamic_cast<const BinaryExpr&>(rewrite(ctx, product,
        [&](const IRNode& n) -> const IRNode& { return &n == &one ? two : n; }));
    CHECK_EQ(&result.left, &result.right);
    CHECK_EQ(result.origin.generatedFrom, product.id);
    CHECK_EQ(result.left.origin.syntaxId, 37u);
    CHECK_EQ(&dynamic_cast<const BinaryExpr&>(result.left).left, &two);
    CHECK_EQ(&sum.left, &one);
}

TEST_CASE("SemanticIR.RebuildModuleWithPatternsAndSharedCleanup") {
    IRContext ctx;
    IRBuilder b(ctx);
    const auto& i = b.types.integer(32);
    const auto& m = ctx.create<ModuleSymbol>({}, "test");
    const auto& f = ctx.create<FunctionSymbol>({}, "f", b.types.function({}, i), &m);
    const auto& label = ctx.create<LabelSymbol>({}, "exit", &f);
    const auto& one = b.integer(i, 1);
    const auto& two = b.integer(i, 2);
    const auto& match = ctx.create<MatchExpr>({}, two, std::vector<MatchArm>{{&one, two}, {nullptr, one}});
    const auto& action = ctx.create<CleanupStmt>({}, label, ctx.create<ExprStmt>({}, one));
    const auto& ret = ctx.create<ReturnStmt>({}, f, &match, Cleanups{&action});
    const auto& body = ctx.create<BlockStmt>({}, Statements{&ret}, Cleanups{&action});
    const auto& fn = ctx.create<FunctionDecl>({}, f, Parameters{}, &body);
    const auto& module = ctx.create<Module>({}, m, Declarations{&fn});
    const auto& out = dynamic_cast<const Module&>(rewrite(ctx, module,
        [&](const IRNode& n) -> const IRNode& { return &n == &one ? two : n; }));
    auto block = dynamic_cast<const FunctionDecl&>(*out.members.front()).body;
    const auto& exit = dynamic_cast<const ReturnStmt&>(*block->statements.front());
    CHECK_EQ(&exit.target, &f);
    CHECK_EQ(exit.onExit.front(), block->onFallthrough.front());
    CHECK_NE(exit.onExit.front(), &action);
    const auto& arms = dynamic_cast<const MatchExpr&>(*exit.result).cases;
    CHECK_EQ(arms.front().pattern, &two);
    CHECK(arms.back().pattern == nullptr);
    CHECK_EQ(&arms.back().body, &two);
}

TEST_CASE("SemanticIR.RejectMalformedGraphsAndReplacements") {
    IRContext ctx, foreign;
    IRBuilder b(ctx), other(foreign);
    const auto& i = b.types.integer(32);
    const auto& one = b.integer(i, 1);
    const auto& wide = b.integer(b.types.integer(64), 1);
    const auto& outside = other.integer(other.types.integer(32), 1);
    const auto& local = b.local(ctx.create<LocalSymbol>({}, "x", i));
    auto replace = [&](const IRNode& node) {
        rewrite(ctx, one, [&](const IRNode&) -> const IRNode& { return node; });
    };
    CHECK(throwsInvalidArgument([&] { replace(wide); }));
    CHECK(throwsInvalidArgument([&] { replace(outside); }));
    CHECK(throwsInvalidArgument([&] { replace(local); }));
    CHECK(throwsInvalidArgument([&] { verify(ctx.create<LoadExpr>({}, wide.type, local)); }));
    CHECK(throwsInvalidArgument([&] { verify(ctx.create<BinaryExpr>({}, i, BinaryOp::Add, one, wide)); }));
    CHECK(throwsInvalidArgument([&] { verify(ctx.create<SliceExpr>({}, b.types.slice(i, true), one, nullptr, nullptr)); }));
    const auto& f = ctx.create<FunctionSymbol>({}, "f", b.types.function({}, i));
    const auto& g = ctx.create<FunctionSymbol>({}, "g", f.signature);
    const auto& label = ctx.create<LabelSymbol>({}, "loop", &f);
    auto check = [&](const Stmt& s) {
        auto& body = ctx.create<BlockStmt>({}, Statements{&s});
        verify(ctx.create<FunctionDecl>({}, f, Parameters{}, &body));
    };
    CHECK(throwsInvalidArgument([&] { check(ctx.create<ReturnStmt>({}, g, &one)); }));
    const auto& jump = ctx.create<BreakStmt>({}, label);
    const auto& loop = ctx.create<LoopStmt>({}, label, jump);
    check(loop);
    CHECK(throwsInvalidArgument([&] { check(ctx.create<BlockStmt>({}, Statements{&loop, &jump})); }));
}
}

TEST_CASE("SemanticIR.VisibilityUsesSymbolIdentityAndBlockScope") {
    using namespace Elite::IR;
    IRContext ctx;
    IRBuilder b(ctx);
    const auto& i = b.types.integer(32);
    const auto& f = ctx.create<FunctionSymbol>({}, "f", b.types.function({}, i));
    const auto& v = ctx.create<LocalSymbol>({}, "x", i, false, &f);
    const auto& decl = ctx.create<VariableDeclStmt>({}, v, &b.integer(i, 1));
    const auto& ret = ctx.create<ReturnStmt>({}, f, &b.load(b.local(v)));
    auto check = [&](Statements statements) {
        const auto& block = ctx.create<BlockStmt>({}, std::move(statements));
        verify(ctx.create<FunctionDecl>({}, f, Parameters{}, &block));
    };
    check({&decl, &ret});
    CHECK(throwsInvalidArgument([&] { check({&ret, &decl}); }));
    const auto& inner = ctx.create<BlockStmt>({}, Statements{&decl, &ret});
    CHECK(throwsInvalidArgument([&] { check({&inner, &ret}); }));
}

TEST_CASE("DataFlow.PropagatesBackedgesAndSkipsUnreachableVertices") {
    using namespace Elite::IR;
    // 0 -> 1 -> 2 -> 1, with an exit from 1. Vertex 4 is disconnected.
    FlowEdges edges{{1}, {2, 3}, {1}, {}, {3}};
    auto transfer = [](size_t vertex, unsigned bits) { return bits | (1u << vertex); };
    auto join = [](size_t, unsigned a, unsigned b) { return a | b; };
    auto forward = solveFlow(edges, 0, Direction::Forward, 0u, transfer, join);
    CHECK_EQ(forward.at(1).value(), 7u);
    CHECK_EQ(forward.at(3).value(), 7u);
    CHECK(!forward.at(4).has_value());

    auto backward = solveFlow(edges, 0, Direction::Backward, 0u, transfer, join);
    CHECK_EQ(backward.at(0).value(), 14u);
    CHECK_EQ(backward.at(3).value(), 0u);
    CHECK(!backward.at(4).has_value());
    // A backward solver seeded only at function exits misses this cycle.
    edges[1] = {2};
    auto infinite = solveFlow(edges, 0, Direction::Backward, 0u, transfer, join);
    CHECK_EQ(infinite.at(0).value(), 6u);
    CHECK(!infinite.at(3).has_value());
}

TEST_CASE("SemanticIR.RuntimeTypeProofsAreBranchLocal") {
    using namespace Elite::IR;
    IRContext ctx;
    IRBuilder b(ctx);
    auto& module = ctx.create<ModuleSymbol>({}, "guards");
    auto& t = ctx.create<TypeParameter>({}, ctx.create<TypeParameterSymbol>({}, "T", &module));
    auto& meta = b.types.primitive(TypeKind::RuntimeType);
    auto& i = b.types.integer(32);
    auto& flag = b.types.primitive(TypeKind::Bool);
    auto& fn = ctx.create<FunctionSymbol>({}, "read", b.types.function({&meta, &t}, i), &module);
    auto& tag = ctx.create<ParameterSymbol>({}, "T", meta, false, &fn);
    auto& value = ctx.create<ParameterSymbol>({}, "value", t, false, &fn);
    auto& descriptor = b.load(ctx.create<ParameterRefExpr>({}, tag));
    auto& token = ctx.create<TypeValueExpr>({}, meta, i);
    auto& view = ctx.create<TypeViewExpr>({}, i, b.load(ctx.create<ParameterRefExpr>({}, value)));
    auto& read = ctx.create<ReturnStmt>({}, fn, &view);
    auto& zero = ctx.create<ReturnStmt>({}, fn, &b.integer(i, 0));
    auto make = [&](const ValueExpr& condition, const Stmt& yes, const Stmt& no) -> const FunctionDecl& {
        auto& branch = ctx.create<IfStmt>({}, condition, yes, &no);
        auto& body = ctx.create<BlockStmt>({}, Statements{&branch});
        return ctx.create<FunctionDecl>({}, fn, Parameters{&tag, &value}, &body);
    };
    auto& equal = ctx.create<CompareExpr>({}, flag, CompareOp::Equal, descriptor, token);
    auto& other = ctx.create<CompareExpr>({}, flag, CompareOp::NotEqual, token, descriptor);
    auto& valid = make(equal, read, zero);
    verify(valid);
    verify(make(other, zero, read));
    auto& unsafe = make(equal, read, read);
    CHECK(throwsInvalidArgument([&] { verify(unsafe); }));
    auto roundTrip = [&](const FunctionDecl& decl) {
        auto& root = ctx.create<Module>({}, module, Declarations{&decl});
        auto bytes = Binary::encode({&root, {}, {}, {}});
        IRContext target;
        auto& owner = target.create<ModuleSymbol>({}, "imported");
        Binary::decode(bytes, target, owner);
    };
    roundTrip(valid);
    CHECK(throwsInvalidArgument([&] { roundTrip(unsafe); }));
    CHECK(throwsInvalidArgument([&] { verify(make(other, read, zero)); }));
    auto& constant = ctx.create<CompareExpr>({}, flag, CompareOp::Equal, token, token);
    CHECK(throwsInvalidArgument([&] { verify(make(constant, read, zero)); }));
    // The replacement has the same metadata type, but no longer proves Int.
    auto& wrong = ctx.create<TypeValueExpr>({}, meta, b.types.floating(32));
    CHECK(throwsInvalidArgument([&] {
        rewrite(ctx, valid, [&](const IRNode& n) -> const IRNode& { return &n == &token ? wrong : n; });
    }));
    auto& badCall = ctx.create<GenericCallExpr>({}, i, fn, wrong, Values{&b.integer(i, 42)});
    CHECK(throwsInvalidArgument([&] { verify(badCall); }));
    auto& badBinding = ctx.create<BoundGenericExpr>({}, b.types.function({&i}, i), fn, token);
    CHECK(throwsInvalidArgument([&] { verify(badBinding); }));
}

TEST_CASE("IR.SchemaCatalog") {
    CHECK(kindCount() > 0);
    CHECK_EQ(nodeName(kindAt(0)), "Module");
    auto kind = findKind("FunctionDecl");
    CHECK(kind.has_value());
    auto fields = fieldsOf(*kind);
    CHECK_EQ(fields.size(), 5u);
    CHECK_EQ(fields[0], "function");
    CHECK_EQ(fields[2], "body");
    CHECK(!findKind("Missing"));
}

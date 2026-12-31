#include "Translater/ValueFlow.h"
#include "IR/IRBuilder.h"
#include "IR/Traversal.h"
#include "AstTestSupport.h"
#include <zeroerr.h>

namespace {
using namespace Elite::IR;
using namespace Elite::Translater;

TEST_CASE("VariableFlow.LoopCarriedDefinitionsAndLiveness") {
    IRContext ctx;
    IRBuilder b(ctx);
    auto& i = b.types.integer(32);
    auto& m = ctx.create<ModuleSymbol>({}, "test");
    auto& f = ctx.create<FunctionSymbol>({}, "loop", b.types.function({}, i), &m);
    auto& x = ctx.create<LocalSymbol>({}, "x", i, true, &f);
    auto& decl = ctx.create<VariableDeclStmt>({}, x, &b.integer(i, 1));
    auto& label = ctx.create<LabelSymbol>({}, "again", &f);
    auto& cond = ctx.create<CompareExpr>({}, b.types.primitive(TypeKind::Bool), CompareOp::Less,
                                         b.load(b.local(x)), b.integer(i, 10));
    auto& inc = ctx.create<PostfixExpr>({}, b.local(x), BinaryOp::Add);
    auto& loop = ctx.create<WhileStmt>({}, label, cond, ctx.create<ExprStmt>({}, inc));
    auto& ret = ctx.create<ReturnStmt>({}, f, &b.load(b.local(x)));
    auto& body = ctx.create<BlockStmt>({}, Statements{&decl, &loop, &ret});
    auto& fn = ctx.create<FunctionDecl>({}, f, Parameters{}, &body);
    auto& module = ctx.create<Module>({}, m, Declarations{&fn});
    PassManager pm;
    pm.addCheck("inspect", [&](ModuleAnalyses& a) {
        auto& graph = a.get<VariableAccessAnalysis>().at(&f);
        auto& ranges = a.get<RangeAnalysis>().at(&f);
        auto& constants = a.get<ConstantPropagation>().at(&f);
        CHECK_EQ(constants.at(&dynamic_cast<const LoadExpr&>(*ret.result)), 10);
        CHECK(!constants.contains(&dynamic_cast<const LoadExpr&>(cond.left)));
        auto& defs = a.get<ReachingDefinitions>().at(&f);
        auto& live = a.get<Liveness>().at(&f);
        auto& assigned = a.get<DefiniteAssignment>().at(&f);
        PointSet writes, reads;
        for (size_t p = 0; p < graph.points.size(); ++p) {
            auto& event = graph.points[p];
            if (event.node == &inc.target && event.kind == VariableGraph::Kind::Read) {
                auto r = ranges.in[p]->at(&x);
                CHECK_EQ(r.low, 1);
                CHECK_EQ(r.high, 9);
            }
            if (event.kind == VariableGraph::Kind::Define) writes.insert(p);
            if (event.kind == VariableGraph::Kind::Read) reads.insert(p);
        }
        CHECK_EQ(writes.size(), 2u);
        CHECK_EQ(reads.size(), 3u);
        for (auto p : reads) {
            CHECK(defs.in.at(p)->at(&x) == writes);
            CHECK(defs.useDefs.at(p) == writes);
            CHECK(assigned.in.at(p)->contains(&x));
            CHECK(live.in.at(p)->contains(&x));
        }
        for (auto p : writes) {
            CHECK(defs.defUses.at(p) == reads);
            CHECK(!live.in.at(p)->contains(&x));
            CHECK(live.out.at(p)->contains(&x));
        }
        auto& ssa = a.get<SSAAnalysis>().at(&f);
        CHECK_EQ(ssa.versions.size(), 3u);
        auto phi = ssa.readVersion.at(*reads.begin()).value();
        auto& merge = ssa.versions.at(phi);
        CHECK(merge.reads == reads);
        CHECK_EQ(merge.incoming.size(), 2u);
        PointSet sources;
        for (auto [pred, id] : merge.incoming) {
            CHECK_EQ(graph.edges.at(pred).front(), merge.point);
            auto& source = ssa.versions.at(id);
            sources.insert(source.point);
            CHECK(source.phiUsers.contains(phi));
            CHECK_EQ(ssa.writeVersion.at(source.point).value(), id);
        }
        CHECK(sources == writes);
        CHECK_EQ(&graph, &a.get<VariableAccessAnalysis>().at(&f));
    });
    pm.add("constants", propagateConstants);
    const auto& changed = pm.run(ctx, module);
    auto& rewritten = dynamic_cast<const FunctionDecl&>(*changed.members.front());
    auto& result = dynamic_cast<const ReturnStmt&>(*rewritten.body->statements.back());
    CHECK_EQ(dynamic_cast<const IntegerConstant&>(*result.result).value, 10);
    CHECK(dynamic_cast<const LoadExpr*>(ret.result) != nullptr);

    // One IR load reused before and after a write cannot be folded globally.
    auto& first = ctx.create<ExprStmt>({}, *ret.result);
    auto& update = ctx.create<ExprStmt>({}, inc);
    auto& shared = ctx.create<BlockStmt>({}, Statements{&decl, &first, &update, &ret});
    auto& other = ctx.create<FunctionDecl>({}, f, Parameters{}, &shared);
    auto& second = ctx.create<Module>({}, m, Declarations{&other});
    PassManager fold;
    fold.addCheck("occurrences", [&](ModuleAnalyses& a) {
        auto& ssa = a.get<SSAAnalysis>().at(&f);
        CHECK_EQ(ssa.versions.size(), 2u);
        CHECK_EQ(ssa.versions.front().reads.size(), 2u);
        CHECK_EQ(ssa.versions.back().reads.size(), 1u);
    });
    fold.add("constants", propagateConstants);
    CHECK(&fold.run(ctx, second) == &second);

    auto& take = ctx.create<ExprStmt>({}, b.addressOf(b.local(x)));
    auto& branch = ctx.create<IfStmt>({}, cond, update, nullptr);
    auto inspect = [&](const Stmt& stmt, bool excluded) {
        auto& block = ctx.create<BlockStmt>({}, Statements{&decl, &stmt, &ret});
        auto& func = ctx.create<FunctionDecl>({}, f, Parameters{}, &block);
        auto& input = ctx.create<Module>({}, m, Declarations{&func});
        PassManager checks;
        checks.addCheck("join", [&](ModuleAnalyses& a) {
            auto& ssa = a.get<SSAAnalysis>().at(&f);
            CHECK_EQ(ssa.excluded.contains(&x), excluded);
            if (excluded) CHECK(ssa.versions.empty());
            else {
                CHECK_EQ(ssa.versions.size(), 3u);
                auto& g = a.get<VariableAccessAnalysis>().at(&f);
                for (size_t i = 0; i < g.points.size(); ++i)
                    if (g.points[i].node == ret.result)
                        CHECK_EQ(ssa.versions.at(ssa.readVersion.at(i).value()).incoming.size(), 2u);
            }
        });
        checks.run(ctx, input);
    };
    inspect(take, true);
    inspect(branch, false);
}

TEST_CASE("VariableFlow.RevalidateAfterReplacement") {
    IRContext ctx;
    IRBuilder b(ctx);
    auto& i = b.types.integer(32);
    auto& m = ctx.create<ModuleSymbol>({}, "test");
    auto& f = ctx.create<FunctionSymbol>({}, "f", b.types.function({}, i), &m);
    auto& x = ctx.create<LocalSymbol>({}, "x", i, true, &f);
    auto& decl = ctx.create<VariableDeclStmt>({}, x, &b.integer(i, 1));
    auto& ret = ctx.create<ReturnStmt>({}, f, &b.load(b.local(x)));
    auto& body = ctx.create<BlockStmt>({}, Statements{&decl, &ret});
    auto& fn = ctx.create<FunctionDecl>({}, f, Parameters{}, &body);
    auto& module = ctx.create<Module>({}, m, Declarations{&fn});
    PassManager pm;
    pm.add("remove-init", [&](IRContext& arena, ModuleAnalyses& a) -> const Module& {
        a.get<DefiniteAssignment>();
        return dynamic_cast<const Module&>(rewrite(arena, a.module(), [&](const IRNode& n) -> const IRNode& {
            if (&n == &decl) return arena.create<VariableDeclStmt>({}, x, nullptr);
            return n;
        }));
    });
    CHECK(throwsInvalidArgument([&] { pm.run(ctx, module); }));
}
}

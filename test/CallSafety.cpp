#include "Translater/SafetyQueries.h"
#include "Translater/CallSafety.h"
#include "Parser/EliteGrammar.h"
#include "IR/Traversal.h"
#include "IR/IRBuilder.h"
#include "Translater/SourcePackages.h"
#include "AstTestSupport.h"
#include <zeroerr.h>

namespace {
using namespace Elite;
using namespace Translater;
using namespace Translater::Safety;
TEST_CASE("CallSafety.TypedSource") {
    IR::IRContext ctx;
    auto parser = Sdf::eliteParser();
    auto modules = compileSource(ctx, CALL_SAFETY_CASE, parser);
    REQUIRE_EQ(modules.size(), 1u);
    auto& module = *modules.begin()->second;
    std::map<std::string, const IR::FunctionDecl*> decls;
    for (auto d : module.members)
        if (auto fn = dynamic_cast<const IR::FunctionDecl*>(d)) decls[fn->function.name] = fn;
    auto symbol = [&](const char* name) { return &decls.at(name)->function; };
    FunctionSet modify{symbol("reset")}, read{symbol("inspect")};
    auto domain = modify | read;
    CHECK((modify & read).empty());
    CHECK(modify.subset(domain));
    CHECK(read.complement(domain) == modify);
    CHECK((domain - modify) == read);
    CHECK((modify | modify) == modify);
    FunctionSet active{symbol("bad"), symbol("maybe"), symbol("safe"), symbol("recursive"),
                       symbol("viaCallback"), symbol("viaRead"), symbol("opaque"), symbol("apply")};
    Constraints policies;
    policies.add({active, modify});
    policies.add({active, modify});
    CHECK(throwsInvalidArgument([&] { policies.add({active, read, 0, 2}); }));
    PassManager passes;
    const Results* first = nullptr;
    passes.addCheck("effects", [&](ModuleAnalyses& a) {
        first = &a.get<CallAnalysis>();
        auto verdict = [&](const char* name) { return policies.check(*decls.at(name), *first); };
        CHECK(verdict("bad") == Verdict::Conflict);
        CHECK(verdict("maybe") == Verdict::Unknown);
        CHECK(verdict("safe") == Verdict::Proven);
        CHECK(verdict("recursive") == Verdict::Conflict);
        CHECK(verdict("viaCallback") == Verdict::Conflict);
        CHECK(verdict("viaRead") == Verdict::Proven);
        CHECK(verdict("opaque") == Verdict::Unknown);
        CHECK(verdict("apply") == Verdict::Unknown);
        CHECK(throwsInvalidArgument([&] { policies.verify(*decls.at("opaque"), *first); }));
        auto forwarded = decls.at("returnSecond");
        auto& aliases = first->functions.at(&forwarded->function).effects;
        CHECK(aliases.contains(Access{Effect::ReturnAlias, forwarded->parameters[1]}));
        CHECK(!aliases.contains(Access{Effect::ReturnAlias, forwarded->parameters[0]}));
        const auto& bad = first->functions.at(symbol("bad"));
        CHECK(bad.effects.contains(Access{Effect::Write, decls.at("bad")->parameters[0]}));
        CHECK(!bad.effects.contains(Access{Effect::Write, decls.at("bad")->parameters[1]}));
    });
    passes.addCheck("extra rule", [&](ModuleAnalyses& a) {
        CHECK(first == &a.get<CallAnalysis>());
        policies.add({active, read});
        Constraints reverse;
        reverse.add({active, read});
        reverse.add({active, modify});
        for (auto [name, fn] : decls)
            CHECK(policies.check(*fn, *first) == reverse.check(*fn, *first));
        CHECK(policies.check(*decls.at("safe"), *first) == Verdict::Conflict);
    });
    CHECK(&passes.run(ctx, module) == &module);
    const IR::Module* graph[] = {&module};
    CHECK(analyze(graph, 1).functions.at(symbol("bad")).unknown);

    auto regions = [&](const char* name) {
        std::optional<Verdict> verdict;
        IR::walk(*decls.at(name)->body, [&](const IR::IRNode& n) {
            if (auto c = dynamic_cast<const IR::DirectCallExpr*>(&n); c && &c->function == symbol("copy"))
                verdict = disjoint(*c->arguments.at(0), *c->arguments.at(1));
        });
        return verdict.value();
    };
    CHECK(regions("sameBase") == Verdict::Proven);
    CHECK(regions("adjacent") == Verdict::Proven);
    CHECK(regions("overlap") == Verdict::Conflict);
    CHECK(regions("twoBases") == Verdict::Unknown);
    CHECK(regions("shifted") == Verdict::Proven);
    CHECK(regions("shiftedOverlap") == Verdict::Conflict);

    // Construct UInt64 endpoints directly so front-end literal inference
    // cannot turn the overflow test into an unrelated parse error.
    IR::IRBuilder builder(ctx);
    auto& input = *decls.at("copy")->parameters[0];
    auto& base = builder.load(ctx.create<IR::ParameterRefExpr>({}, input));
    auto& u64 = builder.types.integer(64, false);
    auto& start = ctx.create<IR::UnsignedConstant>({}, u64, UINT64_MAX - 1);
    auto& one = ctx.create<IR::UnsignedConstant>({}, u64, 1);
    auto& two = ctx.create<IR::UnsignedConstant>({}, u64, 2);
    auto& tail = ctx.create<IR::SliceExpr>({}, input.type, base, &start, nullptr);
    auto& ok = ctx.create<IR::SliceExpr>({}, input.type, tail, nullptr, &one);
    auto& overflow = ctx.create<IR::SliceExpr>({}, input.type, tail, nullptr, &two);
    auto& head = ctx.create<IR::SliceExpr>({}, input.type, base, nullptr, &one);
    CHECK(disjoint(ok, head) == Verdict::Proven);
    CHECK(disjoint(overflow, head) == Verdict::Unknown);

    auto a = decls.at("bad")->parameters[0];
    auto b = decls.at("bad")->parameters[1];
    Bound split{std::nullopt, decls.at("recursive")->parameters[1]};
    CHECK(disjoint({a, {0}, {8}}, {a, {4}, {12}}) == Verdict::Conflict);
    CHECK(disjoint({a, {0}, {8}}, {a, {8}, {12}}) == Verdict::Proven);
    CHECK(disjoint({a, {0}, split}, {a, split, {12}}) == Verdict::Proven);
    CHECK(disjoint({a, {0}, {8}}, {b, {8}, {12}}) == Verdict::Unknown);
    CHECK(disjoint({a, {5}, {5}}, {a, {0}, {8}}) == Verdict::Proven);
}
}

namespace {
TEST_CASE("CallSafety.SharedQueries") {
    IR::IRContext ctx;
    auto parser = Sdf::eliteParser();
    auto modules = compileSource(ctx, CALL_SAFETY_CASE, parser);
    auto& module = *modules.begin()->second;
    std::map<std::string, const IR::FunctionDecl*> decls;
    for (auto d : module.members)
        if (auto fn = dynamic_cast<const IR::FunctionDecl*>(d)) decls[fn->function.name] = fn;
    auto symbol = [&](const char* name) { return &decls.at(name)->function; };
    auto known = symbol("known");
    auto param = [&](const char* name, size_t i) { return decls.at(name)->parameters.at(i); };
    auto checkPoint = [&](Queries q, int expected) {
        auto graph = q.accesses(known);
        REQUIRE(graph != nullptr);
        bool seen = false;
        for (size_t i = 0; i < graph->points.size(); ++i) {
            auto& point = graph->points[i];
            if (point.kind != VariableGraph::Kind::Read) continue;
            auto interval = q.range(known, i);
            REQUIRE(interval.has_value());
            CHECK_EQ(interval->low, expected);
            CHECK_EQ(interval->high, expected);
            auto life = q.lifetime(known, i);
            REQUIRE(life.has_value());
            CHECK(life->assignedBefore);
            CHECK(life->liveBefore);
            CHECK(!life->liveAfter);
            CHECK(life->readVersion.has_value());
            CHECK(!life->escapes);
            seen = true;
        }
        CHECK(seen);
        CHECK(!q.range(known, graph->points.size()));
        CHECK(!q.lifetime(known, graph->points.size()));
    };
    PassManager passes;
    const std::set<Invocation>* previous = nullptr;
    const Region* previousRegion = nullptr;
    std::vector<const IR::Expr*> fields, slices;
    IR::walk(*decls.at("fields")->body, [&](const IR::IRNode& n) {
        if (auto field = dynamic_cast<const IR::FieldRefExpr*>(&n)) fields.push_back(field);
    });
    IR::walk(*decls.at("arrays")->body, [&](const IR::IRNode& n) {
        if (auto slice = dynamic_cast<const IR::SliceExpr*>(&n)) slices.push_back(slice);
    });
    REQUIRE_EQ(fields.size(), 2u);
    REQUIRE_EQ(slices.size(), 2u);
    passes.addCheck("consumer A", [&](ModuleAnalyses& a) {
        Queries q(a);
        CHECK(q.cfg(known) == &a.get<IR::ControlFlowAnalysis>().at(known));
        CHECK(q.accesses(known) == &a.get<VariableAccessAnalysis>().at(known));
        CHECK(q.cfg(symbol("foreign")) == nullptr);
        CHECK(q.calls(symbol("opaque")).unknown);
        CHECK(q.writes(symbol("apply")).unknown);
        CHECK(q.returnsAlias(nullptr).unknown);
        CHECK(!q.calls(symbol("bad")).unknown);
        CHECK(q.returnsAlias(symbol("returnSecond")).known.contains(param("returnSecond", 1)));
        CHECK(q.escapes(symbol("identity")).known.contains(param("identity", 0)));
        CHECK(q.reads(symbol("inspect")).known.contains(Region{param("inspect", 0), {}, {}}));
        CHECK(q.writes(symbol("bad")).known.contains(Region{param("bad", 0), {}, {}}));
        CHECK(q.alias(*fields[0], *fields[1]) == Verdict::Proven);
        CHECK(q.alias(*fields[0], *fields[0]) == Verdict::Conflict);
        CHECK(q.alias(*slices[0], *slices[1]) == Verdict::Proven);
        previousRegion = &q.region(*slices[0]);
        previous = &q.calls(symbol("bad")).known;
        CHECK(previous == &a.get<CallAnalysis>().functions.at(symbol("bad")).calls);
        CHECK(!previous->empty());
        checkPoint(q, 42);
    });
    passes.addCheck("consumer B", [&](ModuleAnalyses& a) {
        Queries q(a);
        CHECK(previous == &q.calls(symbol("bad")).known);
        CHECK(previousRegion == &q.region(*slices[0]));
        checkPoint(q, 42);
    });
    passes.add("replace literal", [&](IR::IRContext& arena, ModuleAnalyses& a) -> const IR::Module& {
        return dynamic_cast<const IR::Module&>(IR::rewrite(arena, a.module(), [&](const IR::IRNode& n) -> const IR::IRNode& {
            if (auto c = dynamic_cast<const IR::IntegerConstant*>(&n); c && c->value == 42)
                return arena.create<IR::IntegerConstant>({}, c->type, 43);
            return n;
        }));
    });
    passes.addCheck("after rewrite", [&](ModuleAnalyses& a) { checkPoint(Queries(a), 43); });
    CHECK(&passes.run(ctx, module) != &module);
}
}

namespace {
TEST_CASE("CallSafety.ParametricSummaries") {
    IR::IRContext ctx;
    auto parser = Sdf::eliteParser();
    auto modules = compileSource(ctx, CALL_SAFETY_CASE, parser);
    auto& module = *modules.begin()->second;
    std::map<std::string, const IR::FunctionDecl*> decls;
    for (auto d : module.members)
        if (auto fn = dynamic_cast<const IR::FunctionDecl*>(d)) decls[fn->function.name] = fn;
    auto symbol = [&](const char* name) { return &decls.at(name)->function; };
    auto param = [&](const char* name, size_t i) { return decls.at(name)->parameters.at(i); };
    const IR::Module* graph[] = {&module};
    auto facts = analyze(graph, 4096, {symbol("reset")});
    auto summary = [&](const char* name) -> const Summary& { return facts.functions.at(symbol(name)); };
    auto has = [&](const char* name, Effect effect, size_t slot) {
        return summary(name).effects.contains({effect, param(name, slot)});
    };
    CHECK(has("exported", Effect::Escape, 2));
    CHECK(!has("exported", Effect::Escape, 1));
    CHECK(has("disposeFirst", Effect::Release, 0));
    CHECK(!has("disposeFirst", Effect::Release, 1));
    CHECK(has("returnPointer", Effect::ReturnAlias, 1));
    CHECK(!has("returnPointer", Effect::ReturnAlias, 0));
    CHECK(has("bad", Effect::Invalidate, 0));
    CHECK(!has("bad", Effect::Invalidate, 1));
    CHECK(summary("bad").preconditions.contains(param("bad", 0)));
    CHECK(!summary("bad").preconditions.contains(param("bad", 1)));
    CHECK(summary("opaque").unknown);
    CHECK(!summary("apply").callbacks.empty());
    CHECK(summary("chooseAction").callbacks.empty());
    CHECK(!summary("chooseAction").unknown);
    CHECK(has("chooseAction", Effect::Invalidate, 0));
    CHECK(has("chooseAction", Effect::Release, 0));
    CHECK(!summary("chooseVia").unknown);
    CHECK(has("chooseVia", Effect::Invalidate, 0));
    CHECK(has("oddStep", Effect::Invalidate, 0));
    CHECK_EQ(facts.component.at(symbol("evenStep")), facts.component.at(symbol("oddStep")));
    CHECK(facts.component.at(symbol("reset")) < facts.component.at(symbol("evenStep")));
    CHECK(facts.component.at(symbol("reset")) < facts.component.at(symbol("chooseVia")));
    auto escape = summary("exported").effects.find({Effect::Escape, param("exported", 2)});
    REQUIRE(escape != summary("exported").effects.end());
    auto trace = escape->trace;
    for (auto name : {"exported", "saveVia", "save"}) {
        REQUIRE(trace != nullptr);
        CHECK(trace->caller == symbol(name));
        CHECK(trace->site->origin.line > 0);
        trace = trace->next;
    }
    CHECK(trace == nullptr);
    auto& read = summary("readFirst");
    CHECK_EQ(read.initializedPrefix(param("readFirst", 0), 2), 2u);
    CHECK_EQ(read.initializedPrefix(param("readFirst", 1), 2), 0u);
    CHECK(read.initialized.contains(-1));
    CHECK_EQ(read.initializedPrefix(param("readFirst", 0), -1), 0u);
    CHECK_EQ(read.initializedPrefix(param("readFirst", 0), 7), 0u);
    CHECK_EQ(summary("partial").initializedPrefix(param("partial", 0), 2), 1u);
    CHECK_EQ(summary("missingFirst").initializedPrefix(param("missingFirst", 0), 2), 0u);
    CHECK_EQ(summary("throughLocal").initializedPrefix(param("throughLocal", 0), 2), 2u);
    CHECK_EQ(summary("changedLocal").initializedPrefix(param("changedLocal", 0), 2), 0u);
    CHECK(has("escapeCopy", Effect::Escape, 0));
    CHECK(has("disposeCopy", Effect::Release, 0));
    CHECK(has("aliasCopy", Effect::ReturnAlias, 0));
    auto limited = analyze(graph, 1);
    CHECK(limited.functions.at(symbol("readFirst")).unknown);
    CHECK(limited.functions.at(symbol("readFirst")).initialized.empty());
}
}

#include "Translater/CallSafety.h"
#include "Parser/EliteGrammar.h"
#include "IR/Traversal.h"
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
    CHECK(regions("shifted") == Verdict::Unknown);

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

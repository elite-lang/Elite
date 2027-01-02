// Synthetic Stage 0 IR. Measures the analysis separately from parsing and JIT.
#include "IR/IRBuilder.h"
#include "Translater/CallSafety.h"
#include <chrono>
#include <iostream>
#include <string_view>

using namespace Elite::IR;
using namespace Elite::Translater::Safety;
int main(int argc, char** argv) {
    if (argc != 5) {
        std::cerr << "usage: call_safety_bench functions depth rules chain|tree|shared|recursive\n";
        return 2;
    }
    int count = std::stoi(argv[1]), depth = std::stoi(argv[2]), rules = std::stoi(argv[3]);
    std::string_view shape = argv[4];
    if (count < 1 || depth < 1 || rules < 0 ||
        (shape != "chain" && shape != "tree" && shape != "shared" && shape != "recursive")) return 2;
    IRContext ctx;
    IRBuilder b(ctx);
    auto& module = ctx.create<ModuleSymbol>({}, "bench");
    auto& t = b.types.integer(32);
    auto& sig = b.types.function({&t}, t);
    std::vector<Function> functions;
    for (int i = 0; i < count; ++i)
        functions.push_back(&ctx.create<FunctionSymbol>({}, "f" + std::to_string(i), sig, &module));
    Declarations members;
    for (int i = 0; i < count; ++i) {
        auto f = functions[i];
        auto& p = ctx.create<ParameterSymbol>({}, "p", t, false, f);
        auto& arg = b.load(ctx.create<ParameterRefExpr>({}, p));
        Statements statements;
        auto invoke = [&](int j) {
            auto& call = b.call(*functions.at(j), {&arg});
            statements.push_back(&ctx.create<ExprStmt>({}, call));
        };
        int base = i / depth * depth;
        if (shape == "tree") {
            for (int child : {2*(i-base)+1, 2*(i-base)+2})
                if (child < depth && base+child < count) invoke(base+child);
        } else if (i+1 < count && i+1 < base+depth) {
            invoke(i+1);
            if (shape == "shared" && base != 0) invoke(0);
        } else if (shape == "recursive") invoke(base);
        statements.push_back(&ctx.create<ReturnStmt>({}, *f, &arg));
        auto& body = ctx.create<BlockStmt>({}, std::move(statements));
        members.push_back(&ctx.create<FunctionDecl>({}, *f, Parameters{&p}, &body));
    }
    auto& unit = ctx.create<Module>({}, module, members);
    auto start = std::chrono::steady_clock::now();
    auto results = CallAnalysis{}(unit);
    Constraints constraints;
    for (int i = 0; i < rules; ++i)
        constraints.add({{functions[i%count]}, {functions[(i+1)%count]}});
    size_t conflicts = 0;
    for (auto d : members)
        conflicts += constraints.check(static_cast<const FunctionDecl&>(*d), results) == Verdict::Conflict;
    auto elapsed = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now()-start);
    std::cout << elapsed.count() << "," << results.evaluations << "," << conflicts << "\n";
}

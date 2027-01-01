#include "ControlFlow.h"
#include "Extension.h"

namespace Elite::IR {
namespace {
using Index = ControlFlow::Index;

struct Builder {
    ControlFlow& graph;
    struct Targets { Index leave, repeat; };
    std::unordered_map<const LabelSymbol*, Targets> loops;

    Index add(const IRNode& node, std::vector<Index> successors) {
        graph.vertices.push_back({&node, std::move(successors)});
        return graph.vertices.size() - 1;
    }

    Index cleanups(const Cleanups& actions, Index next) {
        for (auto i = actions.rbegin(); i != actions.rend(); ++i)
            next = statement((*i)->action, next);
        return next;
    }

    Index statement(const Stmt& s, Index next, const ValueExpr* result = nullptr) {
        if (auto b = dynamic_cast<const BlockStmt*>(&s)) {
            next = cleanups(b->onFallthrough, next);
            if (result) next = add(*result, {next});
            ControlFlow::BlockEntries entries{b, std::vector<Index>(b->statements.size()), next};
            for (size_t i = b->statements.size(); i > 0; --i) {
                next = statement(*b->statements[i - 1], next);
                entries.statements[i - 1] = next;
            }
            graph.blocks.push_back(std::move(entries));
        } else if (auto r = dynamic_cast<const ReturnStmt*>(&s)) {
            next = cleanups(r->onExit, ControlFlow::exit);
        } else if (auto jump = dynamic_cast<const JumpStmt*>(&s)) {
            auto it = loops.find(&jump->target);
            if (it == loops.end()) throw std::invalid_argument("Inactive CFG jump target");
            next = cleanups(jump->onExit, dynamic_cast<const BreakStmt*>(jump)
                                          ? it->second.leave : it->second.repeat);
        } else if (auto branch = dynamic_cast<const IfStmt*>(&s)) {
            auto yes = statement(branch->thenBranch, next);
            auto no = branch->elseBranch ? statement(*branch->elseBranch, next) : next;
            return add(s, {yes, no});
        } else if (auto loop = dynamic_cast<const LoopStmt*>(&s)) {
            auto test = dynamic_cast<const WhileStmt*>(loop);
            auto counted = dynamic_cast<const ForStmt*>(loop);
            auto header = add(s, {});
            auto step = counted ? add(counted->step, {header}) : header;
            if (!loops.emplace(&loop->label, Targets{next, step}).second)
                throw std::invalid_argument("Duplicate CFG loop label");
            auto body = statement(loop->body, step);
            loops.erase(&loop->label);
            auto& edges = graph.vertices[header].successors;
            edges.push_back(body);
            if (test) edges.push_back(next);
            if (counted) return statement(counted->init, header);
            return test && test->test != WhileStmt::Test::While ? body : header;
        } else if (auto sw = dynamic_cast<const SwitchStmt*>(&s)) {
            std::vector<Index> arms;
            bool fallback = false;
            for (auto& arm : sw->cases) {
                fallback |= !arm.pattern;
                arms.push_back(statement(arm.body, next));
            }
            if (!fallback && !dynamic_cast<const MatchStmt*>(sw)) arms.push_back(next);
            return add(s, std::move(arms));
        } else if (dynamic_cast<const TryStmt*>(&s) || dynamic_cast<const ThrowStmt*>(&s) ||
                   dynamic_cast<const ExtensionStmt*>(&s)) {
            throw std::invalid_argument("CFG requires lowered exceptions and extension statements");
        }
        // CleanupStmt here registers an action. Only exit edges execute it.
        return add(s, {next});
    }
};
}

ControlFlow::ControlFlow(const BlockStmt& body) : vertices{{nullptr, {}}} {
    entry = Builder{*this}.statement(body, exit);
}

ControlFlow::ControlFlow(const BlockExpr& expr) : vertices{{nullptr, {}}} {
    entry = Builder{*this}.statement(expr.body, exit, &expr.result);
}

std::vector<bool> ControlFlow::reachable() const {
    std::vector<bool> seen(vertices.size());
    std::vector<Index> work{entry};
    while (!work.empty()) {
        auto i = work.back();
        work.pop_back();
        if (seen[i]) continue;
        seen[i] = true;
        for (auto target : vertices[i].successors) work.push_back(target);
    }
    return seen;
}

std::unordered_map<const FunctionSymbol*, ControlFlow> ControlFlowAnalysis::operator()(const Module& m) const {
    std::unordered_map<const FunctionSymbol*, ControlFlow> graphs;
    for (auto member : m.members)
        if (auto fn = dynamic_cast<const FunctionDecl*>(member); fn && fn->body)
            graphs.try_emplace(&fn->function, *fn->body);
    return graphs;
}
}

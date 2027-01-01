#include "DefiniteAssignment.h"
#include "VariableFlow.h"
#include "IR/ControlFlow.h"
#include "IR/Traversal.h"
#include <algorithm>

namespace Elite::Translater {
namespace {
using namespace IR;
using Kind = VariableGraph::Kind;
using Point = VariableGraph::Point;
using Binding = const VariableSymbol*;

// Split statements into ordered accesses. In particular the address of a
// destination is computed before the RHS, and the store takes effect after it.
struct Builder {
    VariableGraph graph;
    size_t cursor = 0;

    size_t add(Kind kind, const IRNode* node, Binding var = nullptr) {
        graph.points.push_back({kind, node, var});
        graph.edges.emplace_back();
        return graph.points.size() - 1;
    }

    void emit(Kind kind, const IRNode& node, Binding var) {
        if (!var) return;
        auto id = add(kind, &node, var);
        graph.edges[cursor].push_back(id);
        cursor = id;
    }

    void splice(const ControlFlow& cfg) {
        std::vector<size_t> ids;
        for (auto& v : cfg.vertices) ids.push_back(add(Kind::Boundary, v.node));
        graph.edges[cursor].push_back(ids[cfg.entry]);
        for (size_t i = 0; i < ids.size(); ++i) {
            const auto& v = cfg.vertices[i];
            cursor = ids[i];
            if (v.node) statement(*v.node);
            auto branch = dynamic_cast<const IfStmt*>(v.node);
            auto loop = dynamic_cast<const WhileStmt*>(v.node);
            for (size_t j = 0; j < v.successors.size(); ++j) {
                auto target = ids[v.successors[j]];
                if (branch || loop) {
                    auto condition = branch ? &branch->condition : &loop->condition;
                    bool truth = (j == 0) != (loop && loop->test == WhileStmt::Test::DoUntil);
                    if (auto literal = dynamic_cast<const BoolConstant*>(condition);
                        literal && literal->value != truth) continue;
                    auto guard = add(Kind::Boundary, nullptr);
                    graph.assumptions[guard] = {condition, truth};
                    graph.edges[guard].push_back(target);
                    target = guard;
                }
                graph.edges[cursor].push_back(target);
            }
        }
        cursor = ids[ControlFlow::exit];
    }

    void statement(const IRNode& n) {
        if (auto x = dynamic_cast<const Expr*>(&n)) expr(*x);
        else if (auto x = dynamic_cast<const VariableDeclStmt*>(&n)) {
            if (x->initializer) expr(*x->initializer);
            emit(x->initializer ? Kind::Define : Kind::Declare, n, &x->variable);
        } else if (auto x = dynamic_cast<const ExprStmt*>(&n)) expr(x->expression);
        else if (auto x = dynamic_cast<const FreeStmt*>(&n)) expr(x->target);
        else if (auto x = dynamic_cast<const ReturnStmt*>(&n)) {
            if (x->result) expr(*x->result);
        } else if (auto x = dynamic_cast<const IfStmt*>(&n)) expr(x->condition);
        else if (auto x = dynamic_cast<const WhileStmt*>(&n)) expr(x->condition);
        else if (auto x = dynamic_cast<const SwitchStmt*>(&n)) expr(x->subject);
        // Branch bodies and cleanup actions already have their own vertices.
    }

    Binding address(const PlaceExpr& p) {
        if (auto r = dynamic_cast<const LocalRefExpr*>(&p)) return &r->variable;
        if (auto r = dynamic_cast<const ParameterRefExpr*>(&p)) return &r->variable;
        if (auto f = dynamic_cast<const FieldRefExpr*>(&p)) return address(f->object);
        if (auto x = dynamic_cast<const IndexExpr*>(&p)) {
            auto root = address(x->object);
            if (x->object.type.kind != TypeKind::Array) {
                // The handle is read. A store through it does not redefine it.
                emit(Kind::Read, x->object, root);
                root = nullptr;
            }
            for (auto index : x->indices) expr(*index);
            return root;
        }
        if (auto d = dynamic_cast<const DereferenceExpr*>(&p)) expr(d->pointer);
        if (auto t = dynamic_cast<const MaterializeExpr*>(&p)) expr(t->value);
        return nullptr;
    }

    void store(const PlaceExpr& place, const Expr& node, const Expr* rhs, bool update) {
        auto v = address(place);
        if (update) emit(Kind::Read, place, v);
        if (rhs) expr(*rhs);
        bool whole = dynamic_cast<const LocalRefExpr*>(&place) || dynamic_cast<const ParameterRefExpr*>(&place);
        emit(whole ? Kind::Define : Kind::PartialWrite, node, v);
    }

    void branches(const Expr& e, const Values& alternatives) {
        auto start = cursor;
        auto join = add(Kind::Boundary, &e);
        for (auto arm : alternatives) {
            cursor = start;
            if (arm) expr(*arm);
            graph.edges[cursor].push_back(join);
        }
        cursor = join;
    }

    void expr(const Expr& e) {
        if (auto x = dynamic_cast<const AssignExpr*>(&e)) store(x->target, e, &x->value, false);
        else if (auto x = dynamic_cast<const PostfixExpr*>(&e)) store(x->target, e, nullptr, true);
        else if (auto x = dynamic_cast<const PointerUpdateExpr*>(&e)) store(x->target, e, &x->offset, true);
        else if (auto x = dynamic_cast<const LetExpr*>(&e)) {
            expr(x->initializer);
            emit(Kind::Define, e, &x->variable);
            expr(x->body);
        } else if (auto x = dynamic_cast<const BlockExpr*>(&e)) splice(ControlFlow(*x));
        else if (auto x = dynamic_cast<const LogicalExpr*>(&e)) {
            expr(x->left);
            if (auto literal = dynamic_cast<const BoolConstant*>(&x->left)) {
                if (literal->value == (x->operation == LogicalOp::And)) expr(x->right);
            } else branches(e, {&x->right, nullptr});
        } else if (auto x = dynamic_cast<const ConditionalExpr*>(&e)) {
            expr(x->condition);
            branches(e, {&x->thenValue, &x->elseValue});
        } else if (auto x = dynamic_cast<const MatchExpr*>(&e)) {
            expr(x->subject);
            Values arms;
            for (auto& arm : x->cases) arms.push_back(&arm.body);
            branches(e, arms);
        } else if (auto x = dynamic_cast<const AddressOfExpr*>(&e)) emit(Kind::Address, e, address(x->place));
        else if (auto x = dynamic_cast<const BorrowExpr*>(&e)) emit(Kind::Address, e, address(x->place));
        else if (auto load = dynamic_cast<const LoadExpr*>(&e)) emit(Kind::Read, e, address(load->place));
        else if (auto p = dynamic_cast<const PlaceExpr*>(&e)) emit(Kind::Read, e, address(*p));
        else forEachChild(e, [&](const IRNode& child) { expr(dynamic_cast<const Expr&>(child)); });
    }

    VariableGraph build(const ControlFlow& cfg, const FunctionDecl* fn = nullptr) {
        graph.entry = cursor = add(Kind::Boundary, fn);
        if (fn) {
            for (auto v : fn->parameters) emit(Kind::Define, *v, v);
            for (auto v : fn->captures) emit(Kind::Define, *v, v);
        }
        splice(cfg);
        return std::move(graph);
    }
};

bool uses(const Point& p) {
    return p.kind == Kind::Read || p.kind == Kind::Address || p.kind == Kind::PartialWrite;
}

VariableSets analyzeSets(const VariableGraph& g, Direction direction) {
    const bool backward = direction == Direction::Backward;
    auto transfer = [&](size_t i, BindingSet vars) {
        auto& p = g.points[i];
        if (p.kind == Kind::Declare || (backward && p.kind == Kind::Define)) vars.erase(p.binding);
        else if (p.kind == Kind::Define || (backward && uses(p))) vars.insert(p.binding);
        return vars;
    };
    auto join = [&](size_t, BindingSet left, const BindingSet& right) {
        if (backward) left.insert(right.begin(), right.end());
        else std::erase_if(left, [&](Binding v) { return !right.contains(v); });
        return left;
    };
    VariableSets result;
    auto& input = backward ? result.out : result.in;
    auto& output = backward ? result.in : result.out;
    input = solveFlow(g.edges, g.entry, direction, BindingSet{}, transfer, join);
    output.resize(input.size());
    for (size_t i = 0; i < input.size(); ++i)
        if (input[i]) output[i] = transfer(i, *input[i]);
    return result;
}

DefinitionLinks link(const VariableGraph& g) {
    using Definitions = DefinitionLinks::Sites;
    auto facts = solveFlow(g.edges, g.entry, Direction::Forward, Definitions{},
        [&](size_t i, Definitions defs) {
            auto& p = g.points[i];
            if (p.kind == Kind::Declare) defs.erase(p.binding);
            if (p.kind == Kind::Define) defs[p.binding] = {i};
            if (p.kind == Kind::PartialWrite) defs[p.binding].insert(i);
            return defs;
        },
        [](size_t, Definitions left, const Definitions& right) {
            for (auto& [v, sites] : right) left[v].insert(sites.begin(), sites.end());
            return left;
        });
    DefinitionLinks links;
    links.useDefs.resize(facts.size());
    links.defUses.resize(facts.size());
    for (size_t i = 0; i < facts.size(); ++i) {
        const auto& p = g.points[i];
        if (!facts[i] || !uses(p)) continue;
        auto& sites = links.useDefs[i];
        if (auto it = facts[i]->find(p.binding); it != facts[i]->end()) sites = it->second;
        for (auto def : sites) links.defUses[def].insert(i);
    }
    links.in = std::move(facts);
    return links;
}

bool scalar(const Type& t) {
    return t.kind != TypeKind::Struct && t.kind != TypeKind::Array && t.kind != TypeKind::Tuple;
}

void diagnose(const VariableGraph& g, const VariableSets& facts) {
    for (size_t i = 0; i < g.points.size(); ++i) {
        auto& p = g.points[i];
        if (!uses(p) || !facts.in[i] || !scalar(p.binding->type) || facts.in[i]->contains(p.binding)) continue;
        const auto& o = p.node->origin;
        throw std::invalid_argument((o.file.empty() ? "" : o.file + ":") + std::to_string(o.line) + ":" + std::to_string(o.column) +
                                    ": possibly uninitialized variable: " + p.binding->name);
    }
}

bool needsCheck(const IRNode& root) {
    bool needed = false;
    std::set<const IRNode*> visited;
    Visit scan = [&](const IRNode& n) {
        if (needed || !visited.insert(&n).second) return;
        if (auto v = dynamic_cast<const VariableDeclStmt*>(&n))
            needed = !v->initializer && scalar(v->variable.type);
        if (!needed) forEachChild(n, scan);
    };
    scan(root);
    return needed;
}
}

ByFunction<VariableGraph> VariableAccessAnalysis::operator()(ModuleAnalyses& a) const {
    auto& cfg = a.get<ControlFlowAnalysis>();
    ByFunction<VariableGraph> result;
    for (auto member : a.module().members)
        if (auto fn = dynamic_cast<const FunctionDecl*>(member); fn && fn->body)
            result.emplace(&fn->function, Builder{}.build(cfg.at(&fn->function), fn));
    return result;
}

ByFunction<VariableSets> DefiniteAssignment::operator()(ModuleAnalyses& a) const {
    ByFunction<VariableSets> result;
    for (auto& [fn, g] : a.get<VariableAccessAnalysis>()) result.emplace(fn, analyzeSets(g, Direction::Forward));
    return result;
}

ByFunction<VariableSets> Liveness::operator()(ModuleAnalyses& a) const {
    ByFunction<VariableSets> result;
    for (auto& [fn, g] : a.get<VariableAccessAnalysis>()) result.emplace(fn, analyzeSets(g, Direction::Backward));
    return result;
}

namespace {
VariableSSA buildSSA(const VariableGraph& g, const VariableSets& live, const VariableSets& assigned) {
    VariableSSA result;
    const size_t count = g.points.size();
    result.predecessors.resize(count);
    result.readVersion.resize(count);
    result.writeVersion.resize(count);
    for (size_t i = 0; i < count; ++i) {
        if (!live.in[i]) continue;
        for (auto next : g.edges[i]) result.predecessors[next].push_back(i);
        auto [kind, node, v] = g.points[i];
        if (v && (!scalar(v->type) || kind == Kind::Address || kind == Kind::PartialWrite ||
                  (kind == Kind::Read && !assigned.in[i]->contains(v))))
            result.excluded.insert(v);
    }

    // Visit each reachable point once. At a join reserve live phi results
    // before following successors, so even a backedge can refer to them.
    std::vector<std::map<Binding, size_t>> out(count);
    std::vector<size_t> order{g.entry}, phis;
    std::vector<bool> seen(count);
    seen[g.entry] = true;
    for (size_t cursor = 0; cursor < order.size(); ++cursor) {
        auto i = order[cursor];
        auto& pred = result.predecessors[i];
        auto define = [&](Binding v) {
            size_t id = result.versions.size();
            result.versions.push_back({v, i, {}, {}, {}});
            out[i][v] = id;
            return id;
        };
        for (auto v : *live.in[i]) {
            if (result.excluded.contains(v)) continue;
            if (pred.size() > 1) phis.push_back(define(v));
            else out[i][v] = out.at(pred.at(0)).at(v);
        }
        auto& p = g.points[i];
        if (p.binding && !result.excluded.contains(p.binding)) {
            if (p.kind == Kind::Define) result.writeVersion[i] = define(p.binding);
            if (p.kind == Kind::Read) {
                auto id = out[i].at(p.binding);
                result.readVersion[i] = id;
                result.versions[id].reads.insert(i);
            }
        }
        for (auto next : g.edges[i]) {
            if (seen[next]) continue;
            seen[next] = true;
            order.push_back(next);
        }
    }
    for (auto id : phis) {
        auto& phi = result.versions[id];
        for (auto pred : result.predecessors[phi.point]) {
            auto input = out[pred].at(phi.binding);
            phi.incoming.emplace(pred, input);
            result.versions[input].phiUsers.insert(id);
        }
    }
    return result;
}
}

ByFunction<VariableSSA> SSAAnalysis::operator()(ModuleAnalyses& a) const {
    ByFunction<VariableSSA> result;
    auto& live = a.get<Liveness>();
    auto& assigned = a.get<DefiniteAssignment>();
    for (auto& [fn, g] : a.get<VariableAccessAnalysis>())
        result.emplace(fn, buildSSA(g, live.at(fn), assigned.at(fn)));
    return result;
}

ByFunction<DefinitionLinks> ReachingDefinitions::operator()(ModuleAnalyses& a) const {
    ByFunction<DefinitionLinks> result;
    for (auto& [fn, g] : a.get<VariableAccessAnalysis>()) result.emplace(fn, link(g));
    return result;
}

void checkDefiniteAssignment(ModuleAnalyses& a) {
    checkFunctionFlow(a);
    if (!needsCheck(a.module())) return;
    auto& facts = a.get<DefiniteAssignment>();
    for (auto member : a.module().members)
        if (auto fn = dynamic_cast<const FunctionDecl*>(member); fn && fn->body)
            diagnose(a.get<VariableAccessAnalysis>().at(&fn->function), facts.at(&fn->function));
}

void checkDefiniteAssignment(const IR::BlockStmt& block) {
    if (!needsCheck(block)) return;
    auto g = Builder{}.build(ControlFlow(block));
    diagnose(g, analyzeSets(g, Direction::Forward));
}

void forEachAccess(ModuleAnalyses& a, const std::function<void(const VariableGraph::Point&,
                   bool, bool, size_t, size_t)>& callback) {
    auto& assigned = a.get<DefiniteAssignment>();
    auto& live = a.get<Liveness>();
    auto& links = a.get<ReachingDefinitions>();
    for (auto member : a.module().members) {
        auto fn = dynamic_cast<const FunctionDecl*>(member);
        if (!fn || !fn->body) continue;
        auto f = &fn->function;
        auto& graph = a.get<VariableAccessAnalysis>().at(f);
        for (size_t i = 0; i < graph.points.size(); ++i) {
            auto& p = graph.points[i];
            auto& before = assigned.at(f).in[i];
            if (!p.binding || !before) continue;
            callback(p, before->contains(p.binding), live.at(f).out[i]->contains(p.binding),
                     links.at(f).useDefs[i].size(), links.at(f).defUses[i].size());
        }
    }
}
}

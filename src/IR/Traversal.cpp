#include "Traversal.h"
#include "CloneFunction.h"
#include "Schema.h"
#include <optional>
#include <typeindex>
#include <algorithm>
#include <unordered_set>

namespace Elite::IR {
// Refinements are facts about the current function's descriptor. A token
// comparison between two constants must never authorize reading erased storage.
static bool readsDescriptor(const ValueExpr& value, const ParameterSymbol& descriptor) {
    auto load = dynamic_cast<const LoadExpr*>(&value);
    auto ref = load ? dynamic_cast<const ParameterRefExpr*>(&load->place) : nullptr;
    return ref && &ref->variable == &descriptor && descriptor.type.kind == TypeKind::RuntimeType;
}

TypeGuard typeGuard(const ValueExpr& condition, const ParameterSymbol& descriptor) {
    auto cmp = dynamic_cast<const CompareExpr*>(&condition);
    if (!cmp || (cmp->operation != CompareOp::Equal && cmp->operation != CompareOp::NotEqual)) return {};
    auto token = dynamic_cast<const TypeValueExpr*>(&cmp->right);
    if (token && readsDescriptor(cmp->left, descriptor))
        return {&token->represented, cmp->operation == CompareOp::Equal};
    token = dynamic_cast<const TypeValueExpr*>(&cmp->left);
    if (token && readsDescriptor(cmp->right, descriptor))
        return {&token->represented, cmp->operation == CompareOp::Equal};
    return {};
}

namespace {
[[noreturn]] void invalid(const IRNode& n, const std::string& why) {
    const auto& o = n.origin;
    auto where = o.file.empty() ? "" : o.file + ":" + std::to_string(o.line) + ":" +
                                       std::to_string(o.column) + ": ";
    throw std::invalid_argument(where + "IR node " + std::to_string(n.id) + ": " + why);
}

template<class T>
constexpr bool structural = std::is_base_of_v<Expr, T> || std::is_base_of_v<Stmt, T> ||
                            std::is_base_of_v<Declaration, T>;

using Results = std::unordered_map<const IRNode*, const IRNode*>;

// One constructor schema drives both edge enumeration and immutable rebuilding.
// Only materialize replacement vectors when a child actually changed.
struct Edges {
    const Visit& visit;
    IRContext* context = nullptr;
    const Results* results = nullptr;
    bool changed = false;
    const Results* bindings = nullptr;

    template<class T> void scan(const T& x) {
        if constexpr (structural<T>) {
            visit(x);
            if (results && results->at(&x) != &x) changed = true;
        }
    }
    template<class T> void scan(const T* p) { if (p) scan(*p); }
    template<class T> void scan(const std::vector<const T*>& items) {
        for (auto p : items) {
            if (!p) throw std::invalid_argument("Null IR child");
            scan(*p);
        }
    }
    template<class Arm> void scan(const std::vector<Arm>& arms) {
        for (auto& arm : arms) {
            scan(arm.pattern);
            scan(arm.body);
        }
    }

    template<class T> const T& mapped(const T& x) const {
        if constexpr (std::is_base_of_v<Symbol, T>) {
            if (bindings)
                if (auto found = bindings->find(&x); found != bindings->end())
                    return dynamic_cast<const T&>(*found->second);
        } else if constexpr (structural<T>) {
            auto result = dynamic_cast<const T*>(results->at(&x));
            if (!result) invalid(x, "replacement incompatible with parent");
            return *result;
        }
        return x;
    }
    template<class T> const T* mapped(const T* p) const { return p ? &mapped(*p) : nullptr; }
    template<class T> auto mapped(const std::vector<const T*>& items) const {
        std::vector<const T*> out;
        out.reserve(items.size());
        for (auto p : items) out.push_back(mapped(p));
        return out;
    }
    template<class Arm> auto mapped(const std::vector<Arm>& arms) const {
        std::vector<Arm> out;
        out.reserve(arms.size());
        for (auto& arm : arms) out.push_back({mapped(arm.pattern), mapped(arm.body)});
        return out;
    }

    template<class T, class... Args>
    const IRNode& fields(const T& x, const Args&... args) {
        (scan(args), ...);
        if (!changed) return x;
        auto origin = x.origin;
        origin.generatedFrom = x.id;
        return context->create<T>(std::move(origin), mapped(args)...);
    }

    const IRNode& apply(const IRNode& n) {
        return describe(n, [&](const auto& node, const auto&... args) -> const IRNode& {
            return fields(node, args...);
        });
    }
};

void compatible(const IRNode& old, const IRNode& next) {
    old.context.check(next);
    if (auto e = dynamic_cast<const Expr*>(&old)) {
        auto replacement = dynamic_cast<const Expr*>(&next);
        if (!replacement || &e->type != &replacement->type ||
            bool(dynamic_cast<const ValueExpr*>(e)) != bool(dynamic_cast<const ValueExpr*>(replacement)))
            invalid(old, "rewrite changes expression type or category");
        if (auto place = dynamic_cast<const PlaceExpr*>(e)) {
            auto other = dynamic_cast<const PlaceExpr*>(replacement);
            if (!other || place->writable != other->writable) invalid(old, "rewrite changes access");
        }
    } else if (auto decl = dynamic_cast<const Declaration*>(&old)) {
        auto other = dynamic_cast<const Declaration*>(&next);
        if (!other || typeid(old) != typeid(next) || &decl->symbol != &other->symbol)
            invalid(old, "rewrite changes declaration identity");
    } else if (!dynamic_cast<const Stmt*>(&next)) invalid(old, "expected statement");
}
}

NodeKind kindOf(const IRNode& n) {
    static const std::unordered_map<std::type_index, NodeKind> kinds{
#define ELITE_IR_NODE(T, ...) {typeid(T), NodeKind::T},
#include "Nodes.def"
#undef ELITE_IR_NODE
    };
    auto it = kinds.find(typeid(n));
    if (it == kinds.end()) invalid(n, "unknown structural node");
    return it->second;
}

std::string_view nodeName(NodeKind kind) {
    switch (kind) {
#define ELITE_IR_NODE(T, ...) case NodeKind::T: return #T;
#include "Nodes.def"
#undef ELITE_IR_NODE
    }
    throw std::invalid_argument("Unknown IR node kind");
}

std::size_t kindCount() {
    std::size_t count = 0;
#define ELITE_IR_NODE(T, ...) ++count;
#include "Nodes.def"
#undef ELITE_IR_NODE
    return count;
}

NodeKind kindAt(std::size_t index) {
    std::size_t current = 0;
#define ELITE_IR_NODE(T, ...) if (current++ == index) return NodeKind::T;
#include "Nodes.def"
#undef ELITE_IR_NODE
    throw std::invalid_argument("IR kind index out of bounds");
}

std::optional<NodeKind> findKind(std::string_view name) {
#define ELITE_IR_NODE(T, ...) if (name == #T) return NodeKind::T;
#include "Nodes.def"
#undef ELITE_IR_NODE
    return {};
}

std::span<const std::string_view> fieldsOf(NodeKind kind) {
    switch (kind) {
#define ELITE_IR_FIELDS(T, ...) case NodeKind::T: { \
    static constexpr std::string_view fields[] = { __VA_ARGS__ }; \
    return fields; \
}
#include "Fields.def"
#undef ELITE_IR_FIELDS
    }
    throw std::invalid_argument("Unknown IR node kind");
}

void forEachChild(const IRNode& node, const Visit& visit) {
    Edges{visit}.apply(node);
}

void walk(const IRNode& node, const Visit& visit, WalkOrder order) {
    if (order == WalkOrder::PreOrder) visit(node);
    forEachChild(node, [&](const IRNode& child) { walk(child, visit, order); });
    if (order == WalkOrder::PostOrder) visit(node);
}

static void freshLocals(IRContext& ctx, const FunctionDecl& src, const Symbol& dst, Results& bindings) {
    walk(*src.body, [&](const IRNode& n) {
        if (auto decl = dynamic_cast<const VariableDeclStmt*>(&n)) {
            auto& v = decl->variable;
            bindings.emplace(&v, &ctx.create<LocalSymbol>(v.origin, v.name, v.type, v.writable, &dst));
        }
        if (auto let = dynamic_cast<const LetExpr*>(&n)) {
            auto& v = let->variable;
            bindings.emplace(&v, &ctx.create<LocalSymbol>(v.origin, v.name, v.type, v.writable, &dst));
        }
        if (auto cleanup = dynamic_cast<const CleanupStmt*>(&n)) {
            auto& l = cleanup->region;
            bindings.emplace(&l, &ctx.create<LabelSymbol>(l.origin, l.name, &dst));
        }
        if (auto loop = dynamic_cast<const LoopStmt*>(&n)) {
            auto& l = loop->label;
            bindings.emplace(&l, &ctx.create<LabelSymbol>(l.origin, l.name, &dst));
        }
    });
}

const FunctionDecl& cloneFunction(IRContext& ctx, const FunctionDecl& src, const FunctionSymbol& dst) {
    ctx.check(src);
    ctx.check(dst);
    if (!src.body || !src.captures.empty() || &src.function.signature != &dst.signature)
        invalid(src, "functionOf requires a concrete function body without captures");
    Results bindings{{&src.function, &dst}}, copies;
    Parameters params;
    for (auto p : src.parameters) {
        auto& next = ctx.create<ParameterSymbol>(p->origin, p->name, p->type, p->writable, &dst);
        bindings.emplace(p, &next);
        params.push_back(&next);
    }
    freshLocals(ctx, src, dst.frame, bindings);
    Visit copy = [&](const IRNode& n) {
        if (copies.contains(&n)) return;
        copies.emplace(&n, &Edges{copy, &ctx, &copies, true, &bindings}.apply(n));
    };
    copy(*src.body);
    auto& body = dynamic_cast<const BlockStmt&>(*copies.at(src.body));
    auto& decl = ctx.create<FunctionDecl>(dst.origin, dst, std::move(params), &body, false);
    verify(decl);
    return decl;
}

// An inline site is a value block. A labelled one-shot loop gives every
// return a single local exit, even when it occurs inside a nested loop.
const BlockExpr& inlineFunction(IRContext& ctx, IRBuilder& builder, const FunctionDecl& fn, const Symbol& scope,
                                const Values& inputs, const Values& captures, Origin at) {
    if (!fn.body || fn.captures.size() != captures.size() || fn.parameters.size() != inputs.size())
        invalid(fn, "inline requires a concrete body with all arguments");
    Results bindings, copies;
    freshLocals(ctx, fn, scope, bindings);
    Statements statements;
    auto bind = [&](const Parameters& params, const Values& values) {
        for (size_t i = 0; i < params.size(); ++i) {
            auto param = params[i];
            auto& tmp = ctx.create<LocalSymbol>(at, param->name, param->type, param->writable, &scope);
            statements.push_back(&ctx.create<VariableDeclStmt>(at, tmp, values[i]));
            bindings.emplace(param, &tmp);
        }
    };
    bind(fn.captures, captures);
    bind(fn.parameters, inputs);
    auto& exit = ctx.create<LabelSymbol>(at, "$inline", &scope);
    auto& type = fn.function.signature.result;
    const LocalSymbol* slot = nullptr;
    if (type.kind != TypeKind::Void) {
        slot = &ctx.create<LocalSymbol>(at, "$result", type, true, &scope);
        statements.push_back(&ctx.create<VariableDeclStmt>(at, *slot, nullptr));
    }
    Visit copy = [&](const IRNode& n) {
        if (copies.contains(&n)) return;
        if (auto ref = dynamic_cast<const ParameterRefExpr*>(&n)) {
            auto& local = dynamic_cast<const LocalSymbol&>(*bindings.at(&ref->variable));
            copies.emplace(&n, &ctx.create<LocalRefExpr>(n.origin, local));
            return;
        }
        auto& next = Edges{copy, &ctx, &copies, true, &bindings}.apply(n);
        if (auto ret = dynamic_cast<const ReturnStmt*>(&next)) {
            Statements leave;
            if (slot) leave.push_back(&ctx.create<ExprStmt>(ret->origin,
                builder.assign(builder.local(*slot), *ret->result)));
            leave.push_back(&ctx.create<BreakStmt>(ret->origin, exit, ret->onExit));
            copies.emplace(&n, &ctx.create<BlockStmt>(ret->origin, std::move(leave)));
        } else copies.emplace(&n, &next);
    };
    copy(*fn.body);
    auto& body = dynamic_cast<const BlockStmt&>(*copies.at(fn.body));
    auto& stop = ctx.create<BoolConstant>(at, builder.types.primitive(TypeKind::Bool), false);
    statements.push_back(&ctx.create<WhileStmt>(at, exit, stop, body, WhileStmt::Test::DoWhile));
    auto& block = ctx.create<BlockStmt>(at, std::move(statements));
    const ValueExpr* result = slot ? static_cast<const ValueExpr*>(&builder.load(builder.local(*slot)))
                                   : &ctx.create<VoidExpr>(at, type);
    return ctx.create<BlockExpr>(at, block, *result);
}

const IRNode& rewrite(IRContext& ctx, const IRNode& root, const Rewrite& rule) {
    return rewriteWithOriginal(ctx, root, [&](const IRNode&, const IRNode& rebuilt) -> const IRNode& {
        return rule(rebuilt);
    });
}

const IRNode& rewriteWithOriginal(IRContext& ctx, const IRNode& root, const RewriteWithOriginal& rule) {
    Results results;
    Visit descend = [&](const IRNode& n) {
        ctx.check(n);
        if (auto [it, fresh] = results.emplace(&n, nullptr); !fresh) {
            if (!it->second) invalid(n, "cyclic IR");
            return;
        }
        const auto& rebuilt = Edges{descend, &ctx, &results}.apply(n);
        const auto& next = rule(n, rebuilt);
        compatible(n, next);
        results.at(&n) = &next;
    };
    descend(root);
    const auto& result = *results.at(&root);
    verify(result);
    return result;
}

namespace {
const Type* arrayElement(const Type& t) {
    if (auto a = dynamic_cast<const ArrayType*>(&t)) return &a->element;
    if (auto a = dynamic_cast<const HeapArrayType*>(&t)) return &a->element;
    if (auto a = dynamic_cast<const SliceType*>(&t)) return &a->element;
    return nullptr;
}

void checkExpr(const Expr& e) {
    auto require = [&](bool valid, const char* why) { if (!valid) invalid(e, why); };
    auto kind = e.type.kind;
    if (auto x = dynamic_cast<const LoadExpr*>(&e)) {
        require(&x->place.type == &e.type && kind != TypeKind::Void, "invalid load");
    } else if (auto x = dynamic_cast<const AddressOfExpr*>(&e)) {
        auto p = dynamic_cast<const PointerType*>(&e.type);
        require(p && &p->element == &x->place.type && (!p->writable || x->place.writable), "invalid address");
    } else if (auto x = dynamic_cast<const BorrowExpr*>(&e)) {
        auto p = dynamic_cast<const PointerType*>(&e.type);
        auto r = dynamic_cast<const ReferenceType*>(&e.type);
        require((p && &p->element == &x->place.type && (!p->writable || x->place.writable)) ||
                (r && &r->element == &x->place.type && (!r->writable || x->place.writable)), "invalid borrow");
    } else if (auto x = dynamic_cast<const BinaryExpr*>(&e)) {
        require(&x->left.type == &e.type && &x->right.type == &e.type, "binary operand type mismatch");
        auto op = x->operation;
        require(kind == TypeKind::Integer || (kind == TypeKind::String && op == BinaryOp::Add) ||
                (kind == TypeKind::Float && (op == BinaryOp::Add || op == BinaryOp::Subtract ||
                 op == BinaryOp::Multiply || op == BinaryOp::Divide)), "invalid binary operation");
    } else if (auto x = dynamic_cast<const LogicalExpr*>(&e)) {
        require(kind == TypeKind::Bool && &x->left.type == &e.type && &x->right.type == &e.type,
                "expected boolean operands");
    } else if (auto x = dynamic_cast<const CompareExpr*>(&e)) {
        auto a = dynamic_cast<const PointerType*>(&x->left.type);
        auto b = dynamic_cast<const PointerType*>(&x->right.type);
        require(kind == TypeKind::Bool && (&x->left.type == &x->right.type ||
                (a && b && &a->element == &b->element)), "invalid comparison");
    } else if (auto x = dynamic_cast<const UnaryExpr*>(&e)) {
        if (x->operation == UnaryOp::Length)
            require(kind == TypeKind::Integer && (arrayElement(x->operand.type) ||
                    x->operand.type.kind == TypeKind::String), "invalid length");
        else require(&x->operand.type == &e.type, "unary operand type mismatch");
    } else if (auto x = dynamic_cast<const DereferenceExpr*>(&e)) {
        auto p = dynamic_cast<const PointerType*>(&x->pointer.type);
        require(p && &p->element == &e.type && (!x->writable || p->writable), "invalid dereference");
    } else if (auto x = dynamic_cast<const ArrayExpr*>(&e)) {
        auto a = dynamic_cast<const ArrayType*>(&e.type);
        require(a && a->length == x->elements.size(), "array length mismatch");
        for (auto item : x->elements) require(item && &item->type == &a->element, "array element mismatch");
    } else if (auto x = dynamic_cast<const IndexExpr*>(&e)) {
        const auto& base = x->object.type;
        auto fixed = dynamic_cast<const ArrayType*>(&base);
        auto heap = dynamic_cast<const HeapArrayType*>(&base);
        auto rank = fixed ? fixed->shape.size() : heap ? heap->rank : 1;
        require(x->indices.size() == 1 || x->indices.size() == rank, "invalid index rank");
        for (auto i : x->indices) require(i && i->type.kind == TypeKind::Integer, "invalid index");
        if (base.kind == TypeKind::String) {
            auto byte = dynamic_cast<const IntegerType*>(&e.type);
            require(byte && byte->bits == 8 && !byte->isSigned, "invalid string index type");
        } else require(arrayElement(base) == &e.type, "invalid indexed element");
    } else if (auto x = dynamic_cast<const SliceExpr*>(&e)) {
        for (auto bound : {x->lower, x->upper})
            require(!bound || bound->type.kind == TypeKind::Integer, "invalid slice bound");
        const auto& base = x->object.type;
        if (base.kind == TypeKind::String || e.type.kind == TypeKind::String) {
            if (&base != &e.type) {
                auto view = dynamic_cast<const SliceType*>(base.kind == TypeKind::String ? &e.type : &base);
                auto byte = view ? dynamic_cast<const IntegerType*>(&view->element) : nullptr;
                require(byte && byte->bits == 8 && !byte->isSigned && !view->writable &&
                        !x->lower && !x->upper, "invalid string view conversion");
            }
        } else {
            auto view = dynamic_cast<const SliceType*>(&e.type);
            require(view && &view->element == arrayElement(base), "invalid slice element");
            if (auto parent = dynamic_cast<const SliceType*>(&base))
                require(!view->writable || parent->writable, "slice increases write access");
            else {
                auto source = dynamic_cast<const LoadExpr*>(&x->object);
                require(source && !dynamic_cast<const MaterializeExpr*>(&source->place) &&
                        (!view->writable || source->place.writable || base.kind == TypeKind::HeapArray),
                        "invalid slice storage");
            }
        }
    } else if (auto x = dynamic_cast<const ExtensionExpr*>(&e)) {
        require(x->operation.verify(e.type, x->operands), "extension verification failed");
    }
}

struct Verifier {
    const IRContext& context;
    const FunctionSymbol* function = nullptr;
    std::vector<const LabelSymbol*> loops;
    // A shared subtree may have different valid control targets in another scope.
    std::unordered_set<const IRNode*> checked;
    std::unordered_set<const IRNode*> active;

    std::vector<const VariableSymbol*> bindings;
    std::unordered_map<const FunctionSymbol*, const FunctionDecl*> functions;

    const ParameterSymbol* descriptor = nullptr;
    const Type* erased = nullptr;
    const Type* refined = nullptr;

    void checkDescriptor(const ValueExpr& value, const Type& actual) {
        if (value.type.kind != TypeKind::RuntimeType)
            invalid(value, "expected runtime type descriptor");
        if (auto token = dynamic_cast<const TypeValueExpr*>(&value)) {
            if (&token->represented != &actual) invalid(value, "generic descriptor type mismatch");
        } else if (function && (!descriptor || !readsDescriptor(value, *descriptor) ||
                   (&actual != erased && &actual != refined))) {
            invalid(value, "unproven forwarded descriptor");
        }
    }

    void checkGeneric(const Expr& e) {
        if (auto token = dynamic_cast<const TypeValueExpr*>(&e)) {
            auto kind = token->represented.kind;
            if (token->type.kind != TypeKind::RuntimeType || kind == TypeKind::Parameter ||
                kind == TypeKind::RuntimeType || kind == TypeKind::Void)
                invalid(e, "invalid runtime type token");
        } else if (auto view = dynamic_cast<const TypeViewExpr*>(&e); view && function) {
            auto from = &view->operand.type;
            auto to = &view->type;
            if (!refined || !((from == erased && to == refined) || (to == erased && from == refined)))
                invalid(e, "type view requires a matching descriptor guard");
        } else if (auto call = dynamic_cast<const GenericCallExpr*>(&e)) {
            checkDescriptor(call->descriptor, call->actualType);
        } else if (auto bound = dynamic_cast<const BoundGenericExpr*>(&e)) {
            auto& sig = bound->function.signature;
            auto& concrete = dynamic_cast<const FunctionType&>(bound->type);
            if (sig.parameters.size() != concrete.parameters.size() + 1 ||
                sig.parameters.front() != &bound->descriptor.type || sig.result.kind != TypeKind::Parameter)
                invalid(e, "invalid bound generic signature");
            for (size_t i = 0; i < concrete.parameters.size(); ++i)
                if (sig.parameters[i + 1] != &sig.result || concrete.parameters[i] != &concrete.result)
                    invalid(e, "bound generic parameter mismatch");
            checkDescriptor(bound->descriptor, concrete.result);
        }
    }

    void branch(const Stmt& body, const Type* fact) {
        if (!fact) return check(body);
        // A shared node verified under one proof still needs to be checked
        // when another edge reaches it without that proof.
        auto previous = refined;
        refined = fact;
        std::unordered_set<const IRNode*> outer;
        checked.swap(outer);
        check(body);
        checked.swap(outer);
        refined = previous;
    }

    void bind(const VariableSymbol& v) {
        if (function && v.owner && v.owner != &function->frame) invalid(v, "binding belongs to another function");
        if (std::find(bindings.begin(), bindings.end(), &v) != bindings.end()) invalid(v, "duplicate binding");
        bindings.push_back(&v);
    }

    void statement(const Stmt& s) {
        check(s);
        if (auto decl = dynamic_cast<const VariableDeclStmt*>(&s)) bind(decl->variable);
    }

    void block(const BlockStmt& b) {
        context.check(b);
        for (auto item : b.statements) statement(*item);
        for (auto cleanup : b.onFallthrough) check(*cleanup);
    }

    void check(const IRNode& n) {
        context.check(n);
        if (checked.contains(&n)) return;
        if (!active.insert(&n).second) invalid(n, "cyclic IR");
        auto previous = function;
        auto previousDescriptor = descriptor;
        auto previousErased = erased;
        auto previousRefined = refined;
        const auto depth = bindings.size();
        if (auto fn = dynamic_cast<const FunctionDecl*>(&n)) {
            function = &fn->function;
            descriptor = nullptr;
            erased = refined = nullptr;
            if (!fn->parameters.empty() && fn->parameters.front()->type.kind == TypeKind::RuntimeType) {
                descriptor = fn->parameters.front();
                auto bindType = [&](const Type& t) {
                    if (t.kind != TypeKind::Parameter) return;
                    if (erased && erased != &t) invalid(n, "multiple runtime type binders");
                    erased = &t;
                };
                bindType(function->signature.result);
                for (auto p : fn->parameters) bindType(p->type);
            }
            for (auto param : fn->parameters) bind(*param);
            for (auto capture : fn->captures) bind(*capture);
        }
        auto loop = dynamic_cast<const LoopStmt*>(&n);
        if (loop) loops.push_back(&loop->label);
        std::unordered_set<const IRNode*> outer;
        const bool nested = loop || previous != function || dynamic_cast<const BlockStmt*>(&n) ||
                            dynamic_cast<const BlockExpr*>(&n) || dynamic_cast<const LetExpr*>(&n);
        if (nested) checked.swap(outer);
        if (auto e = dynamic_cast<const Expr*>(&n)) {
            checkExpr(*e);
            checkGeneric(*e);
            const VariableSymbol* binding = nullptr;
            if (auto ref = dynamic_cast<const LocalRefExpr*>(e)) binding = &ref->variable;
            if (auto ref = dynamic_cast<const ParameterRefExpr*>(e)) binding = &ref->variable;
            if (function && binding && std::find(bindings.begin(), bindings.end(), binding) == bindings.end())
                invalid(n, "binding outside its scope: " + binding->name);
            if (auto closure = dynamic_cast<const ClosureExpr*>(e)) {
                auto it = functions.find(&closure->function);
                if (it != functions.end()) {
                    const auto& captures = it->second->captures;
                    if (captures.size() != closure->elements.size()) invalid(n, "closure capture count");
                    for (size_t i = 0; i < captures.size(); ++i)
                        if (&captures[i]->type != &closure->elements[i]->type) invalid(n, "closure capture type");
                }
            }
        } else if (auto ret = dynamic_cast<const ReturnStmt*>(&n)) {
            if (function && &ret->target != function) invalid(n, "wrong return target");
        } else if (auto jump = dynamic_cast<const JumpStmt*>(&n)) {
            if (function && std::find(loops.begin(), loops.end(), &jump->target) == loops.end())
                invalid(n, "jump outside target loop");
        } else if (auto drop = dynamic_cast<const FreeStmt*>(&n)) {
            auto k = drop->target.type.kind;
            if (k != TypeKind::Pointer && k != TypeKind::HeapArray) invalid(n, "invalid free target");
        } else if (auto module = dynamic_cast<const Module*>(&n)) {
            std::unordered_set<const Symbol*> declared;
            for (auto member : module->members) {
                if (!declared.insert(&member->symbol).second) invalid(*member, "duplicate declaration");
                if (auto fn = dynamic_cast<const FunctionDecl*>(member)) functions.emplace(&fn->function, fn);
            }
        }
        // Initializers cannot see their own binding. Block expressions keep
        // block locals visible for their result, and counted loops for the step.
        if (auto cond = dynamic_cast<const IfStmt*>(&n); cond && descriptor) {
            check(cond->condition);
            auto guard = typeGuard(cond->condition, *descriptor);
            branch(cond->thenBranch, guard.whenTrue ? guard.concrete : nullptr);
            if (cond->elseBranch) branch(*cond->elseBranch, guard.whenTrue ? nullptr : guard.concrete);
        } else if (auto b = dynamic_cast<const BlockStmt*>(&n)) block(*b);
        else if (auto x = dynamic_cast<const BlockExpr*>(&n)) {
            block(x->body);
            check(x->result);
        } else if (auto x = dynamic_cast<const LetExpr*>(&n)) {
            check(x->initializer);
            bind(x->variable);
            check(x->body);
        } else if (auto x = dynamic_cast<const ForStmt*>(&n)) {
            statement(x->init);
            check(x->condition);
            check(x->step);
            check(x->body);
        } else forEachChild(n, [&](const IRNode& child) { check(child); });
        bindings.resize(depth);
        if (nested) checked.swap(outer);
        active.erase(&n);
        checked.insert(&n);
        if (loop) loops.pop_back();
        function = previous;
        descriptor = previousDescriptor;
        erased = previousErased;
        refined = previousRefined;
    }
};
}

void verify(const IRNode& root) {
    Verifier{root.context}.check(root);
}
}

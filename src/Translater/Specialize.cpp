#include "Specialize.h"
#include "Comptime.h"
#include "IR/Schema.h"
#include "IR/Traversal.h"
#include <map>
#include <stdexcept>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

namespace Elite::Translater {
namespace {
using namespace IR;

bool sharedGeneric(const FunctionSymbol& fn) {
    return !fn.signature.parameters.empty() &&
           fn.signature.parameters.front()->kind == TypeKind::RuntimeType;
}

bool constantValue(const ValueExpr& value) {
    return dynamic_cast<const IntegerConstant*>(&value) ||
           dynamic_cast<const UnsignedConstant*>(&value) ||
           dynamic_cast<const FloatConstant*>(&value) ||
           dynamic_cast<const BoolConstant*>(&value) ||
           dynamic_cast<const StringConstant*>(&value) ||
           dynamic_cast<const EnumConstant*>(&value) ||
           dynamic_cast<const NullConstant*>(&value);
}

const TypeValueExpr* typeToken(const ValueExpr& value) {
    return dynamic_cast<const TypeValueExpr*>(&value);
}

struct Specializer {
    IRContext& ctx;
    TypeContext types;
    std::unordered_map<const FunctionSymbol*, const FunctionDecl*> bodies;
    std::map<std::pair<const FunctionSymbol*, const Type*>, const FunctionDecl*> specialized;
    std::map<std::pair<const FunctionSymbol*, const Type*>, const FunctionSymbol*> pending;
    std::map<const ModuleSymbol*, std::vector<const FunctionDecl*>> extras;
    const ModuleSymbol* host = nullptr;
    unsigned serial = 0;
    std::string prefix = "$known$";
    static constexpr unsigned limit = 1024;

    explicit Specializer(IRContext& c) : ctx(c), types(c) {}

    const Type& subst(const Type& type, const Type& erased, const Type& concrete) {
        if (&type == &erased) return concrete;
        auto substAll = [&](const Types& items) {
            Types out;
            bool changed = false;
            for (auto item : items) {
                auto& next = subst(*item, erased, concrete);
                changed |= &next != item;
                out.push_back(&next);
            }
            return std::pair{std::move(out), changed};
        };
        if (auto array = dynamic_cast<const ArrayType*>(&type)) {
            auto& element = subst(array->element, erased, concrete);
            return &element == &array->element ? type : types.array(element, array->shape);
        }
        if (auto array = dynamic_cast<const HeapArrayType*>(&type)) {
            auto& element = subst(array->element, erased, concrete);
            return &element == &array->element ? type : types.heapArray(element, array->rank);
        }
        if (auto slice = dynamic_cast<const SliceType*>(&type)) {
            auto& element = subst(slice->element, erased, concrete);
            return &element == &slice->element ? type : types.slice(element, slice->writable);
        }
        if (auto pointer = dynamic_cast<const PointerType*>(&type)) {
            auto& element = subst(pointer->element, erased, concrete);
            return &element == &pointer->element ? type : types.pointer(element, pointer->writable);
        }
        if (auto ref = dynamic_cast<const ReferenceType*>(&type)) {
            auto& element = subst(ref->element, erased, concrete);
            return &element == &ref->element ? type : types.reference(element, ref->writable);
        }
        if (auto tuple = dynamic_cast<const TupleType*>(&type)) {
            auto [items, changed] = substAll(tuple->elements);
            return changed ? types.tuple(std::move(items)) : type;
        }
        if (auto fn = dynamic_cast<const FunctionType*>(&type)) {
            auto [items, changed] = substAll(fn->parameters);
            auto& result = subst(fn->result, erased, concrete);
            changed |= &result != &fn->result;
            return changed ? types.function(std::move(items), result, fn->convention) : type;
        }
        if (auto named = dynamic_cast<const StructType*>(&type); named && !named->arguments.empty()) {
            auto [items, changed] = substAll(named->arguments);
            if (!changed) return type;
            return ctx.create<StructType>(type.origin, named->symbol, std::move(items));
        }
        return type;
    }

    const FunctionDecl* bodyOf(const FunctionSymbol& fn) const {
        auto it = bodies.find(&fn);
        return it == bodies.end() ? nullptr : it->second;
    }

    const ValueExpr& foldCall(const DirectCallExpr& call) {
        for (auto arg : call.arguments)
            if (!constantValue(*arg)) return call;
        try {
            unsigned budget = 100000;
            return foldValue(ctx, call.origin, call, [&](const FunctionSymbol& fn) -> const FunctionDecl& {
                if (auto body = bodyOf(fn); body && body->body) return *body;
                throw std::invalid_argument("missing body");
            }, budget);
        } catch (const std::exception&) {
            return call;
        }
    }

    const ValueExpr& knownCall(const GenericCallExpr& call) {
        auto token = typeToken(call.descriptor);
        if (!token || !host) return call;
        auto key = std::pair{&call.function, &token->represented};
        if (auto it = pending.find(key); it != pending.end()) {
            auto& direct = ctx.create<DirectCallExpr>(call.origin, *it->second, call.arguments);
            return &direct.type == &call.type ? static_cast<const ValueExpr&>(direct) : call;
        }
        auto* decl = instantiate(call.function, token->represented, *host);
        if (!decl) return call;
        auto& direct = ctx.create<DirectCallExpr>(call.origin, decl->function, call.arguments);
        if (&direct.type != &call.type) return call;
        return decl->body ? foldCall(direct) : direct;
    }

    const FunctionDecl* instantiate(const FunctionSymbol& source, const Type& concrete,
                                    const ModuleSymbol& owner) {
        if (!sharedGeneric(source) || concrete.kind == TypeKind::Parameter ||
            concrete.kind == TypeKind::RuntimeType || concrete.kind == TypeKind::Void)
            return nullptr;
        auto key = std::pair{&source, &concrete};
        if (auto it = specialized.find(key); it != specialized.end()) return it->second;
        if (auto it = pending.find(key); it != pending.end()) {
            // Recursive calls reuse the symbol before the body is finished.
            return nullptr;
        }
        auto* original = bodyOf(source);
        if (!original || !original->body || !original->captures.empty() ||
            original->parameters.size() < 2 || specialized.size() + pending.size() >= limit)
            return specialized[key] = nullptr;

        const Type* erased = nullptr;
        auto bind = [&](const Type& t) {
            if (t.kind != TypeKind::Parameter) return;
            if (erased && erased != &t) throw std::invalid_argument("multiple runtime type binders");
            erased = &t;
        };
        bind(source.signature.result);
        for (auto param : source.signature.parameters) bind(*param);
        if (!erased) return specialized[key] = nullptr;

        Types params;
        for (size_t i = 1; i < source.signature.parameters.size(); ++i)
            params.push_back(&subst(*source.signature.parameters[i], *erased, concrete));
        const auto& result = subst(source.signature.result, *erased, concrete);
        const auto& signature = types.function(std::move(params), result, source.signature.convention);
        auto name = prefix + std::to_string(serial++);
        auto& symbol = ctx.create<FunctionSymbol>(source.origin, name, signature, &owner);
        Parameters formals;
        for (size_t i = 1; i < original->parameters.size(); ++i) {
            auto* param = original->parameters[i];
            formals.push_back(&ctx.create<ParameterSymbol>(param->origin, param->name,
                *signature.parameters[i - 1], param->writable, &symbol));
        }

        pending[key] = &symbol;
        try {
            Clone clone{*this, source, symbol, *original, concrete, *erased, formals};
            auto& body = clone.block(*original->body);
            auto& decl = ctx.create<FunctionDecl>(original->origin, symbol, std::move(formals),
                                                 &body, false);
            pending.erase(key);
            specialized[key] = &decl;
            bodies.emplace(&symbol, &decl);
            extras[&owner].push_back(&decl);
            return &decl;
        } catch (const std::exception&) {
            pending.erase(key);
            specialized[key] = nullptr;
            return nullptr;
        }
    }

    struct Clone {
        Specializer& spec;
        const FunctionSymbol& source;
        const FunctionSymbol& target;
        const FunctionDecl& original;
        const Type& concrete;
        const Type& erased;
        std::unordered_map<const ParameterSymbol*, const ParameterSymbol*> parameters;
        std::unordered_map<const LocalSymbol*, const LocalSymbol*> locals;
        std::unordered_map<const LabelSymbol*, const LabelSymbol*> labels;

        Clone(Specializer& s, const FunctionSymbol& from, const FunctionSymbol& to,
              const FunctionDecl& decl, const Type& actual, const Type& binder, const Parameters& formals)
            : spec(s), source(from), target(to), original(decl), concrete(actual), erased(binder) {
            parameters.emplace(decl.parameters.front(), nullptr);
            for (size_t i = 0; i < formals.size(); ++i)
                parameters.emplace(decl.parameters[i + 1], formals[i]);
        }

        const Type& subst(const Type& type) { return spec.subst(type, erased, concrete); }

        const ParameterSymbol& parameter(const ParameterSymbol& param) {
            auto it = parameters.find(&param);
            if (it == parameters.end() || !it->second)
                throw std::invalid_argument("unspecialized parameter");
            return *it->second;
        }

        const LocalSymbol& local(const LocalSymbol& symbol) {
            if (auto it = locals.find(&symbol); it != locals.end()) return *it->second;
            auto& next = spec.ctx.create<LocalSymbol>(symbol.origin, symbol.name, subst(symbol.type),
                                                      symbol.writable, &target);
            locals.emplace(&symbol, &next);
            return next;
        }

        const LabelSymbol& label(const LabelSymbol& symbol) {
            if (auto it = labels.find(&symbol); it != labels.end()) return *it->second;
            auto& next = spec.ctx.create<LabelSymbol>(symbol.origin, symbol.name, &target);
            labels.emplace(&symbol, &next);
            return next;
        }

        const Symbol& symbol(const Symbol& value) {
            if (auto param = dynamic_cast<const ParameterSymbol*>(&value)) return parameter(*param);
            if (auto localSymbol = dynamic_cast<const LocalSymbol*>(&value)) return local(*localSymbol);
            if (auto labelSymbol = dynamic_cast<const LabelSymbol*>(&value)) return label(*labelSymbol);
            if (auto fn = dynamic_cast<const FunctionSymbol*>(&value); fn && fn == &source) return target;
            return value;
        }

        template<class T>
        const T& node(const IRNode& value) {
            auto result = dynamic_cast<const T*>(&value);
            if (!result) throw std::invalid_argument("specialized node kind mismatch");
            return *result;
        }

        const IRNode& clone(const IRNode& n) {
            if (auto load = dynamic_cast<const LoadExpr*>(&n)) {
                if (auto ref = dynamic_cast<const ParameterRefExpr*>(&load->place);
                    ref && ref->variable.type.kind == TypeKind::RuntimeType &&
                    &ref->variable == original.parameters.front()) {
                    return spec.ctx.create<TypeValueExpr>(load->origin, load->type, concrete);
                }
            }
            if (auto view = dynamic_cast<const TypeViewExpr*>(&n)) {
                auto& operand = node<ValueExpr>(clone(view->operand));
                auto& result = subst(view->type);
                if (&operand.type == &result) return operand;
                return spec.ctx.create<TypeViewExpr>(view->origin, result, operand);
            }
            if (auto cmp = dynamic_cast<const CompareExpr*>(&n)) {
                auto& left = node<ValueExpr>(clone(cmp->left));
                auto& right = node<ValueExpr>(clone(cmp->right));
                auto* a = typeToken(left);
                auto* b = typeToken(right);
                if (a && b && (cmp->operation == CompareOp::Equal || cmp->operation == CompareOp::NotEqual)) {
                    bool equal = &a->represented == &b->represented;
                    if (cmp->operation == CompareOp::NotEqual) equal = !equal;
                    return spec.ctx.create<BoolConstant>(cmp->origin, cmp->type, equal);
                }
                return spec.ctx.create<CompareExpr>(cmp->origin, cmp->type, cmp->operation, left, right);
            }
            if (auto branch = dynamic_cast<const IfStmt*>(&n)) {
                auto& condition = node<ValueExpr>(clone(branch->condition));
                if (auto flag = dynamic_cast<const BoolConstant*>(&condition)) {
                    if (flag->value) return clone(branch->thenBranch);
                    if (branch->elseBranch) return clone(*branch->elseBranch);
                    return spec.ctx.create<BlockStmt>(branch->origin, Statements{});
                }
                auto& yes = node<Stmt>(clone(branch->thenBranch));
                auto* no = branch->elseBranch ? &node<Stmt>(clone(*branch->elseBranch)) : nullptr;
                return spec.ctx.create<IfStmt>(branch->origin, condition, yes, no);
            }
            if (auto call = dynamic_cast<const GenericCallExpr*>(&n)) {
                auto& descriptor = node<ValueExpr>(clone(call->descriptor));
                Values args;
                for (auto arg : call->arguments) args.push_back(&node<ValueExpr>(clone(*arg)));
                auto& actual = subst(call->actualType);
                auto& rebuilt = spec.ctx.create<GenericCallExpr>(call->origin, actual, call->function,
                                                                descriptor, std::move(args));
                return spec.knownCall(rebuilt);
            }
            if (auto call = dynamic_cast<const DirectCallExpr*>(&n)) {
                Values args;
                for (auto arg : call->arguments) args.push_back(&node<ValueExpr>(clone(*arg)));
                auto& rebuilt = spec.ctx.create<DirectCallExpr>(call->origin, call->function,
                                                               std::move(args), call->typeArguments);
                return spec.foldCall(rebuilt);
            }
            if (auto token = dynamic_cast<const TypeValueExpr*>(&n)) {
                return spec.ctx.create<TypeValueExpr>(token->origin, token->type,
                                                     subst(token->represented));
            }
            if (dynamic_cast<const ClosureExpr*>(&n) || dynamic_cast<const FunctionDecl*>(&n))
                throw std::invalid_argument("cannot specialize nested function");
            if (auto body = dynamic_cast<const BlockStmt*>(&n)) {
                Statements items;
                for (auto stmt : body->statements) {
                    auto& next = node<Stmt>(clone(*stmt));
                    if (auto block = dynamic_cast<const BlockStmt*>(&next);
                        block && block->statements.empty() && block->onFallthrough.empty())
                        continue;
                    items.push_back(&next);
                    if (dynamic_cast<const ReturnStmt*>(&next)) break;
                }
                Cleanups cleanup;
                if (items.empty() || !dynamic_cast<const ReturnStmt*>(items.back()))
                    for (auto action : body->onFallthrough)
                        cleanup.push_back(&node<CleanupStmt>(clone(*action)));
                return spec.ctx.create<BlockStmt>(body->origin, std::move(items), std::move(cleanup));
            }
            if (auto decl = dynamic_cast<const VariableDeclStmt*>(&n)) {
                auto* init = decl->initializer ? &node<ValueExpr>(clone(*decl->initializer)) : nullptr;
                return spec.ctx.create<VariableDeclStmt>(decl->origin, local(decl->variable), init);
            }
            if (auto let = dynamic_cast<const LetExpr*>(&n)) {
                auto& init = node<ValueExpr>(clone(let->initializer));
                auto& variable = local(let->variable);
                auto& body = node<ValueExpr>(clone(let->body));
                return spec.ctx.create<LetExpr>(let->origin, variable, init, body);
            }
            return describe(n, [&](const auto& node, const auto&... args) -> const IRNode& {
                using Node = std::decay_t<decltype(node)>;
                return spec.ctx.create<Node>(node.origin, map(args)...);
            });
        }

        const BlockStmt& block(const BlockStmt& body) {
            return node<BlockStmt>(clone(body));
        }

        template<class A>
        decltype(auto) map(const A& arg) {
            using T = std::remove_cvref_t<A>;
            if constexpr (std::is_same_v<T, const Type*>) {
                return arg ? &subst(*arg) : nullptr;
            } else if constexpr (std::is_base_of_v<Type, T>) {
                auto& next = subst(arg);
                if constexpr (std::is_same_v<T, Type>) return next;
                else {
                    auto typed = dynamic_cast<const T*>(&next);
                    if (!typed) throw std::invalid_argument("specialized type kind mismatch");
                    return *typed;
                }
            } else if constexpr (std::is_pointer_v<T>) {
                using Pointee = std::remove_cv_t<std::remove_pointer_t<T>>;
                if constexpr (std::is_base_of_v<IRNode, Pointee> && !std::is_base_of_v<Type, Pointee> &&
                              !std::is_base_of_v<Symbol, Pointee> &&
                              !std::is_base_of_v<OperationDescriptor, Pointee>) {
                    return arg ? &node<Pointee>(clone(*arg)) : nullptr;
                } else if constexpr (std::is_base_of_v<Symbol, Pointee>) {
                    return arg ? &static_cast<const Pointee&>(symbol(*arg)) : nullptr;
                } else {
                    return arg;
                }
            } else if constexpr (std::is_base_of_v<Symbol, T>) {
                return static_cast<const T&>(symbol(arg));
            } else if constexpr (std::is_base_of_v<IRNode, T> && !std::is_base_of_v<OperationDescriptor, T>) {
                return node<T>(clone(arg));
            } else if constexpr (std::is_same_v<T, Case>) {
                return Case{arg.pattern ? &node<ValueExpr>(clone(*arg.pattern)) : nullptr,
                            node<Stmt>(clone(arg.body))};
            } else if constexpr (std::is_same_v<T, MatchArm>) {
                return MatchArm{arg.pattern ? &node<ValueExpr>(clone(*arg.pattern)) : nullptr,
                                node<ValueExpr>(clone(arg.body))};
            } else if constexpr (requires { typename T::value_type; } &&
                                 !std::is_same_v<T, std::string>) {
                T out;
                for (const auto& item : arg) out.push_back(map(item));
                return out;
            } else {
                return arg;
            }
        }
    };

    const Module& rewriteModule(const Module& module) {
        host = dynamic_cast<const ModuleSymbol*>(&module.symbol);
        extras[host];
        const auto& rewritten = rewrite(ctx, module, [&](const IRNode& n) -> const IRNode& {
            if (auto call = dynamic_cast<const GenericCallExpr*>(&n)) return knownCall(*call);
            return n;
        });
        auto& next = static_cast<const Module&>(rewritten);
        auto extra = extras[host];
        if (extra.empty()) return next;
        Declarations members = next.members;
        members.insert(members.end(), extra.begin(), extra.end());
        return ctx.create<Module>(next.origin, static_cast<const ModuleSymbol&>(next.symbol),
                                  std::move(members));
    }
};
}

const IR::FunctionDecl& specializeIRTarget(IRContext& ctx, const FunctionDecl& source,
                                         const Type& type, const ModuleSymbol& host, unsigned& serial) {
    Specializer spec(ctx);
    spec.host = &host;
    spec.prefix = "$builder$";
    spec.serial = serial;
    spec.bodies.emplace(&source.function, &source);
    auto target = spec.instantiate(source.function, type, host);
    if (!target) throw std::invalid_argument("Cannot specialize imported IR target");
    verify(*target);
    serial = spec.serial;
    return *target;
}

void specializeKnownGenerics(IRContext& ctx, IRTranslate::Modules& modules) {
    Specializer spec(ctx);
    for (auto& [name, module] : modules) {
        if (!module) continue;
        for (auto member : module->members)
            if (auto fn = dynamic_cast<const FunctionDecl*>(member))
                spec.bodies.emplace(&fn->function, fn);
    }
    for (auto& [name, module] : modules) {
        if (!module) continue;
        module = &spec.rewriteModule(*module);
        verify(*module);
    }
}
}

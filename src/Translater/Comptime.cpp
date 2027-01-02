#include "Comptime.h"
#include <algorithm>
#include <cmath>
#include <map>
#include <memory>
#include <variant>

namespace Elite::Translater {
namespace {
using namespace IR;
using Value = CT::Value;
using Aggregate = CT::Storage;

[[noreturn]] void fail(const std::string& why) {
    throw std::invalid_argument("Compile-time evaluation: " + why);
}

// Keep integral arithmetic unsigned until truncating to the target width.
int64_t narrow(uint64_t bits, const Type& type) {
    auto& t = dynamic_cast<const IntegerType&>(type);
    if (t.bits < 64) {
        uint64_t limit = uint64_t{1} << t.bits;
        bits &= limit - 1;
        if (t.isSigned && bits >= limit / 2) bits -= limit;
    }
    return static_cast<int64_t>(bits);
}

bool unsigned64(const Type& type) {
    auto t = dynamic_cast<const IntegerType*>(&type);
    return t && !t->isSigned && t->bits == 64;
}

template<class T>
double floating(T value, const Type& type) {
    if (dynamic_cast<const FloatType&>(type).bits == 32) return static_cast<float>(value);
    return static_cast<double>(value);
}

Value arithmetic(BinaryOp op, const Type& type, Value left, Value right) {
    if (auto a = std::get_if<double>(&left)) {
        double b = std::get<double>(right);
        switch (op) {
        case BinaryOp::Add: return floating(*a + b, type);
        case BinaryOp::Subtract: return floating(*a - b, type);
        case BinaryOp::Multiply: return floating(*a * b, type);
        case BinaryOp::Divide: return floating(*a / b, type);
        default: fail("invalid floating operation");
        }
    }
    auto a = std::get<int64_t>(left), b = std::get<int64_t>(right);
    uint64_t u = a, v = b;
    auto& t = dynamic_cast<const IntegerType&>(type);
    switch (op) {
    case BinaryOp::Power: {
        if (t.isSigned && b < 0) fail("negative integer exponent");
        // Unsigned products preserve the low t.bits even on overflow.
        uint64_t result = 1;
        for (; v; v >>= 1) {
            if (v & 1) result *= u;
            u *= u;
        }
        return narrow(result, t);
    }
    case BinaryOp::Add: return narrow(u + v, t);
    case BinaryOp::Subtract: return narrow(u - v, t);
    case BinaryOp::Multiply: return narrow(u * v, t);
    case BinaryOp::BitAnd: return a & b;
    case BinaryOp::BitOr: return a | b;
    case BinaryOp::BitXor: return a ^ b;
    case BinaryOp::ShiftLeft:
    case BinaryOp::ShiftRight:
        if (v >= t.bits) fail("invalid shift count");
        if (op == BinaryOp::ShiftLeft) return narrow(u << v, t);
        return t.isSigned ? a >> v : narrow(u >> v, t);
    case BinaryOp::Divide:
    case BinaryOp::Remainder:
        if (!b) fail("division by zero");
        if (!t.isSigned) return narrow(op == BinaryOp::Divide ? u / v : u % v, t);
        if (b == -1 && a == narrow(uint64_t{1} << (t.bits - 1), t))
            fail("signed division overflow");
        return op == BinaryOp::Divide ? a / b : a % b;
    }
    fail("unknown operation");
}

// Metadata, storage identities and function pointers have no implicit
// ordering. Only scalar values participate in IR comparisons and matches.
std::partial_ordering compare(const Value& left, const Value& right) {
    return std::visit([&](const auto& v) -> std::partial_ordering {
        using T = std::decay_t<decltype(v)>;
        if constexpr (std::is_arithmetic_v<T> || std::is_same_v<T, std::string>) {
            if (auto other = std::get_if<T>(&right)) return v <=> *other;
        }
        fail("invalid compile-time comparison");
    }, left);
}

void charge(unsigned& budget, uint64_t cost = 1) {
    if (cost > budget) fail("step limit exceeded");
    budget -= cost;
}

struct Frame {
    const ResolveBody& resolve;
    const ResolveGeneric& generic;
    unsigned& budget;
    unsigned& depth;
    Value& result;
    CT::IRFrame invocation;
    bool staged = false;
    const SemanticQuery* query = nullptr;

    // IR symbols are unique across lexical scopes. Release their values
    // after exit cleanups, including when a jump exits several blocks.
    const LabelSymbol* pendingBreak = nullptr;
    struct Scope {
        Frame& frame;
        size_t start = frame.invocation.declarations.size();
        ~Scope() {
            while (frame.invocation.declarations.size() > start) {
                frame.invocation.slots.erase(frame.invocation.declarations.back());
                frame.invocation.declarations.pop_back();
            }
        }
    };

    void declare(const VariableSymbol& key, Value value) {
        if (!invocation.slots.emplace(&key, CT::Local{std::move(value), key.writable}).second)
            fail("duplicate local " + key.name);
        invocation.declarations.push_back(&key);
    }

    void tick(uint64_t cost = 1) { charge(budget, cost); }

    Value& slot(const PlaceExpr& p) {
        const VariableSymbol* key = nullptr;
        if (auto x = dynamic_cast<const LocalRefExpr*>(&p)) key = &x->variable;
        if (auto x = dynamic_cast<const ParameterRefExpr*>(&p)) key = &x->variable;
        if (staged && key && !invocation.slots.contains(key)) {
            if (auto param = dynamic_cast<const ParameterSymbol*>(key)) throw RequiredParameter(*param);
            throw RequiredLocal();
        }
        if (!key || !invocation.slots.contains(key)) fail("cannot access runtime storage");
        return invocation.slots.at(key).value;
    }

    struct Step { uint64_t index, count; const Type& type; };
    struct Location { Value* root; std::vector<Step> path; };

    // A lowered compound assignment binds its destination for the duration
    // of a let. Keep this path outside Value so an address can never escape.
    struct Destination { const LocalSymbol& symbol; Location location; const Destination* previous; };
    const Destination* destination = nullptr;

    // Evaluate subscripts once, before the RHS. Resolve the path afterwards
    // so another write cannot invalidate a reference into shared storage.
    Location locate(const PlaceExpr& p, Value& temporary) {
        if (auto ref = dynamic_cast<const DereferenceExpr*>(&p)) {
            auto load = dynamic_cast<const LoadExpr*>(&ref->pointer);
            auto local = load ? dynamic_cast<const LocalRefExpr*>(&load->place) : nullptr;
            for (auto entry = destination; local && entry; entry = entry->previous)
                if (&entry->symbol == &local->variable) return entry->location;
            fail("cannot access runtime storage");
        }
        if (auto tmp = dynamic_cast<const MaterializeExpr*>(&p)) {
            temporary = eval(tmp->value);
            return {&temporary, {}};
        }
        if (auto field = dynamic_cast<const FieldRefExpr*>(&p)) {
            auto loc = locate(field->object, temporary);
            auto& type = static_cast<const StructType&>(field->object.type);
            auto& layout = type.context.definition(type.symbol);
            if (layout.isUnion) fail("union access requires runtime storage");
            auto it = std::ranges::find(layout.fields, &field->field);
            loc.path.push_back({size_t(it - layout.fields.begin()), layout.fields.size(), type});
            return loc;
        }
        if (auto item = dynamic_cast<const IndexExpr*>(&p)) {
            auto array = dynamic_cast<const ArrayType*>(&item->object.type);
            if (!array) fail("indexing requires a fixed array");
            auto loc = locate(item->object, temporary);
            auto flat = arrayOffset(array, array->length, item->indices.size(), [&](size_t i) {
                return std::get<int64_t>(eval(*item->indices[i]));
            });
            loc.path.push_back({flat, array->length, *array});
            return loc;
        }
        return {&slot(p), {}};
    }

    Value& access(const Location& loc, bool write) {
        auto current = loc.root;
        for (auto [index, count, type] : loc.path) {
            if (!current->index()) {
                if (!write) fail("uninitialized read");
                tick(count);
                *current = std::make_shared<CT::Aggregate>();
                std::get<Aggregate>(*current)->runtimeType = &type;
                std::get<Aggregate>(*current)->items.resize(count);
            }
            auto& data = std::get<Aggregate>(*current);
            current = write ? &CT::writableElement(data, index, budget) : &data->items.at(index);
        }
        return *current;
    }

    Value read(const PlaceExpr& place) {
        Value temporary;
        auto& value = access(locate(place, temporary), false);
        if (!value.index()) fail("uninitialized read");
        if (auto text = std::get_if<std::string>(&value)) tick(text->size());
        return value;
    }

    template<class Match>
    const auto& select(const Match& match) {
        const auto subject = eval(match.subject);
        for (const auto& arm : match.cases)
            if (!arm.pattern || compare(eval(*arm.pattern), subject) == 0) return arm.body;
        fail("no matching arm");
    }

    Value eval(const Expr& e) {
        tick();
        if (auto x = dynamic_cast<const MatchExpr*>(&e)) return eval(select(*x));
        if (auto x = dynamic_cast<const UnsignedConstant*>(&e)) return narrow(x->value, e.type);
        if (auto x = dynamic_cast<const EnumConstant*>(&e)) {
            const auto& type = static_cast<const EnumType&>(x->type);
            return narrow(type.values.at(x->tag), type.underlying);
        }
        if (auto x = dynamic_cast<const IntegerConstant*>(&e)) return narrow(x->value, e.type);
        if (auto x = dynamic_cast<const FloatConstant*>(&e)) return floating(x->value, e.type);
        if (auto x = dynamic_cast<const BoolConstant*>(&e)) return x->value;
        if (auto x = dynamic_cast<const SliceExpr*>(&e)) {
            if (e.type.kind != TypeKind::String) fail("array slices require runtime storage");
            auto text = std::get<std::string>(eval(x->object));
            auto first = x->lower ? uint64_t(std::get<int64_t>(eval(*x->lower))) : 0;
            auto last = x->upper ? uint64_t(std::get<int64_t>(eval(*x->upper))) : text.size();
            if (first > last || last > text.size()) fail("invalid slice bounds");
            if (last - first > budget) fail("string evaluation limit");
            budget -= last - first;
            return text.substr(first, last - first);
        }
        if (auto x = dynamic_cast<const StringConstant*>(&e)) return x->value;
        if (dynamic_cast<const ClosureExpr*>(&e) || dynamic_cast<const ArrayExpr*>(&e) || dynamic_cast<const TupleExpr*>(&e) || dynamic_cast<const ConstructExpr*>(&e)) {
            if (auto t = dynamic_cast<const StructType*>(&e.type);
                t && t->context.definition(t->symbol).isUnion) fail("union construction requires runtime storage");
            auto& args = static_cast<const AggregateExpr&>(e).elements;
            tick(args.size());
            auto data = std::make_shared<CT::Aggregate>();
            data->runtimeType = &e.type;
            data->closure = dynamic_cast<const ClosureExpr*>(&e);
            data->items.reserve(args.size());
            for (auto arg : args) data->items.push_back(eval(*arg));
            return data;
        }
        if (auto x = dynamic_cast<const LoadExpr*>(&e)) {
            if (auto item = dynamic_cast<const IndexExpr*>(&x->place);
                item && item->object.type.kind == TypeKind::String) {
                auto text = read(item->object);
                if (!std::holds_alternative<std::string>(text)) fail("uninitialized string");
                auto index = std::get<int64_t>(eval(*item->indices.front()));
                auto& bytes = std::get<std::string>(text);
                if (index < 0 || uint64_t(index) >= bytes.size()) fail("String index out of bounds");
                return int64_t(static_cast<unsigned char>(bytes[index]));
            }
            return read(x->place);
        }
        if (auto x = dynamic_cast<const AssignExpr*>(&e)) {
            Value temporary;
            auto loc = locate(x->target, temporary);
            auto next = eval(x->value);
            access(loc, true) = next;
            return e.type.kind == TypeKind::Void ? Value{} : next;
        }
        if (auto x = dynamic_cast<const PostfixExpr*>(&e)) {
            Value temporary;
            auto& target = access(locate(x->target, temporary), true);
            auto old = target;
            if (!old.index()) fail("uninitialized update");
            target = arithmetic(x->operation, e.type, old,
                                std::holds_alternative<double>(old) ? Value{1.0} : Value{int64_t{1}});
            return old;
        }
        if (auto x = dynamic_cast<const ConversionExpr*>(&e)) {
            if (x->operation != Conversion::Numeric) fail("unsupported conversion");
            auto v = eval(x->operand);
            if (auto i = std::get_if<int64_t>(&v)) {
                if (e.type.kind == TypeKind::Float) {
                    if (unsigned64(x->operand.type)) return floating(static_cast<uint64_t>(*i), e.type);
                    return floating(*i, e.type);
                }
                return narrow(*i, e.type);
            }
            if (e.type.kind == TypeKind::Float) return floating(std::get<double>(v), e.type);
            auto& t = dynamic_cast<const IntegerType&>(e.type);
            double f = std::trunc(std::get<double>(v));
            double upper = std::ldexp(1.0, t.bits - int(t.isSigned));
            if (!std::isfinite(f) || f < (t.isSigned ? -upper : 0) || f >= upper)
                fail("numeric conversion out of range");
            if (!t.isSigned) return narrow(static_cast<uint64_t>(f), t);
            return static_cast<int64_t>(f);
        }
        if (auto x = dynamic_cast<const UnaryExpr*>(&e)) {
            auto v = eval(x->operand);
            if (x->operation == UnaryOp::Length) {
                if (auto data = std::get_if<Aggregate>(&v)) return int64_t((*data)->items.size());
                return int64_t(std::get<std::string>(v).size());
            }
            if (x->operation == UnaryOp::Not) return !std::get<bool>(v);
            if (auto f = std::get_if<double>(&v)) return -*f;
            uint64_t i = std::get<int64_t>(v);
            return narrow(x->operation == UnaryOp::Negate ? -i : ~i, e.type);
        }
        if (auto x = dynamic_cast<const LogicalExpr*>(&e)) {
            bool a = std::get<bool>(eval(x->left));
            if (a == (x->operation == LogicalOp::Or)) return a;
            return eval(x->right);
        }
        if (auto x = dynamic_cast<const BinaryExpr*>(&e)) {
            auto a = eval(x->left);
            if (e.type.kind == TypeKind::String) {
                auto b = eval(x->right);
                auto& left = std::get<std::string>(a);
                auto& right = std::get<std::string>(b);
                if (left.size() + right.size() > budget) fail("string evaluation limit");
                budget -= left.size() + right.size();
                return left + right;
            }
            return arithmetic(x->operation, e.type, a, eval(x->right));
        }
        if (auto x = dynamic_cast<const CompareExpr*>(&e)) {
            auto a = eval(x->left);
            auto b = eval(x->right);
            if (unsigned64(x->left.type)) {
                // Flip the high bit so signed comparison preserves unsigned order.
                std::get<int64_t>(a) ^= INT64_MIN;
                std::get<int64_t>(b) ^= INT64_MIN;
            }
            auto order = compare(a, b);
            switch (x->operation) {
            case CompareOp::Equal: return order == 0;
            case CompareOp::NotEqual: return order != 0;
            case CompareOp::Less: return order < 0;
            case CompareOp::LessEqual: return order <= 0;
            case CompareOp::Greater: return order > 0;
            case CompareOp::GreaterEqual: return order >= 0;
            }
        }
        if (dynamic_cast<const VoidExpr*>(&e)) return {};
        if (auto x = dynamic_cast<const ConditionalExpr*>(&e))
            return eval(std::get<bool>(eval(x->condition)) ? x->thenValue : x->elseValue);
        if (auto x = dynamic_cast<const BlockExpr*>(&e)) {
            Scope scope{*this};
            for (auto stmt : x->body.statements)
                if (exec(*stmt) != Flow::Next) fail("block expression terminated before result");
            auto value = eval(x->result);
            cleanup(x->body.onFallthrough);
            return value;
        }
        if (auto x = dynamic_cast<const LetExpr*>(&e)) {
            Scope scope{*this};
            if (auto address = dynamic_cast<const AddressOfExpr*>(&x->initializer)) {
                Value temporary;
                Destination binding{x->variable, locate(address->place, temporary), destination};
                struct Restore {
                    const Destination*& slot;
                    const Destination* previous;
                    ~Restore() { slot = previous; }
                } restore{destination, destination};
                destination = &binding;
                return eval(x->body);
            }
            declare(x->variable, eval(x->initializer));
            return eval(x->body);
        }
        if (auto ref = dynamic_cast<const FunctionRefExpr*>(&e)) return &ref->function;
        auto shared = dynamic_cast<const GenericCallExpr*>(&e);
        auto x = dynamic_cast<const CallExpr*>(&e);
        if (x || shared) {
            const FunctionSymbol* target = nullptr;
            const auto& arguments = shared ? shared->arguments : x->arguments;
            if (shared) {
                auto tag = dynamic_cast<const TypeValueExpr*>(&shared->descriptor);
                if (!generic || !tag) fail("expected a known generic descriptor");
                target = &generic(shared->function, tag->represented).function;
            }
            Aggregate environment;
            if (auto direct = dynamic_cast<const DirectCallExpr*>(x)) target = &direct->function;
            if (auto indirect = dynamic_cast<const IndirectCallExpr*>(x)) {
                auto value = eval(indirect->callee);
                if (auto symbol = std::get_if<const FunctionSymbol*>(&value)) target = *symbol;
                if (auto data = std::get_if<Aggregate>(&value); data && (*data)->closure) {
                    environment = *data;
                    target = &environment->closure->function;
                }
            }
            if (!target) fail("unsupported compile-time call target");
            auto& fn = resolve(*target);
            const auto& name = target->name;
            if (query && !fn.body && (name == "semanticInt" || name == "semanticText" || name == "semanticBuild")) {
                std::vector<Value> args;
                for (auto arg : arguments) args.push_back(eval(*arg));
                return (*query)(name, args);
            }
            if (!fn.body) fail("external function " + fn.function.name);
            CT::IRFrame callee;
            callee.function = &fn;
            if (fn.captures.size() != (environment ? environment->items.size() : 0))
                fail("missing closure environment");
            for (size_t i = 0; i < fn.captures.size(); ++i)
                callee.slots.emplace(fn.captures[i], CT::Local(environment->items[i]));
            return CT::call(depth, fn.function.name, fn.parameters, arguments.size(),
                e.type.kind != TypeKind::Void,
                [&](size_t i) { return eval(*arguments[i]); },
                [&](auto param, CT::Local local) {
                    return callee.slots.emplace(param, std::move(local)).second;
                },
                [&](Value& output) {
                    Frame child{resolve, generic, budget, depth, output, std::move(callee), false, query};
                    return child.exec(*fn.body);
                });
        }
        fail("unsupported expression");
    }

    void cleanup(const Cleanups& actions) {
        for (auto action : actions) exec(action->action);
    }

    Flow exec(const Stmt& s) {
        tick();
        if (auto x = dynamic_cast<const BlockStmt*>(&s)) {
            Scope scope{*this};
            auto flow = executeSequence(x->statements, [&](auto item) { return exec(*item); });
            if (flow != Flow::Next) return flow;
            cleanup(x->onFallthrough);
        } else if (auto x = dynamic_cast<const ReturnStmt*>(&s)) {
            if (x->result) result = eval(*x->result);
            cleanup(x->onExit);
            return Flow::Return;
        } else if (auto x = dynamic_cast<const VariableDeclStmt*>(&s)) {
            declare(x->variable, x->initializer ? eval(*x->initializer) : Value{});
        } else if (auto x = dynamic_cast<const ExprStmt*>(&s)) {
            eval(x->expression);
        } else if (auto x = dynamic_cast<const MatchStmt*>(&s)) {
            return exec(select(*x));
        } else if (auto x = dynamic_cast<const IfStmt*>(&s)) {
            if (std::get<bool>(eval(x->condition))) return exec(x->thenBranch);
            if (x->elseBranch) return exec(*x->elseBranch);
        } else if (auto x = dynamic_cast<const JumpStmt*>(&s)) {
            cleanup(x->onExit);
            if (dynamic_cast<const BreakStmt*>(x)) {
                pendingBreak = &x->target;
                return Flow::Break;
            }
            return Flow::Continue;
        } else if (auto x = dynamic_cast<const WhileStmt*>(&s)) {
            Scope loopScope{*this};
            auto counted = dynamic_cast<const ForStmt*>(x);
            if (counted) exec(counted->init);
            auto flow = executeLoop(x->test, [&] { return std::get<bool>(eval(x->condition)); },
                               [&] { Scope iteration{*this}; return exec(x->body); }, [&] { if (counted) eval(counted->step); });
            if (pendingBreak && pendingBreak != &x->label) return Flow::Break;
            pendingBreak = nullptr;
            return flow;
        } else if (!dynamic_cast<const CleanupStmt*>(&s)) fail("unsupported statement");
        return Flow::Next;
    }
};

const ValueExpr& constant(IRContext& ctx, Origin origin, const Type& type, const Value& value, unsigned& budget) {
    charge(budget);
    if (auto leaf = std::get_if<const ValueExpr*>(&value)) {
        if (&(*leaf)->type != &type) fail("constant type mismatch");
        return **leaf;
    }
    if (!value.index() && type.kind == TypeKind::Void) return ctx.create<VoidExpr>(origin, type);
    if (auto fn = std::get_if<const FunctionSymbol*>(&value)) {
        if (&type != &(*fn)->signature) fail("function signature mismatch");
        return ctx.create<FunctionRefExpr>(origin, **fn);
    }
    if (!value.index()) fail("uninitialized result");
    if (auto data = std::get_if<Aggregate>(&value)) {
        if ((*data)->runtimeType != &type) fail("metadata has no runtime layout");
        Values items;
        if (auto closure = (*data)->closure) {
            for (auto& child : (*data)->items) {
                auto& target = closure->elements.at(items.size())->type;
                items.push_back(&constant(ctx, origin, target, child, budget));
            }
            return ctx.create<ClosureExpr>(origin, type, closure->function, std::move(items));
        }
        auto array = dynamic_cast<const ArrayType*>(&type);
        auto record = dynamic_cast<const StructType*>(&type);
        auto tuple = dynamic_cast<const TupleType*>(&type);
        if (!array && !record && !tuple) fail("invalid aggregate type");
        for (auto& child : (*data)->items) {
            auto& target = array ? array->element : tuple ? *tuple->elements.at(items.size()) : ctx.definition(record->symbol).fields.at(items.size())->type;
            items.push_back(&constant(ctx, origin, target, child, budget));
        }
        if (tuple) return ctx.create<TupleExpr>(origin, type, std::move(items));
        if (array) return ctx.create<ArrayExpr>(origin, type, std::move(items));
        return ctx.create<ConstructExpr>(origin, type, std::move(items));
    }
    if (auto enumeration = dynamic_cast<const IR::EnumType*>(&type)) {
        auto bits = static_cast<uint64_t>(std::get<int64_t>(value));
        auto it = std::ranges::find(enumeration->values, bits);
        if (it == enumeration->values.end()) fail("invalid enum value");
        return ctx.create<IR::EnumConstant>(origin, *enumeration, it - enumeration->values.begin());
    }
    if (auto i = std::get_if<int64_t>(&value)) return ctx.create<IR::IntegerConstant>(origin, type, *i);
    if (auto b = std::get_if<bool>(&value)) return ctx.create<IR::BoolConstant>(origin, type, *b);
    if (auto f = std::get_if<double>(&value)) return ctx.create<IR::FloatConstant>(origin, type, *f);
    if (auto s = std::get_if<std::string>(&value)) {
        charge(budget, s->size());
        return ctx.create<IR::StringConstant>(origin, type, *s);
    }
    fail("unsupported constant result");
}
}

CT::Value& CT::writableElement(Storage& storage, size_t index, unsigned& budget) {
    if (storage.use_count() != 1) {
        charge(budget, storage->items.size());
        for (auto& item : storage->items)
            if (auto text = std::get_if<std::string>(&item)) charge(budget, text->size());
        storage = std::make_shared<Aggregate>(*storage);
    }
    return storage->items.at(index);
}

CT::Value evaluateValue(const IR::ValueExpr& expr, const ResolveBody& resolve, unsigned& budget, unsigned& depth, bool staged, const SemanticQuery* query, const ResolveGeneric& generic) {
    CT::Value result;
    return Frame{resolve, generic, budget, depth, result, {}, staged, query}.eval(expr);
}

const IR::ValueExpr& emitConstant(IR::IRContext& ctx, IR::Origin origin, const IR::Type& type,
                                  const CT::Value& value, unsigned& budget) {
    return constant(ctx, origin, type, value, budget);
}
}

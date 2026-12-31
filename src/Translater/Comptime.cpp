#include "Comptime.h"
#include <cmath>
#include <map>
#include <variant>

namespace Elite::Translater {
namespace {
using namespace IR;
using Scalar = std::variant<std::monostate, int64_t, double, bool, std::string>;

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

Scalar arithmetic(BinaryOp op, const Type& type, Scalar left, Scalar right) {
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

enum class Flow { Next, Return, Break, Continue };

struct Frame {
    const ResolveBody& resolve;
    unsigned& budget;
    unsigned depth;
    std::map<const VariableSymbol*, Scalar> locals;
    Scalar result;
    bool staged = false;

    void tick() {
        if (!budget) fail("step limit exceeded");
        --budget;
    }

    Scalar& slot(const PlaceExpr& p) {
        const VariableSymbol* key = nullptr;
        if (auto x = dynamic_cast<const LocalRefExpr*>(&p)) key = &x->variable;
        if (auto x = dynamic_cast<const ParameterRefExpr*>(&p)) key = &x->variable;
        if (staged && key && !locals.contains(key)) {
            if (auto param = dynamic_cast<const ParameterSymbol*>(key)) throw RequiredParameter(*param);
            throw RequiredLocal();
        }
        if (!key || !locals.contains(key)) fail("cannot access runtime storage");
        return locals.at(key);
    }

    Scalar eval(const Expr& e) {
        tick();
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
        if (auto x = dynamic_cast<const LoadExpr*>(&e)) {
            if (auto item = dynamic_cast<const IndexExpr*>(&x->place);
                item && item->object.type.kind == TypeKind::String) {
                auto temp = dynamic_cast<const MaterializeExpr*>(&item->object);
                auto text = temp ? eval(temp->value) : slot(item->object);
                if (!std::holds_alternative<std::string>(text)) fail("uninitialized string");
                auto index = std::get<int64_t>(eval(*item->indices.front()));
                auto& bytes = std::get<std::string>(text);
                if (index < 0 || uint64_t(index) >= bytes.size()) fail("String index out of bounds");
                return int64_t(static_cast<unsigned char>(bytes[index]));
            }
            auto value = slot(x->place);
            if (!value.index()) fail("uninitialized read");
            return value;
        }
        if (auto x = dynamic_cast<const AssignExpr*>(&e)) {
            slot(x->target) = eval(x->value);
            return {};
        }
        if (auto x = dynamic_cast<const PostfixExpr*>(&e)) {
            auto& target = slot(x->target);
            auto old = target;
            if (!old.index()) fail("uninitialized update");
            target = arithmetic(x->operation, e.type, old,
                                std::holds_alternative<double>(old) ? Scalar{1.0} : Scalar{int64_t{1}});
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
            if (x->operation == UnaryOp::Length)
                return int64_t(std::get<std::string>(v).size());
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
            switch (x->operation) {
            case CompareOp::Equal: return a == b;
            case CompareOp::NotEqual: return a != b;
            case CompareOp::Less: return a < b;
            case CompareOp::LessEqual: return a <= b;
            case CompareOp::Greater: return a > b;
            case CompareOp::GreaterEqual: return a >= b;
            }
        }
        if (auto x = dynamic_cast<const BlockExpr*>(&e)) {
            for (auto stmt : x->body.statements)
                if (exec(*stmt) != Flow::Next) fail("block expression terminated before result");
            auto value = eval(x->result);
            cleanup(x->body.onFallthrough);
            return value;
        }
        if (auto x = dynamic_cast<const LetExpr*>(&e)) {
            locals[&x->variable] = eval(x->initializer);
            return eval(x->body);
        }
        if (auto x = dynamic_cast<const DirectCallExpr*>(&e)) {
            if (depth >= 64) fail("call depth limit exceeded");
            auto& fn = resolve(x->function);
            if (!fn.body) fail("external function " + fn.function.name);
            Frame child{resolve, budget, depth + 1, {}, {}};
            for (size_t i = 0; i < x->arguments.size(); ++i)
                child.locals[fn.parameters.at(i)] = eval(*x->arguments[i]);
            if (child.exec(*fn.body) != Flow::Return && e.type.kind != TypeKind::Void)
                fail("missing return in " + fn.function.name);
            return child.result;
        }
        fail("unsupported expression");
    }

    void cleanup(const Cleanups& actions) {
        for (auto action : actions) exec(action->action);
    }

    Flow exec(const Stmt& s) {
        tick();
        if (auto x = dynamic_cast<const BlockStmt*>(&s)) {
            for (auto item : x->statements) {
                auto flow = exec(*item);
                if (flow != Flow::Next) return flow;
            }
            cleanup(x->onFallthrough);
        } else if (auto x = dynamic_cast<const ReturnStmt*>(&s)) {
            if (x->result) result = eval(*x->result);
            cleanup(x->onExit);
            return Flow::Return;
        } else if (auto x = dynamic_cast<const VariableDeclStmt*>(&s)) {
            locals[&x->variable] = x->initializer ? eval(*x->initializer) : Scalar{};
        } else if (auto x = dynamic_cast<const ExprStmt*>(&s)) {
            eval(x->expression);
        } else if (auto x = dynamic_cast<const IfStmt*>(&s)) {
            if (std::get<bool>(eval(x->condition))) return exec(x->thenBranch);
            if (x->elseBranch) return exec(*x->elseBranch);
        } else if (auto x = dynamic_cast<const JumpStmt*>(&s)) {
            cleanup(x->onExit);
            return dynamic_cast<const BreakStmt*>(x) ? Flow::Break : Flow::Continue;
        } else if (auto x = dynamic_cast<const WhileStmt*>(&s)) {
            using Test = WhileStmt::Test;
            auto counted = dynamic_cast<const ForStmt*>(x);
            if (counted) exec(counted->init);
            bool first = x->test != Test::While;
            while (first || std::get<bool>(eval(x->condition)) != (x->test == Test::DoUntil)) {
                first = false;
                auto flow = exec(x->body);
                if (flow == Flow::Return) return flow;
                if (flow == Flow::Break) break;
                if (counted) eval(counted->step);
            }
        } else if (!dynamic_cast<const CleanupStmt*>(&s)) fail("unsupported statement");
        return Flow::Next;
    }
};
}

const IR::ConstantExpr& foldScalar(IR::IRContext& ctx, IR::Origin origin, const IR::ValueExpr& expr,
                                   const ResolveBody& resolve, unsigned& budget, bool staged) {
    auto value = Frame{resolve, budget, 0, {}, {}, staged}.eval(expr);
    if (auto i = std::get_if<int64_t>(&value)) return ctx.create<IR::IntegerConstant>(origin, expr.type, *i);
    if (auto b = std::get_if<bool>(&value)) return ctx.create<IR::BoolConstant>(origin, expr.type, *b);
    if (auto f = std::get_if<double>(&value)) return ctx.create<IR::FloatConstant>(origin, expr.type, *f);
    if (auto s = std::get_if<std::string>(&value)) return ctx.create<IR::StringConstant>(origin, expr.type, *s);
    fail("expected a scalar result");
}
}

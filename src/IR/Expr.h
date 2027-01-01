#pragma once
#include "Symbol.h"

namespace Elite {
namespace IR {

struct BlockStmt;
struct Expr : IRNode {
    const Type& type;
    Expr(IRContext& c, Origin o, const Type& t)
        : IRNode(c, std::move(o)), type(t) { c.check(t); }
};
using Expressions = std::vector<const Expr*>;

// Only a ValueExpr can be an arithmetic operand. Reading a place is explicit.
struct ValueExpr : Expr { using Expr::Expr; };
using Values = std::vector<const ValueExpr*>;
struct PlaceExpr : Expr {
    const bool writable;
    PlaceExpr(IRContext& c, Origin o, const Type& t, bool mut)
        : Expr(c, std::move(o), t), writable(mut) {}
};

template<class S>
struct VariableRef final : PlaceExpr {
    const S& variable;
    VariableRef(IRContext& c, Origin o, const S& v)
        : PlaceExpr(c, std::move(o), v.type, v.writable), variable(v) { c.check(v); }
};
using LocalRefExpr = VariableRef<LocalSymbol>;
using GlobalRefExpr = VariableRef<GlobalSymbol>;
using ParameterRefExpr = VariableRef<ParameterSymbol>;

// A temporary supplies a read-only place for projections such as makePoint().x.
struct MaterializeExpr final : PlaceExpr {
    const ValueExpr& value;
    MaterializeExpr(IRContext& c, Origin o, const ValueExpr& v)
        : PlaceExpr(c, std::move(o), v.type, false), value(v) {}
};

struct FieldRefExpr final : PlaceExpr {
    const PlaceExpr& object;
    const FieldSymbol& field;
    FieldRefExpr(IRContext& c, Origin o, const PlaceExpr& base, const FieldSymbol& f)
        : PlaceExpr(c, std::move(o), f.type, base.writable && f.writable),
          object(base), field(f) {
        c.check(base);
        c.check(f);
        if (auto record = dynamic_cast<const StructType*>(&base.type))
            if (f.owner != &record->symbol)
                throw std::invalid_argument("Field does not belong to the receiver type");
    }
};

struct IndexExpr final : PlaceExpr {
    const PlaceExpr& object;
    const Values indices;
    IndexExpr(IRContext& c, Origin o, const Type& element, const PlaceExpr& base, Values coords)
        : PlaceExpr(c, std::move(o), element, base.type.kind == TypeKind::Slice ? static_cast<const SliceType&>(base.type).writable : (base.writable && base.type.kind != TypeKind::String) || base.type.kind == TypeKind::HeapArray), object(base), indices(std::move(coords)) {}
    IndexExpr(IRContext& c, Origin o, const Type& element, const PlaceExpr& base, const ValueExpr& i)
        : IndexExpr(c, std::move(o), element, base, Values{&i}) {}
};

// Bounds are optional and the upper bound is exclusive.
struct SliceExpr final : ValueExpr {
    const ValueExpr& object;
    const ValueExpr* lower;
    const ValueExpr* upper;
    SliceExpr(IRContext& c, Origin o, const Type& result, const ValueExpr& base,
              const ValueExpr* first, const ValueExpr* last)
        : ValueExpr(c, std::move(o), result), object(base), lower(first), upper(last) {
        c.check(base);
        if (first) c.check(*first);
        if (last) c.check(*last);
    }
};

struct AllocateExpr final : ValueExpr {
    const Type& element;
    const ValueExpr* initial;
    const Values dimensions;
    AllocateExpr(IRContext& c, Origin o, const Type& result, const Type& element,
                 const ValueExpr* init, Values dims)
        : ValueExpr(c, std::move(o), result), element(element), initial(init), dimensions(std::move(dims)) {
        c.check(element);
        if (initial) c.check(*initial);
        for (auto dim : dimensions) c.check(*dim);
    }
};

struct DereferenceExpr final : PlaceExpr {
    const ValueExpr& pointer;
    DereferenceExpr(IRContext& c, Origin o, const Type& t, bool mut, const ValueExpr& p)
        : PlaceExpr(c, std::move(o), t, mut), pointer(p) {}
};

struct ConstantExpr : ValueExpr { using ValueExpr::ValueExpr; };
template<class T>
struct Literal final : ConstantExpr {
    const T value;
    Literal(IRContext& c, Origin o, const Type& t, T v)
        : ConstantExpr(c, std::move(o), t), value(std::move(v)) {}
};
struct EnumConstant final : ConstantExpr {
    const std::uint32_t tag;
    EnumConstant(IRContext& c, Origin o, const EnumType& t, std::uint32_t index)
        : ConstantExpr(c, std::move(o), t), tag(index) {
        if (index >= t.variants.size()) throw std::invalid_argument("Invalid enum tag");
    }
};

struct MatchArm {
    const ValueExpr* pattern; // null for the default arm
    const ValueExpr& body;
};

struct MatchExpr final : ValueExpr {
    const ValueExpr& subject;
    const std::vector<MatchArm> cases;
    MatchExpr(IRContext& c, Origin o, const ValueExpr& v, std::vector<MatchArm> arms)
        : ValueExpr(c, std::move(o), arms.at(0).body.type), subject(v), cases(std::move(arms)) {
        c.check(v);
        for (const auto& arm : cases) {
            if (arm.pattern) c.check(*arm.pattern);
            c.check(arm.body);
            if (&arm.body.type != &type || type.kind == TypeKind::Void)
                throw std::invalid_argument("Incompatible match result types");
        }
    }
};

using IntegerConstant = Literal<std::int64_t>;
using UnsignedConstant = Literal<std::uint64_t>;
using FloatConstant = Literal<double>;
using StringConstant = Literal<std::string>;
using BoolConstant = Literal<bool>;
struct NullConstant final : ConstantExpr { using ConstantExpr::ConstantExpr; };

enum class Access { Load, AddressOf, Borrow, Move, Copy };
template<Access K>
struct AccessExpr final : ValueExpr {
    const PlaceExpr& place;
    AccessExpr(IRContext& c, Origin o, const Type& result, const PlaceExpr& p)
        : ValueExpr(c, std::move(o), result), place(p) { c.check(p); }
};
using LoadExpr = AccessExpr<Access::Load>;
using AddressOfExpr = AccessExpr<Access::AddressOf>;
using BorrowExpr = AccessExpr<Access::Borrow>;
using MoveExpr = AccessExpr<Access::Move>;
using CopyExpr = AccessExpr<Access::Copy>;

enum class UnaryOp { Negate, Not, Complement, Length };
enum class BinaryOp { Power, Add, Subtract, Multiply, Divide, Remainder, BitAnd, BitOr, BitXor,
                      ShiftLeft, ShiftRight };
enum class CompareOp { Equal, NotEqual, Less, LessEqual, Greater, GreaterEqual };
enum class LogicalOp { And, Or }; // Short circuit
enum class Conversion { Numeric, BitCast, Upcast, Interface };

template<class Op>
struct UnaryOperation final : ValueExpr {
    const Op operation;
    const ValueExpr& operand;
    UnaryOperation(IRContext& c, Origin o, const Type& t, Op op, const ValueExpr& v)
        : ValueExpr(c, std::move(o), t), operation(op), operand(v) { c.check(v); }
};
using UnaryExpr = UnaryOperation<UnaryOp>;
using ConversionExpr = UnaryOperation<Conversion>;

template<class Op>
struct BinaryOperation final : ValueExpr {
    const Op operation;
    const ValueExpr& left;
    const ValueExpr& right;
    BinaryOperation(IRContext& c, Origin o, const Type& t, Op op,
                    const ValueExpr& a, const ValueExpr& b)
        : ValueExpr(c, std::move(o), t), operation(op), left(a), right(b) {
        c.check(a);
        c.check(b);
    }
};
enum class PointerOp { Add, Subtract, Difference };
using PointerExpr = BinaryOperation<PointerOp>;
using BinaryExpr = BinaryOperation<BinaryOp>;
using CompareExpr = BinaryOperation<CompareOp>;
using LogicalExpr = BinaryOperation<LogicalOp>;

struct FunctionRefExpr final : ValueExpr {
    FunctionRefExpr(IRContext& c, Origin o, const FunctionSymbol& f, const FunctionType& raw)
        : ValueExpr(c, std::move(o), raw), function(f) {
        if (raw.convention != Convention::CPointer || f.signature.convention != Convention::C ||
            raw.parameters != f.signature.parameters || &raw.result != &f.signature.result)
            throw std::invalid_argument("Incompatible C callback signature");
    }
    const FunctionSymbol& function;
    FunctionRefExpr(IRContext& c, Origin o, const FunctionSymbol& f)
        : ValueExpr(c, std::move(o), f.signature), function(f) { c.check(f); }
};

struct CallExpr : ValueExpr {
    const FunctionType& signature;
    const Values arguments; // Evaluation order, receiver first when present.
    CallExpr(IRContext& c, Origin o, const FunctionType& sig, Values args)
        : ValueExpr(c, std::move(o), sig.result), signature(sig), arguments(std::move(args)) {
        c.check(sig);
        if (arguments.size() < sig.parameters.size() || (arguments.size() > sig.parameters.size() && sig.convention != Convention::CVariadic))
            throw std::invalid_argument("Wrong argument count");
        for (std::size_t i = 0; i < arguments.size(); ++i)
            if (!arguments[i] || (i < sig.parameters.size() && &arguments[i]->type != sig.parameters[i]))
                throw std::invalid_argument("Argument type mismatch at " + std::to_string(i));
    }
};

struct DirectCallExpr : CallExpr {
    const FunctionSymbol& function;
    const Types typeArguments;
    DirectCallExpr(IRContext& c, Origin o, const FunctionSymbol& f, Values args, Types ts = {})
        : CallExpr(c, std::move(o), f.signature, std::move(args)),
          function(f), typeArguments(std::move(ts)) { c.check(f); }
};
struct IntrinsicCallExpr final : DirectCallExpr { using DirectCallExpr::DirectCallExpr; };

struct IndirectCallExpr final : CallExpr {
    const ValueExpr& callee;
    IndirectCallExpr(IRContext& c, Origin o, const ValueExpr& f, Values args)
        : CallExpr(c, std::move(o), dynamic_cast<const FunctionType&>(f.type), std::move(args)),
          callee(f) {}
};

struct VirtualCallExpr final : CallExpr {
    const FunctionSymbol& method;
    VirtualCallExpr(IRContext& c, Origin o, const FunctionSymbol& f, Values args)
        : CallExpr(c, std::move(o), f.signature, std::move(args)), method(f) {
        if (arguments.empty()) throw std::invalid_argument("Missing receiver");
    }
};

struct AggregateExpr : ValueExpr {
    const Values elements;
    AggregateExpr(IRContext& c, Origin o, const Type& t, Values items)
        : ValueExpr(c, std::move(o), t), elements(std::move(items)) {}
};
struct TupleExpr final : AggregateExpr { using AggregateExpr::AggregateExpr; };
struct ArrayExpr final : AggregateExpr { using AggregateExpr::AggregateExpr; };
struct ConstructExpr final : AggregateExpr { using AggregateExpr::AggregateExpr; };
struct ClosureExpr final : AggregateExpr {
    const FunctionSymbol& function;
    ClosureExpr(IRContext& c, Origin o, const Type& t, const FunctionSymbol& f, Values captures)
        : AggregateExpr(c, std::move(o), t, std::move(captures)), function(f) {
        c.check(f);
        if (&t != &f.signature) throw std::invalid_argument("Closure signature mismatch");
        for (auto capture : elements) {
            if (!capture) throw std::invalid_argument("Missing capture");
            c.check(*capture);
        }
    }
};

// Resolve the place once, update it, and yield its previous value.
// A separate place operand keeps side effects in e.g. slots[i++] += n single-evaluation.
struct PointerUpdateExpr final : ValueExpr {
    const PlaceExpr& target;
    const ValueExpr& offset;
    const bool subtract;
    PointerUpdateExpr(IRContext& c, Origin o, const Type& t, const PlaceExpr& p,
                      const ValueExpr& n, bool sub)
        : ValueExpr(c, std::move(o), t), target(p), offset(n), subtract(sub) {
        c.check(p);
        c.check(n);
        auto ptr = dynamic_cast<const PointerType*>(&p.type);
        if (!p.writable || !ptr || ptr->element.kind == TypeKind::Void || n.type.kind != TypeKind::Integer)
            throw std::invalid_argument("Expected writable typed pointer and integer offset");
    }
};

struct PostfixExpr final : ValueExpr {
    const PlaceExpr& target;
    const BinaryOp operation;
    PostfixExpr(IRContext& c, Origin o, const PlaceExpr& p, BinaryOp op)
        : ValueExpr(c, std::move(o), p.type), target(p), operation(op) {
        c.check(p);
        auto ptr = dynamic_cast<const PointerType*>(&p.type);
        bool pointer = ptr && ptr->element.kind != TypeKind::Void;
        if (!p.writable || (!pointer && p.type.kind != TypeKind::Integer && p.type.kind != TypeKind::Float)
            || (op != BinaryOp::Add && op != BinaryOp::Subtract))
            throw std::invalid_argument("Expected writable numeric or typed pointer operand for ++ or --");
    }
};

struct AssignExpr final : ValueExpr {
    const PlaceExpr& target;
    const ValueExpr& value;
    AssignExpr(IRContext& c, Origin o, const Type& t, const PlaceExpr& p, const ValueExpr& v)
        : ValueExpr(c, std::move(o), t), target(p), value(v) {
        if (!p.writable || &p.type != &v.type) throw std::invalid_argument("Invalid assignment");
    }
};

struct VoidExpr final : ValueExpr { using ValueExpr::ValueExpr; };

struct ConditionalExpr final : ValueExpr {
    const ValueExpr& condition;
    const ValueExpr& thenValue;
    const ValueExpr& elseValue;
    ConditionalExpr(IRContext& c, Origin o, const ValueExpr& cond,
                    const ValueExpr& a, const ValueExpr& b)
        : ValueExpr(c, std::move(o), a.type), condition(cond), thenValue(a), elseValue(b) {
        c.check(cond);
        if (cond.type.kind != TypeKind::Bool || &a.type != &b.type)
            throw std::invalid_argument("Invalid conditional");
    }
};

struct LetExpr final : ValueExpr {
    const LocalSymbol& variable;
    const ValueExpr& initializer;
    const ValueExpr& body;
    LetExpr(IRContext& c, Origin o, const LocalSymbol& v, const ValueExpr& init,
            const ValueExpr& result)
        : ValueExpr(c, std::move(o), result.type), variable(v), initializer(init), body(result) {
        c.check(v);
        if (&v.type != &init.type) throw std::invalid_argument("Initializer type mismatch");
    }
};

struct BlockExpr final : ValueExpr {
    const BlockStmt& body;
    const ValueExpr& result;
    BlockExpr(IRContext& c, Origin o, const BlockStmt& b, const ValueExpr& v)
        : ValueExpr(c, std::move(o), v.type), body(b), result(v) {}
};

// The runtime descriptor and the storage it describes travel together.
// Only a proven type equality permits a concrete view of erased storage.
struct TypeViewExpr final : ValueExpr {
    const ValueExpr& operand;
    TypeViewExpr(IRContext& c, Origin o, const Type& result, const ValueExpr& value)
        : ValueExpr(c, std::move(o), result), operand(value) {
        c.check(value);
        if ((result.kind == TypeKind::Parameter) == (value.type.kind == TypeKind::Parameter))
            throw std::invalid_argument("Expected one erased side of a type view");
    }
};

struct GenericCallExpr final : ValueExpr {
    const Type& actualType;
    const FunctionSymbol& function;
    const ValueExpr& descriptor;
    const Values arguments;
    GenericCallExpr(IRContext& c, Origin o, const Type& actual, const FunctionSymbol& fn,
                    const ValueExpr& tag, Values args)
        : ValueExpr(c, std::move(o), fn.signature.result.kind == TypeKind::Parameter ? actual : fn.signature.result),
          actualType(actual), function(fn), descriptor(tag), arguments(std::move(args)) {
        const auto& params = fn.signature.parameters;
        if (params.size() != arguments.size() + 1 || params.front() != &tag.type ||
            tag.type.kind != TypeKind::RuntimeType)
            throw std::invalid_argument("Invalid generic call signature");
        for (size_t i = 0; i < arguments.size(); ++i) {
            auto* expected = params[i + 1];
            if (&arguments[i]->type != (expected->kind == TypeKind::Parameter ? &actual : expected))
                throw std::invalid_argument("Generic argument type mismatch at " + std::to_string(i + 1));
        }
    }
};

struct BoundGenericExpr final : ValueExpr {
    const FunctionSymbol& function;
    const ValueExpr& descriptor;
    BoundGenericExpr(IRContext& c, Origin o, const FunctionType& sig, const FunctionSymbol& fn,
                     const ValueExpr& tag)
        : ValueExpr(c, std::move(o), sig), function(fn), descriptor(tag) {}
};

struct TypeValueExpr final : ValueExpr {
    const Type& represented;
    TypeValueExpr(IRContext& c, Origin o, const Type& meta, const Type& t)
        : ValueExpr(c, std::move(o), meta), represented(t) {}
};

}
}

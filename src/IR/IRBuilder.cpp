#include "IRBuilder.h"

namespace Elite {
namespace IR {
const FloatType& TypeContext::floating(unsigned bits) {
    if (bits != 32 && bits != 64) throw std::invalid_argument("Unsupported float width");
    for (auto t : ctx.types) {
        auto f = dynamic_cast<const FloatType*>(t);
        if (f && f->bits == bits) return *f;
    }
    const auto& t = ctx.create<FloatType>({}, bits);
    ctx.types.push_back(&t);
    return t;
}


const Type& TypeContext::primitive(TypeKind kind) {
    if (kind != TypeKind::Void && kind != TypeKind::Bool &&
        kind != TypeKind::String && kind != TypeKind::Dynamic && kind != TypeKind::RuntimeType)
        throw std::invalid_argument("Expected a primitive type");
    for (auto t : ctx.types)
        if (t->kind == kind) return *t;
    const auto& t = ctx.create<Type>({}, kind);
    ctx.types.push_back(&t);
    return t;
}

const IntegerType& TypeContext::integer(unsigned bits, bool sign) {
    if (!bits) throw std::invalid_argument("Zero-width integer");
    for (auto t : ctx.types) {
        auto i = dynamic_cast<const IntegerType*>(t);
        if (i && i->bits == bits && i->isSigned == sign) return *i;
    }
    const auto& t = ctx.create<IntegerType>({}, bits, sign);
    ctx.types.push_back(&t);
    return t;
}

const ReferenceType& TypeContext::reference(const Type& element, bool writable) {
    ctx.check(element);
    for (auto t : ctx.types) {
        auto ref = dynamic_cast<const ReferenceType*>(t);
        if (ref && &ref->element == &element && ref->writable == writable) return *ref;
    }
    const auto& t = ctx.create<ReferenceType>({}, element, writable);
    ctx.types.push_back(&t);
    return t;
}

const FunctionType& TypeContext::function(Types params, const Type& result, Convention cc) {
    ctx.check(result);
    for (auto p : params) {
        if (!p || p->kind == TypeKind::Void) throw std::invalid_argument("Invalid parameter");
        ctx.check(*p);
    }
    for (auto t : ctx.types) {
        auto f = dynamic_cast<const FunctionType*>(t);
        if (f && f->parameters == params && &f->result == &result && f->convention == cc)
            return *f;
    }
    const auto& t = ctx.create<FunctionType>({}, std::move(params), result, cc);
    ctx.types.push_back(&t);
    return t;
}

const IntegerConstant& IRBuilder::integer(const IntegerType& type, std::int64_t value) {
    const auto width = type.bits - (type.isSigned ? 1u : 0u);
    if ((!type.isSigned && value < 0) ||
        (width < 63 && (value >= (std::int64_t{1} << width) ||
                        value < -(std::int64_t{1} << width))))
        throw std::invalid_argument("Integer literal out of range");
    return ctx.create<IntegerConstant>(origin, type, value);
}

const LocalRefExpr& IRBuilder::local(const LocalSymbol& variable) {
    return ctx.create<LocalRefExpr>(origin, variable);
}

const LoadExpr& IRBuilder::load(const PlaceExpr& place) {
    return ctx.create<LoadExpr>(origin, place.type, place);
}

const AddressOfExpr& IRBuilder::addressOf(const PlaceExpr& place) {
    return ctx.create<AddressOfExpr>(origin, types.pointer(place.type, place.writable), place);
}

const PointerExpr& IRBuilder::pointerArithmetic(BinaryOp op, const ValueExpr& left, const ValueExpr& right) {
    auto lhs = dynamic_cast<const PointerType*>(&left.type);
    auto rhs = dynamic_cast<const PointerType*>(&right.type);
    auto ptr = lhs ? lhs : rhs;
    if (!ptr || ptr->element.kind == TypeKind::Void)
        throw std::invalid_argument("Pointer arithmetic requires a non-Void element");
    if (lhs && rhs) {
        if (op != BinaryOp::Subtract || &lhs->element != &rhs->element)
            throw std::invalid_argument("Expected subtraction of pointers to the same element type");
        return ctx.create<PointerExpr>(origin, types.integer(64), PointerOp::Difference, left, right);
    }
    if ((lhs ? right : left).type.kind != TypeKind::Integer ||
        (op != BinaryOp::Add && !(lhs && op == BinaryOp::Subtract)))
        throw std::invalid_argument("Expected pointer + integer, integer + pointer or pointer - integer");
    auto kind = op == BinaryOp::Add ? PointerOp::Add : PointerOp::Subtract;
    return ctx.create<PointerExpr>(origin, *ptr, kind, left, right);
}

const BorrowExpr& IRBuilder::borrow(const PlaceExpr& place, bool writable) {
    if (writable && !place.writable) throw std::invalid_argument("Read-only borrow target");
    return ctx.create<BorrowExpr>(origin, types.reference(place.type, writable), place);
}

const AssignExpr& IRBuilder::assign(const PlaceExpr& target, const ValueExpr& value) {
    ctx.check(target);
    ctx.check(value);
    return ctx.create<AssignExpr>(origin, types.primitive(TypeKind::Void), target, value);
}

static bool numeric(const Type& type) {
    return type.kind == TypeKind::Integer || type.kind == TypeKind::Float;
}

const BinaryExpr& IRBuilder::binary(BinaryOp op, const ValueExpr& left, const ValueExpr& right) {
    if (left.type.kind == TypeKind::String && &left.type == &right.type && op == BinaryOp::Add)
        return ctx.create<BinaryExpr>(origin, left.type, op, left, right);
    if (&left.type != &right.type || !numeric(left.type))
        throw std::invalid_argument("Expected equal numeric types after conversion");
    if (left.type.kind == TypeKind::Float && op != BinaryOp::Add && op != BinaryOp::Subtract &&
        op != BinaryOp::Multiply && op != BinaryOp::Divide)
        throw std::invalid_argument("Expected integer operands");
    return ctx.create<BinaryExpr>(origin, left.type, op, left, right);
}

const ConversionExpr& IRBuilder::numericCast(const ValueExpr& value, const Type& target) {
    const bool tag = value.type.kind == TypeKind::Enum && target.kind == TypeKind::Integer;
    if (!tag && (!numeric(value.type) || !numeric(target)))
        throw std::invalid_argument("Expected numeric conversion");
    return ctx.create<ConversionExpr>(origin, target, Conversion::Numeric, value);
}

const DirectCallExpr& IRBuilder::call(const FunctionSymbol& function, Values args) {
    return ctx.create<DirectCallExpr>(origin, function, std::move(args));
}

const LetExpr& IRBuilder::let(const LocalSymbol& symbol, const ValueExpr& init,
                              const ValueExpr& body) {
    return ctx.create<LetExpr>(origin, symbol, init, body);
}

const BinaryExpr& IRBuilder::replaceOperands(const BinaryExpr& expr, const ValueExpr& left,
                                             const ValueExpr& right) {
    ctx.check(expr);
    if (&left.type != &expr.type || &right.type != &expr.type)
        throw std::invalid_argument("Rewrite changes operand type");
    if (&left == &expr.left && &right == &expr.right) return expr;
    Origin source = expr.origin;
    source.generatedFrom = expr.id;
    return IRBuilder(ctx, std::move(source)).binary(expr.operation, left, right);
}

}
}

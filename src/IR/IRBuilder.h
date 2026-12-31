#pragma once
#include "Declaration.h"
#include "Extension.h"

namespace Elite {
namespace IR {

class IRBuilder {
    IRContext& ctx;
    Origin origin;

public:
    TypeContext types;
    const Origin& source() const { return origin; }
    Origin setSource(Origin next) { return std::exchange(origin, std::move(next)); }

    explicit IRBuilder(IRContext& c, Origin source = {})
        : ctx(c), origin(std::move(source)), types(c) {}

    const IntegerConstant& integer(const IntegerType& type, std::int64_t value);
    const ConstructExpr& construct(const StructType&, Values fields);
    const ArrayExpr& array(Values elements);
    const FieldRefExpr& field(const PlaceExpr&, const std::string& name);
    const IndexExpr& index(const PlaceExpr&, const ValueExpr&);
    const IndexExpr& index(const PlaceExpr&, Values coordinates);
    const LocalRefExpr& local(const LocalSymbol& variable);
    const LoadExpr& load(const PlaceExpr& place);
    const AddressOfExpr& addressOf(const PlaceExpr&);
    const PointerExpr& pointerArithmetic(BinaryOp, const ValueExpr&, const ValueExpr&);
    const BorrowExpr& borrow(const PlaceExpr& place, bool writable = false);
    const AssignExpr& assign(const PlaceExpr& target, const ValueExpr& value);
    const BinaryExpr& binary(BinaryOp op, const ValueExpr& left, const ValueExpr& right);
    const ConversionExpr& numericCast(const ValueExpr& value, const Type& target);
    const DirectCallExpr& call(const FunctionSymbol& function, Values args);
    const LetExpr& let(const LocalSymbol& symbol, const ValueExpr& init, const ValueExpr& body);
    const BinaryExpr& replaceOperands(const BinaryExpr& expr, const ValueExpr& left,
                                      const ValueExpr& right);
};

}
}

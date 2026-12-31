#include "IRBuilder.h"
#include <unordered_set>

namespace Elite::IR {

const StructType& TypeContext::record(const TypeSymbol& symbol) {
    ctx.check(symbol);
    for (auto type : ctx.types) {
        auto record = dynamic_cast<const StructType*>(type);
        if (record && &record->symbol == &symbol) return *record;
    }
    const auto& result = ctx.create<StructType>(symbol.origin, symbol);
    ctx.types.push_back(&result);
    return result;
}

// Register the definition separately so a field can point to the enclosing type.
void TypeContext::define(const StructDecl& decl) {
    ctx.check(decl);
    std::unordered_set<std::string> names;
    for (auto field : decl.fields) {
        if (!names.insert(field->name).second)
            throw std::invalid_argument("Duplicate field: " + decl.record.name + "." + field->name);
        if (field->type.kind == TypeKind::Void)
            throw std::invalid_argument("Void field: " + field->name);
    }
    if (!ctx.definitions.emplace(&decl.record, &decl).second)
        throw std::invalid_argument("Duplicate definition: " + decl.record.name);
}

const StructDecl& TypeContext::definition(const StructType& type) const {
    ctx.check(type);
    if (!type.arguments.empty()) throw std::invalid_argument("Unspecialized struct type");
    return ctx.definition(type.symbol);
}

const StructDecl& IRContext::definition(const TypeSymbol& symbol) const {
    check(symbol);
    auto it = definitions.find(&symbol);
    if (it == definitions.end())
        throw std::invalid_argument("Missing struct definition: " + symbol.name);
    return *it->second;
}

const PointerType& TypeContext::pointer(const Type& element, bool writable) {
    ctx.check(element);
    for (auto type : ctx.types) {
        auto ptr = dynamic_cast<const PointerType*>(type);
        if (ptr && &ptr->element == &element && ptr->writable == writable) return *ptr;
    }
    const auto& result = ctx.create<PointerType>({}, element, writable);
    ctx.types.push_back(&result);
    return result;
}

const ArrayType& TypeContext::array(const Type& element, std::uint64_t length) {
    ctx.check(element);
    if (element.kind == TypeKind::Void) throw std::invalid_argument("Array of Void");
    for (auto type : ctx.types) {
        auto arr = dynamic_cast<const ArrayType*>(type);
        if (arr && &arr->element == &element && arr->length == length) return *arr;
    }
    const auto& result = ctx.create<ArrayType>({}, element, true, length);
    ctx.types.push_back(&result);
    return result;
}

const TupleType& TypeContext::tuple(Types elements) {
    for (auto element : elements) {
        if (!element || element->kind == TypeKind::Void)
            throw std::invalid_argument("Invalid tuple element");
        ctx.check(*element);
    }
    for (auto type : ctx.types) {
        auto tuple = dynamic_cast<const TupleType*>(type);
        if (tuple && tuple->elements == elements) return *tuple;
    }
    const auto& result = ctx.create<TupleType>({}, std::move(elements));
    ctx.types.push_back(&result);
    return result;
}

const ConstructExpr& IRBuilder::construct(const StructType& type, Values values) {
    const auto& fields = types.definition(type).fields;
    if (fields.size() != values.size())
        throw std::invalid_argument("Field count mismatch: " + type.symbol.name);
    for (std::size_t i = 0; i < fields.size(); ++i)
        if (!values[i] || &values[i]->type != &fields[i]->type)
            throw std::invalid_argument("Field type mismatch: " + fields[i]->name);
    return ctx.create<ConstructExpr>(origin, type, std::move(values));
}

const ArrayExpr& IRBuilder::array(Values values) {
    if (values.empty() || !values.front())
        throw std::invalid_argument("Cannot infer array element type");
    const auto& element = values.front()->type;
    for (auto v : values)
        if (!v || &v->type != &element) throw std::invalid_argument("Array element type mismatch");
    const auto& type = types.array(element, values.size());
    return ctx.create<ArrayExpr>(origin, type, std::move(values));
}

const FieldRefExpr& IRBuilder::field(const PlaceExpr& base, const std::string& name) {
    auto record = dynamic_cast<const StructType*>(&base.type);
    if (!record) throw std::invalid_argument("Member access requires a struct place");
    const auto& field = types.definition(*record).field(name);
    return ctx.create<FieldRefExpr>(origin, base, field);
}

const IndexExpr& IRBuilder::index(const PlaceExpr& base, const ValueExpr& index) {
    auto array = dynamic_cast<const ArrayType*>(&base.type);
    if (!array) throw std::invalid_argument("Indexing requires an array");
    if (index.type.kind != TypeKind::Integer) throw std::invalid_argument("Expected integer index");
    if (auto unary = dynamic_cast<const UnaryExpr*>(&index); unary && unary->operation == UnaryOp::Negate) {
        auto literal = dynamic_cast<const IntegerConstant*>(&unary->operand);
        if (literal && literal->value > 0) throw std::invalid_argument("Array index out of bounds");
    }
    if (auto i = dynamic_cast<const IntegerConstant*>(&index)) {
        if (i->value < 0 || static_cast<std::uint64_t>(i->value) >= array->length)
            throw std::invalid_argument("Array index out of bounds");
    }
    return ctx.create<IndexExpr>(origin, array->element, base, index);
}

}

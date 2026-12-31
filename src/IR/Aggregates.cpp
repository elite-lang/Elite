#include "IRBuilder.h"
#include <unordered_set>
#include <limits>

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

const SliceType& TypeContext::slice(const Type& element, bool writable) {
    ctx.check(element);
    for (auto type : ctx.types) {
        auto ptr = dynamic_cast<const SliceType*>(type);
        if (ptr && &ptr->element == &element && ptr->writable == writable) return *ptr;
    }
    const auto& result = ctx.create<SliceType>({}, element, writable);
    ctx.types.push_back(&result);
    return result;
}

const HeapArrayType& TypeContext::heapArray(const Type& element, size_t rank) {
    ctx.check(element);
    if (!rank || element.kind == TypeKind::Void) throw std::invalid_argument("Invalid heap array type");
    for (auto type : ctx.types) {
        auto arr = dynamic_cast<const HeapArrayType*>(type);
        if (arr && &arr->element == &element && arr->rank == rank) return *arr;
    }
    const auto& result = ctx.create<HeapArrayType>({}, element, rank);
    ctx.types.push_back(&result);
    return result;
}

static std::uint64_t elementCount(const Shape& shape) {
    if (shape.empty()) throw std::invalid_argument("Empty array shape");
    std::uint64_t total = 1;
    for (auto n : shape) {
        if (n && total > std::numeric_limits<std::uint64_t>::max() / n)
            throw std::invalid_argument("Array shape overflow");
        total *= n;
    }
    return total;
}

ArrayType::ArrayType(IRContext& c, Origin o, const Type& t, bool mut, Shape dimensions)
    : Type(c, std::move(o), TypeKind::Array), element(t), writable(mut),
      shape(std::move(dimensions)), length(elementCount(shape)) {}

const ArrayType& TypeContext::array(const Type& element, std::uint64_t length) {
    return array(element, Shape{length});
}

const ArrayType& TypeContext::array(const Type& element, Shape shape) {
    ctx.check(element);
    if (element.kind == TypeKind::Void) throw std::invalid_argument("Array of Void");
    for (auto type : ctx.types) {
        auto arr = dynamic_cast<const ArrayType*>(type);
        if (arr && &arr->element == &element && arr->shape == shape) return *arr;
    }
    const auto& result = ctx.create<ArrayType>({}, element, true, std::move(shape));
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
    const auto& layout = types.definition(type);
    if (layout.isUnion) throw std::invalid_argument("Cannot initialize all union fields");
    const auto& fields = layout.fields;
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

static void checkIndex(const ValueExpr& index, std::uint64_t length,
                       const char* error = "Array index out of bounds") {
    if (index.type.kind != TypeKind::Integer) throw std::invalid_argument("Expected integer index");
    if (auto unary = dynamic_cast<const UnaryExpr*>(&index); unary && unary->operation == UnaryOp::Negate) {
        auto literal = dynamic_cast<const IntegerConstant*>(&unary->operand);
        if (literal && literal->value > 0) throw std::invalid_argument(error);
    }
    if (auto i = dynamic_cast<const UnsignedConstant*>(&index); i && i->value >= length)
        throw std::invalid_argument(error);
    if (auto i = dynamic_cast<const IntegerConstant*>(&index)) {
        if (i->value < 0 || static_cast<std::uint64_t>(i->value) >= length)
            throw std::invalid_argument(error);
    }
}

const IndexExpr& IRBuilder::index(const PlaceExpr& base, const ValueExpr& index) {
    return this->index(base, Values{&index});
}

const IndexExpr& IRBuilder::index(const PlaceExpr& base, Values coords) {
    if (base.type.kind == TypeKind::String) {
        if (coords.size() != 1 || !coords.front()) throw std::invalid_argument("Expected one string index");
        auto temp = dynamic_cast<const MaterializeExpr*>(&base);
        auto text = temp ? dynamic_cast<const StringConstant*>(&temp->value) : nullptr;
        checkIndex(*coords.front(), text ? text->value.size() : UINT64_MAX, "String index out of bounds");
        return ctx.create<IndexExpr>(origin, types.integer(8, false), base, std::move(coords));
    }
    if (auto view = dynamic_cast<const SliceType*>(&base.type)) {
        if (coords.size() != 1 || !coords.front()) throw std::invalid_argument("Slice requires one index");
        checkIndex(*coords.front(), UINT64_MAX);
        return ctx.create<IndexExpr>(origin, view->element, base, std::move(coords));
    }
    auto heap = dynamic_cast<const HeapArrayType*>(&base.type);
    auto array = dynamic_cast<const ArrayType*>(&base.type);
    if (!array && !heap) throw std::invalid_argument("Indexing requires an array");
    auto rank = heap ? heap->rank : array->shape.size();
    if (coords.size() != 1 && coords.size() != rank)
        throw std::invalid_argument("Array index rank mismatch");
    for (size_t i = 0; i < coords.size(); ++i) {
        if (!coords[i]) throw std::invalid_argument("Null array index");
        auto limit = heap ? UINT64_MAX : (coords.size() == 1 ? array->length : array->shape[i]);
        checkIndex(*coords[i], limit);
    }
    return ctx.create<IndexExpr>(origin, heap ? heap->element : array->element, base, std::move(coords));
}

}

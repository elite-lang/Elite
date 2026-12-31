#pragma once
#include "IRContext.h"

namespace Elite {
namespace IR {

enum class TypeKind {
    Void, Bool, Integer, Float, String, Pointer, Reference, HeapArray, Slice, Array, Tuple,
    Function, Struct, Enum, Class, Interface, Variant, Closure, Dynamic, Parameter, RuntimeType, Extension
};

struct Type : IRNode {
    const TypeKind kind;
    Type(IRContext& c, Origin o, TypeKind k) : IRNode(c, std::move(o)), kind(k) {}
};
using Types = std::vector<const Type*>;

struct IntegerType final : Type {
    const unsigned bits;
    const bool isSigned;
    IntegerType(IRContext& c, Origin o, unsigned width, bool sign)
        : Type(c, std::move(o), TypeKind::Integer), bits(width), isSigned(sign) {}
};

struct FloatType final : Type {
    const unsigned bits;
    FloatType(IRContext& c, Origin o, unsigned width)
        : Type(c, std::move(o), TypeKind::Float), bits(width) {}
};

template<TypeKind K>
struct ElementType final : Type {
    const Type& element;
    const bool writable;
    const std::uint64_t length;
    ElementType(IRContext& c, Origin o, const Type& t, bool mut, std::uint64_t n = 0)
        : Type(c, std::move(o), K), element(t), writable(mut), length(n) {}
};
using SliceType = ElementType<TypeKind::Slice>;
using PointerType = ElementType<TypeKind::Pointer>;
using ReferenceType = ElementType<TypeKind::Reference>;
struct HeapArrayType final : Type {
    const Type& element;
    const size_t rank;
    HeapArrayType(IRContext& c, Origin o, const Type& t, size_t rank)
        : Type(c, std::move(o), TypeKind::HeapArray), element(t), rank(rank) {}
};

using Shape = std::vector<std::uint64_t>;
struct ArrayType final : Type {
    const Type& element;
    const bool writable;
    const Shape shape;
    const std::uint64_t length; // Total element count in contiguous storage.
    ArrayType(IRContext& c, Origin o, const Type& t, bool mut, Shape dimensions);
    ArrayType(IRContext& c, Origin o, const Type& t, bool mut, std::uint64_t n)
        : ArrayType(c, std::move(o), t, mut, Shape{n}) {}
};

struct TupleType final : Type {
    const Types elements;
    TupleType(IRContext& c, Origin o, Types ts)
        : Type(c, std::move(o), TypeKind::Tuple), elements(std::move(ts)) {}
};

enum class Convention { Elite, C, CPointer, CVariadic };
// Mirrors the native Fn ABI. A null owner selects inline storage.
// For a bound generic, entry is null and the inline payload holds
// the shared code pointer followed by the runtime descriptor pointer.
struct FunctionStorage {
    void* entry;
    void* owner;
    std::uint8_t environment[64];
};

struct FunctionType final : Type {
    const Types parameters;
    // Void for zero results, TupleType for multiple results.
    const Type& result;
    const Convention convention;
    FunctionType(IRContext& c, Origin o, Types p, const Type& r, Convention cc)
        : Type(c, std::move(o), TypeKind::Function), parameters(std::move(p)),
          result(r), convention(cc) {}
};

struct TypeSymbol;
template<TypeKind K>
struct NamedType final : Type {
    const TypeSymbol& symbol;
    const Types arguments;
    NamedType(IRContext& c, Origin o, const TypeSymbol& s, Types args = {})
        : Type(c, std::move(o), K), symbol(s), arguments(std::move(args)) {}
};
struct EnumType final : Type {
    const TypeSymbol& symbol;
    const std::vector<std::string> variants;
    const IntegerType& underlying;
    const std::vector<std::uint64_t> values;
    EnumType(IRContext& c, Origin o, const TypeSymbol& s, std::vector<std::string> names,
             const IntegerType& base, std::vector<std::uint64_t> tags)
        : Type(c, std::move(o), TypeKind::Enum), symbol(s), variants(std::move(names)),
          underlying(base), values(std::move(tags)) {
        if (variants.size() != values.size()) throw std::invalid_argument("Invalid enum values");
    }
};

using StructType = NamedType<TypeKind::Struct>;
using ClassType = NamedType<TypeKind::Class>;
using InterfaceType = NamedType<TypeKind::Interface>;
using VariantType = NamedType<TypeKind::Variant>;
using ClosureType = NamedType<TypeKind::Closure>;
using TypeParameter = NamedType<TypeKind::Parameter>;
using ExtensionType = NamedType<TypeKind::Extension>;

// Canonical types are shared by all builders belonging to the same context.
class TypeContext {
    IRContext& ctx;
public:
    explicit TypeContext(IRContext& c) : ctx(c) {}
    const Type& primitive(TypeKind kind);
    const FloatType& floating(unsigned bits = 64);
    const IntegerType& integer(unsigned bits, bool sign = true);
    const FunctionType& function(Types params, const Type& result,
                                 Convention cc = Convention::Elite);
    const StructType& record(const TypeSymbol& symbol);
    void define(const StructDecl&);
    const StructDecl& definition(const StructType&) const;
    const PointerType& pointer(const Type& element, bool writable = true);
    const SliceType& slice(const Type& element, bool writable);
    const HeapArrayType& heapArray(const Type& element, size_t rank);
    const ArrayType& array(const Type& element, std::uint64_t length);
    const ArrayType& array(const Type& element, Shape shape);
    const TupleType& tuple(Types elements);
    const ReferenceType& reference(const Type& element, bool writable);
};

}
}

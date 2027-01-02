#include "Reflection.h"
#include "Parser/BuildSettings.h"
#include <algorithm>
#include <limits>
#include <map>
#include <set>

namespace Elite::IR {
const Type* builtinType(TypeContext& types, const std::string& name) {
    if (name == "Byte") return &types.integer(8, false);
    if (name == "Int" || name == "int") return &types.integer(32);
    for (auto bits : {8u, 16u, 32u, 64u}) {
        auto suffix = std::to_string(bits);
        if (name == "Int" + suffix) return &types.integer(bits);
        if (name == "UInt" + suffix) return &types.integer(bits, false);
    }
    if (name == "Float32") return &types.floating(32);
    if (name == "float" || name == "Float" || name == "Float64") return &types.floating();
    if (name == "Bool") return &types.primitive(TypeKind::Bool);
    if (name == "String" || name == "string") return &types.primitive(TypeKind::String);
    if (name == "Void" || name == "void") return &types.primitive(TypeKind::Void);
    return nullptr;
}

std::string typeName(const Type& type) {
    if (auto i = dynamic_cast<const IntegerType*>(&type))
        return (i->isSigned ? "Int" : "UInt") + std::to_string(i->bits);
    if (auto f = dynamic_cast<const FloatType*>(&type)) return "Float" + std::to_string(f->bits);
    if (auto e = dynamic_cast<const EnumType*>(&type)) return e->symbol.name;
    if (auto s = dynamic_cast<const StructType*>(&type)) return s->symbol.name;
    if (auto p = dynamic_cast<const PointerType*>(&type))
        return (p->writable ? "*" : "*const ") + typeName(p->element);
    if (auto a = dynamic_cast<const SliceType*>(&type))
        return (a->writable ? "mut slice<" : "slice<") + typeName(a->element) + ">";
    if (auto a = dynamic_cast<const HeapArrayType*>(&type))
        return "[" + typeName(a->element) + ";" + std::string(a->rank - 1, ',') + "]";
    if (auto a = dynamic_cast<const ArrayType*>(&type)) {
        auto text = "[" + typeName(a->element) + "; ";
        for (size_t i = 0; i < a->shape.size(); ++i)
            text += (i ? ", " : "") + std::to_string(a->shape[i]);
        return text + "]";
    }
    if (auto fn = dynamic_cast<const FunctionType*>(&type)) {
        std::string text = fn->convention == Convention::CPointer ? "CFn(" : "Fn(";
        for (auto p : fn->parameters) text += typeName(*p) + ", ";
        return text + typeName(fn->result) + ")";
    }
    switch (type.kind) {
    case TypeKind::RuntimeType: return "Type";
    case TypeKind::Parameter: return static_cast<const TypeParameter&>(type).symbol.name;
    case TypeKind::Bool: return "Bool";
    case TypeKind::String: return "String";
    case TypeKind::Void: return "Void";
    default: throw std::invalid_argument("Unsupported reflected type");
    }
}

namespace {
template<class T> Layout scalar() { return {sizeof(T), alignof(T), {}}; }

using Size = std::uint64_t;
constexpr auto limit = std::numeric_limits<Size>::max();
Size add(Size a, Size b) {
    if (b > limit - a) throw std::invalid_argument("Type layout overflow");
    return a + b;
}
Size alignUp(Size n, Size alignment) {
    return add(n, (alignment - n % alignment) % alignment);
}

struct LayoutQuery {
    const bool cross = !Sdf::setting("ELITE_TARGET_TRIPLE").empty();
    const Size pointer = cross ? (Sdf::buildSetting("target.pointerWidth") == "32" ? 4 : 8) : sizeof(void*);
    const Size wideAlignment = cross ? (Sdf::buildSetting("target.arch") == "Arch.X86" &&
        Sdf::buildSetting("target.os") == "Platform.Linux" ? 4 : 8) : alignof(std::uint64_t);
    std::set<const Type*> active;
    std::map<const Type*, Layout> records;

    Layout get(const Type& type) {
        switch (type.kind) {
        case TypeKind::Slice: {
            auto alignment = std::max(pointer, wideAlignment);
            return {alignUp(alignUp(pointer, wideAlignment) + 8, alignment), alignment, {}};
        }
        case TypeKind::Enum: return get(static_cast<const EnumType&>(type).underlying);
        case TypeKind::Bool: return scalar<bool>();
        case TypeKind::Reference:
        case TypeKind::HeapArray:
        case TypeKind::Pointer:
            return {pointer, pointer, {}};
        case TypeKind::String: return {16, wideAlignment, {}};
        case TypeKind::Function:
            if (static_cast<const FunctionType&>(type).convention == Convention::CPointer)
                return {pointer, pointer, {}};
            return {2 * pointer + sizeof(FunctionStorage::environment), pointer, {}};
        case TypeKind::Integer:
            switch (static_cast<const IntegerType&>(type).bits) {
            case 8: return scalar<std::uint8_t>();
            case 16: return scalar<std::uint16_t>();
            case 32: return scalar<std::uint32_t>();
            case 64: return {8, wideAlignment, {}};
            }
            break;
        case TypeKind::Float:
            return static_cast<const FloatType&>(type).bits == 32 ? scalar<float>() : Layout{8, wideAlignment, {}};
        case TypeKind::Array: {
            auto& a = static_cast<const ArrayType&>(type);
            auto element = get(a.element);
            if (element.size && a.length > limit / element.size)
                throw std::invalid_argument("Array layout overflow");
            return {element.size * a.length, element.alignment, {}};
        }
        case TypeKind::Struct: {
            if (auto it = records.find(&type); it != records.end()) return it->second;
            if (!active.insert(&type).second) throw std::invalid_argument("Recursive value layout");
            auto& decl = type.context.definition(static_cast<const StructType&>(type).symbol);
            Layout result{0, 1, {}};
            for (auto field : decl.fields) {
                auto item = get(field->type);
                result.alignment = std::max(result.alignment, item.alignment);
                auto offset = decl.isUnion ? 0 : alignUp(result.size, item.alignment);
                result.offsets.push_back(offset);
                result.size = std::max(result.size, add(offset, item.size));
            }
            result.size = alignUp(result.size, result.alignment);
            active.erase(&type);
            records.emplace(&type, result);
            return result;
        }
        default: break;
        }
        throw std::invalid_argument("No native layout for " + typeName(type));
    }
};
}
Layout nativeLayout(const Type& type) { return LayoutQuery{}.get(type); }
}

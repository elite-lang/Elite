#include "Elite/CodeGen/CodeGen.h"
#include <set>
#include <sstream>

namespace Elite::CodeGen {
namespace {
using namespace IR;

bool identifier(const std::string& name) {
    static const std::set<std::string> reserved = {
        "alignas", "alignof", "and", "and_eq", "asm", "auto", "bitand", "bitor", "bool",
        "break", "case", "catch", "char", "char8_t", "char16_t", "char32_t", "class",
        "compl", "concept", "const", "consteval", "constexpr", "constinit", "const_cast",
        "continue", "co_await", "co_return", "co_yield", "decltype", "default", "delete",
        "do", "double", "dynamic_cast", "else", "enum", "explicit", "export", "extern",
        "false", "float", "for", "friend", "goto", "if", "inline", "int", "long",
        "mutable", "namespace", "new", "noexcept", "not", "not_eq", "nullptr", "operator",
        "or", "or_eq", "private", "protected", "public", "register", "reinterpret_cast",
        "requires", "restrict", "return", "short", "signed", "sizeof", "static",
        "static_assert", "static_cast", "struct", "switch", "template", "this",
        "thread_local", "throw", "true", "try", "typedef", "typeid", "typename",
        "union", "unsigned", "using", "virtual", "void", "volatile", "wchar_t", "while",
        "xor", "xor_eq", "int8_t", "int16_t", "int32_t", "int64_t", "uint8_t",
        "uint16_t", "uint32_t", "uint64_t", "intptr_t", "uintptr_t", "intmax_t", "uintmax_t"
    };
    constexpr auto letters = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ";
    return !name.empty() && name.find_first_of(letters) == 0 &&
           name.find_first_not_of("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_")
               == std::string::npos && !reserved.contains(name);
}

struct HeaderTypes {
    std::set<std::string> records;
    std::set<const Type*> defined;
    std::ostringstream definitions;

    std::string spelling(const Type& t);
};

std::string HeaderTypes::spelling(const Type& t) {
    switch (t.kind) {
    case TypeKind::Enum: return spelling(static_cast<const EnumType&>(t).underlying);
    case TypeKind::Void: return "void";
    case TypeKind::Bool: return "bool";
    case TypeKind::String: return "const char *";
    case TypeKind::Integer:
        if (auto i = dynamic_cast<const IntegerType*>(&t)) {
            if (i->bits == 8 || i->bits == 16 || i->bits == 32 || i->bits == 64)
                return std::string(i->isSigned ? "int" : "uint") + std::to_string(i->bits) + "_t";
        }
        break;
    case TypeKind::Float:
        if (auto f = dynamic_cast<const FloatType*>(&t)) {
            if (f->bits == 32) return "float";
            if (f->bits == 64) return "double";
        }
        break;
    case TypeKind::Struct: {
        auto& symbol = static_cast<const StructType&>(t).symbol;
        if (!identifier(symbol.name)) throw std::invalid_argument("Invalid C record name");
        if (t.context.definition(symbol).isUnion) throw std::invalid_argument("Unsupported C union by value");
        records.insert("struct " + symbol.name);
        auto name = "struct " + symbol.name;
        if (defined.insert(&t).second) {
            std::ostringstream fields;
            for (auto* f : t.context.definition(symbol).fields) {
                if (!identifier(f->name)) throw std::invalid_argument("Invalid C field name");
                fields << "    " << spelling(f->type) << " " << f->name << ";\n";
            }
            if (fields.str().empty()) throw std::invalid_argument("Empty C record");
            definitions << name << " {\n" << fields.str() << "};\n";
        }
        return name;
    }
    case TypeKind::Function: {
        auto& fn = static_cast<const FunctionType&>(t);
        if (fn.convention != Convention::CPointer) break;
        auto name = "EliteCallback" + std::to_string(t.id);
        if (defined.insert(&t).second) {
            auto ret = spelling(fn.result);
            std::string params;
            for (auto* p : fn.parameters) {
                if (!params.empty()) params += ", ";
                params += spelling(*p);
            }
            definitions << "typedef " << ret << " (*" << name << ")("
                        << (params.empty() ? "void" : params) << ");\n";
        }
        return name;
    }
    case TypeKind::Pointer:
    case TypeKind::Reference: {
        auto pointer = [&](const auto& p) {
            std::string element;
            if (auto record = dynamic_cast<const StructType*>(&p.element)) {
                const auto& name = record->symbol.name;
                if (!identifier(name)) throw std::invalid_argument("Invalid C struct name: " + name);
                element = (t.context.definition(record->symbol).isUnion ? "union " : "struct ") + name;
                records.insert(element);
            } else {
                element = spelling(p.element);
            }
            if (!p.writable) element += " const";
            return element + " *";
        };
        if (auto p = dynamic_cast<const PointerType*>(&t)) return pointer(*p);
        if (auto r = dynamic_cast<const ReferenceType*>(&t)) return pointer(*r);
        break;
    }
    default: break;
    }
    throw std::invalid_argument("Unsupported C ABI type at IR node " + std::to_string(t.id));
}
}

std::string emitCHeader(const IR::Module& module) {
    std::ostringstream out;
    out << "#pragma once\n#include <stdint.h>\n#include <stdbool.h>\n\n"
           "#ifdef __cplusplus\nextern \"C\" {\n#endif\n\n";
    std::set<std::string> names;
    HeaderTypes types;
    std::ostringstream prototypes;
    bool returnsText = false;
    for (auto member : module.members) {
        auto fn = dynamic_cast<const IR::FunctionDecl*>(member);
        if (!fn || !fn->isPublic || !fn->function.builtin.empty() || fn->function.name == "main") continue;
        if (!fn->parameters.empty() && fn->parameters.front()->type.kind == IR::TypeKind::RuntimeType) continue;
        const auto& name = fn->function.name;
        if (!identifier(name) || !names.insert(name).second)
            throw std::invalid_argument("Invalid or duplicate C function name: " + name);
        if (fn->function.signature.convention == Convention::Elite)
            throw std::invalid_argument("Use @c for C exports: " + name);
        if (fn->body && fn->function.signature.result.kind == TypeKind::String) returnsText = true;
        prototypes << types.spelling(fn->function.signature.result) << ' ' << name << '(';
        if (fn->parameters.empty()) prototypes << "void";
        std::set<std::string> params;
        for (auto param : fn->parameters) {
            if (!params.empty()) prototypes << ", ";
            if (param->type.kind == IR::TypeKind::Void || !params.insert(param->name).second)
                throw std::invalid_argument("Invalid C parameter in " + name);
            prototypes << types.spelling(param->type);
            // C prototypes permit unnamed parameters, including for Elite-only names.
            if (identifier(param->name)) prototypes << ' ' << param->name;
        }
        if (fn->function.signature.convention == Convention::CVariadic) prototypes << ", ...";
        prototypes << ");\n";
    }
    for (const auto& name : types.records) out << name << ";\n";
    out << types.definitions.str() << prototypes.str();
    if (returnsText) out << "void elite_string_free(const char *);\n";
    out << "\n#ifdef __cplusplus\n}\n#endif\n";
    return out.str();
}
}

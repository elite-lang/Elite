#include "IRTranslate.h"
#include "IR/Reflection.h"
#include <set>

namespace Elite::Translater {
namespace A = AST;
namespace I = IR;

std::optional<Translation::Meta> Translation::reflect(A::Expr expr) {
    // Probe only reflection expressions. An ordinary member/index expression
    // must not cause the base expression to be translated twice.
    if (!expr.is<A::CallExpr>() && !expr.is<A::MemberExpr>() && !expr.is<A::IndexExpr>()) return {};
    auto range = expr.node()->source;
    I::Origin origin;
    origin.line = range.line;
    origin.column = range.column;
    auto number = [&](std::uint64_t n) -> Meta {
        if (n > INT32_MAX) throw std::invalid_argument("Reflection result exceeds Int32");
        return &context.create<I::IntegerConstant>(origin, builder.types.integer(32), static_cast<std::int64_t>(n));
    };
    auto text = [&](const std::string& s) -> Meta {
        return &context.create<I::StringConstant>(origin, builder.types.primitive(I::TypeKind::String), s);
    };
    auto boolean = [&](bool b) -> Meta {
        return &context.create<I::BoolConstant>(origin, builder.types.primitive(I::TypeKind::Bool), b);
    };
    auto object = [&](A::Expr base) -> std::optional<Meta> {
        if (base.is<A::Identifier>())
            if (auto v = constant(base.as<A::Identifier>().name())) return *v;
        if (base.is<A::QuoteExpr>()) return quote(base.as<A::QuoteExpr>().fragment());
        return reflect(base);
    };
    auto children = [](const SyntaxValue& syntax) {
        std::vector<A::NodeRef> result;
        const auto& node = syntax.fragment.node();
        for (const auto& field : node->schema().fields)
            if (field.type == A::Type::Child)
                for (const auto& item : node->get(field.name)) result.push_back(item.asChild());
        return result;
    };
    if (expr.is<A::IndexExpr>()) {
        auto index = expr.as<A::IndexExpr>();
        auto base = object(index.object());
        if (!base) return {};
        if (auto syntax = std::get_if<SyntaxValue>(&*base)) {
            auto indices = index.indices();
            if (indices.size() != 1 || !indices.front().is<A::IntLiteral>())
                throw std::invalid_argument("Expected one constant syntax index");
            auto n = indices.front().as<A::IntLiteral>().value();
            auto nodes = children(*syntax);
            if (n < 0 || static_cast<size_t>(n) >= nodes.size())
                throw std::invalid_argument("Syntax child index out of bounds");
            return SyntaxValue{A::Syntax(nodes[n]), syntax->environment};
        }
        if (!std::holds_alternative<Fields>(*base)) return {};
        auto record = std::get<Fields>(*base).record;
        auto indices = index.indices();
        if (indices.size() != 1 || !indices.front().is<A::IntLiteral>())
            throw std::invalid_argument("Expected one constant field index");
        auto n = indices.front().as<A::IntLiteral>().value();
        if (n < 0 || static_cast<size_t>(n) >= builder.types.definition(*record).fields.size())
            throw std::invalid_argument("Field index out of bounds");
        return Field{record, static_cast<size_t>(n)};
    }
    if (expr.is<A::MemberExpr>()) {
        auto member = expr.as<A::MemberExpr>();
        auto base = object(member.object());
        if (!base) return {};
        auto key = member.member().name();
        if (auto syntax = std::get_if<SyntaxValue>(&*base)) {
            if (key == "kind") return text(syntax->fragment.kind());
            if (key == "line") return number(syntax->fragment.node()->source.line);
            if (key == "column") return number(syntax->fragment.node()->source.column);
            if (key == "childCount") return number(children(*syntax).size());
            throw std::invalid_argument("Unknown syntax property: " + key);
        }
        if (auto fields = std::get_if<Fields>(&*base)) {
            if (key == "length") return number(builder.types.definition(*fields->record).fields.size());
            throw std::invalid_argument("Unknown field list property: " + key);
        }
        auto field = std::get_if<Field>(&*base);
        if (!field) return {};
        auto symbol = builder.types.definition(*field->record).fields.at(field->index);
        if (key == "name") return text(symbol->name);
        if (key == "type") return &symbol->type;
        if (key == "writable") return boolean(symbol->writable);
        if (key == "offset") return number(I::nativeLayout(*field->record).offsets.at(field->index));
        throw std::invalid_argument("Unknown field property: " + key);
    }
    auto call = expr.as<A::CallExpr>();
    if (!call.callee().is<A::Identifier>()) return {};
    auto name = call.callee().as<A::Identifier>().name();
    static const std::set<std::string> builtins{
        "typeOf", "typeName", "sizeOf", "alignOf", "fields", "fieldCount", "isInteger",
        "isFloat", "isSigned", "isStruct", "isUnion", "isEnum", "underlyingType", "isArray", "isPointer", "isFunction", "bitWidth"
    };
    if (!builtins.contains(name) || shadowsBuiltin(name)) return {};
    auto args = call.arguments();
    if (args.size() != 1) throw std::invalid_argument(name + " expects one argument");
    if (name == "typeOf") return &expression(args.front()).type;
    const auto* type = &reflectionTarget(args.front());
    if (name == "typeName") return text(I::typeName(*type));
    if (name == "sizeOf") return number(I::nativeLayout(*type).size);
    if (name == "alignOf") return number(I::nativeLayout(*type).alignment);
    if (name == "isInteger") return boolean(type->kind == I::TypeKind::Integer);
    if (name == "isFloat") return boolean(type->kind == I::TypeKind::Float);
    if (name == "isEnum") return boolean(type->kind == I::TypeKind::Enum);
    if (name == "underlyingType") {
        auto e = dynamic_cast<const I::EnumType*>(type);
        if (!e) throw std::invalid_argument("underlyingType expects an enum");
        return &e->underlying;
    }
    if (name == "isStruct" || name == "isUnion") {
        auto record = dynamic_cast<const I::StructType*>(type);
        return boolean(record && builder.types.definition(*record).isUnion == (name == "isUnion"));
    }
    if (name == "isArray") return boolean(type->kind == I::TypeKind::Array || type->kind == I::TypeKind::HeapArray);
    if (name == "isPointer") return boolean(type->kind == I::TypeKind::Pointer);
    if (name == "isFunction") return boolean(type->kind == I::TypeKind::Function);
    if (name == "isSigned") {
        auto i = dynamic_cast<const I::IntegerType*>(type);
        return boolean(i && i->isSigned);
    }
    if (name == "bitWidth") {
        if (auto i = dynamic_cast<const I::IntegerType*>(type)) return number(i->bits);
        if (auto f = dynamic_cast<const I::FloatType*>(type)) return number(f->bits);
        throw std::invalid_argument("bitWidth expects a numeric type");
    }
    auto record = dynamic_cast<const I::StructType*>(type);
    if (!record) throw std::invalid_argument(name + " expects a struct type");
    if (name == "fieldCount") return number(builder.types.definition(*record).fields.size());
    return Fields{record};
}
}

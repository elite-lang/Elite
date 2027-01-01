#include "IRTranslate.h"
#include "IR/Schema.h"

namespace Elite::Translater {
namespace I = IR;
namespace {
const I::Symbol* binding(const I::IRNode& node) {
    if (auto n = dynamic_cast<const I::Declaration*>(&node)) return &n->symbol;
    if (auto n = dynamic_cast<const I::DirectCallExpr*>(&node)) return &n->function;
    if (auto n = dynamic_cast<const I::GenericCallExpr*>(&node)) return &n->function;
    if (auto n = dynamic_cast<const I::FunctionRefExpr*>(&node)) return &n->function;
    if (auto n = dynamic_cast<const I::VariableDeclStmt*>(&node)) return &n->variable;
    if (auto n = dynamic_cast<const I::LocalRefExpr*>(&node)) return &n->variable;
    if (auto n = dynamic_cast<const I::ParameterRefExpr*>(&node)) return &n->variable;
    if (auto n = dynamic_cast<const I::GlobalRefExpr*>(&node)) return &n->variable;
    if (auto n = dynamic_cast<const I::FieldRefExpr*>(&node)) return &n->field;
    return nullptr;
}

const I::Type* nodeType(const I::IRNode& node) {
    if (auto e = dynamic_cast<const I::Expr*>(&node)) return &e->type;
    if (auto f = dynamic_cast<const I::FunctionDecl*>(&node)) return &f->function.signature;
    if (auto d = dynamic_cast<const I::VariableDeclStmt*>(&node)) return &d->variable.type;
    return nullptr;
}
}

CT::Node Translation::irChild(CT::Node node, size_t index) {
    const I::IRNode* result = nullptr;
    size_t i = 0;
    I::forEachChild(*node.value, [&](const I::IRNode& child) {
        chargeIR();
        if (i++ == index) result = &child;
    });
    if (!result) throw std::invalid_argument("IR child index out of bounds");
    return {result};
}

Translation::Meta Translation::irProperty(CT::Node handle, const std::string& key) {
    chargeIR();
    auto& n = *handle.value;
    auto number = [&](size_t i) -> Meta {
        if (i > INT32_MAX) throw std::invalid_argument("IR property exceeds Int32");
        return &builder.integer(builder.types.integer(32), i);
    };
    auto text = [&](std::string_view s) -> Meta {
        return &context.create<I::StringConstant>(n.origin, builder.types.primitive(I::TypeKind::String), std::string(s));
    };
    auto flag = [&](bool value) -> Meta {
        return &context.create<I::BoolConstant>(n.origin, builder.types.primitive(I::TypeKind::Bool), value);
    };
    if (key == "kind") return text(I::nodeName(I::kindOf(n)));
    if (key == "line") return number(n.origin.line);
    if (key == "column") return number(n.origin.column);
    if (key == "childCount") {
        size_t count = 0;
        I::forEachChild(n, [&](const I::IRNode&) { chargeIR(); ++count; });
        return number(count);
    }
    if (auto ret = dynamic_cast<const I::ReturnStmt*>(&n); ret && key == "hasResult")
        return flag(ret->result);
    if (key == "hasType") return flag(nodeType(n));
    if (key == "type" && nodeType(n)) return nodeType(n);
    if (key == "hasBinding") return flag(binding(n));
    if (key == "name" && binding(n)) return text(binding(n)->name);
    if (key == "value")
        if (auto literal = dynamic_cast<const I::ConstantExpr*>(&n)) return literal;
    if (auto f = dynamic_cast<const I::FunctionDecl*>(&n)) {
        if (key == "hasBody") return flag(f->body);
        if (key == "parameterCount") return number(f->parameters.size());
        if (key == "resultType") return &f->function.signature.result;
    }
    if (auto call = dynamic_cast<const I::DirectCallExpr*>(&n)) {
        if (key == "signature") return &call->function.signature;
        if (key == "argumentCount") return number(call->arguments.size());
    }
    throw std::invalid_argument("Unavailable IR property " + key + " on " + std::string(I::nodeName(I::kindOf(n))));
}

Translation::Meta Translation::irMethod(CT::Node handle, const std::string& op, AST::CallExpr call) {
    chargeIR();
    auto args = call.arguments();
    if (args.size() != (op == "replacing" ? 2u : 1u))
        throw std::invalid_argument("Wrong argument count for IRNode." + op);
    auto argument = [&](size_t i) -> const I::IRNode& {
        auto value = evaluate(args.at(i));
        auto node = value ? std::get_if<CT::Node>(&*value) : nullptr;
        if (!node) throw std::invalid_argument("Expected IRNode in " + op);
        return *node->value;
    };
    auto& n = *handle.value;
    if (op == "sameBinding") {
        auto a = binding(n);
        auto b = binding(argument(0));
        return &context.create<I::BoolConstant>(n.origin, builder.types.primitive(I::TypeKind::Bool), a && a == b);
    }
    if (op == "replacing") {
        if (!dynamic_cast<const I::FunctionDecl*>(&n))
            throw std::invalid_argument("IR replacement requires a function root");
        auto& old = argument(0);
        auto& next = argument(1);
        if (!dynamic_cast<const I::Expr*>(&old))
            throw std::invalid_argument("IR replacement requires an expression");
        bool found = false;
        auto& result = I::rewriteWithOriginal(context, n, [&](auto& original, auto& rebuilt) -> const I::IRNode& {
            chargeIR();
            if (&original != &old) return rebuilt;
            found = true;
            return next;
        });
        if (!found) throw std::invalid_argument("IR expression does not belong to this function");
        return CT::Node{&result};
    }
    auto fn = dynamic_cast<const I::FunctionDecl*>(&n);
    if (!fn) throw std::invalid_argument("Expected an IR function declaration");
    auto index = dynamic_cast<const I::IntegerConstant*>(&fold(expression(args.front())));
    if (!index || index->value < 0 || uint64_t(index->value) >= fn->parameters.size())
        throw std::invalid_argument("IR parameter index out of bounds");
    auto p = fn->parameters[index->value];
    if (op == "parameterType") return &p->type;
    return &context.create<I::StringConstant>(n.origin, builder.types.primitive(I::TypeKind::String), p->name);
}
}

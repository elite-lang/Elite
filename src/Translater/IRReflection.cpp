#include "IR/OperationName.h"
#include "IRTranslate.h"
#include "Comptime.h"
#include "IR/Schema.h"
#include <algorithm>
#include <unordered_set>

namespace Elite::Translater {
namespace I = IR;
namespace {
const I::Symbol* binding(const I::IRNode& node) {
    if (auto n = dynamic_cast<const I::Declaration*>(&node)) return &n->symbol;
    if (auto n = dynamic_cast<const I::DirectCallExpr*>(&node)) return &n->function;
    if (auto n = dynamic_cast<const I::GenericCallExpr*>(&node)) return &n->function;
    if (auto n = dynamic_cast<const I::VirtualCallExpr*>(&node)) return &n->method;
    if (auto n = dynamic_cast<const I::BoundGenericExpr*>(&node)) return &n->function;
    if (auto n = dynamic_cast<const I::FunctionRefExpr*>(&node)) return &n->function;
    if (auto n = dynamic_cast<const I::VariableDeclStmt*>(&node)) return &n->variable;
    if (auto n = dynamic_cast<const I::LocalRefExpr*>(&node)) return &n->variable;
    if (auto n = dynamic_cast<const I::ParameterRefExpr*>(&node)) return &n->variable;
    if (auto n = dynamic_cast<const I::GlobalRefExpr*>(&node)) return &n->variable;
    if (auto n = dynamic_cast<const I::FieldRefExpr*>(&node)) return &n->field;
    if (auto n = dynamic_cast<const I::LoopStmt*>(&node)) return &n->label;
    if (auto n = dynamic_cast<const I::JumpStmt*>(&node)) return &n->target;
    if (auto n = dynamic_cast<const I::ReturnStmt*>(&node)) return &n->target;
    if (auto n = dynamic_cast<const I::CleanupStmt*>(&node)) return &n->region;
    if (auto n = dynamic_cast<const I::ClosureExpr*>(&node)) return &n->function;
    if (auto n = dynamic_cast<const I::LetExpr*>(&node)) return &n->variable;
    return nullptr;
}

struct CallView {
    const I::FunctionType& signature;
    const I::Values& arguments;
};

std::optional<CallView> callView(const I::IRNode& node) {
    if (auto call = dynamic_cast<const I::CallExpr*>(&node))
        return CallView{call->signature, call->arguments};
    if (auto call = dynamic_cast<const I::GenericCallExpr*>(&node))
        return CallView{call->function.signature, call->arguments};
    return std::nullopt;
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
    return {result, node.resolve};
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
    if (key == "directCallClosure") {
        auto root = dynamic_cast<const I::FunctionDecl*>(&n);
        if (!root || !handle.resolve)
            throw std::invalid_argument("Expected a bound IR function for directCallClosure");
        // Use the output as a FIFO. Keep a rewritten root even if a recursive
        // call would resolve its symbol back to the original declaration.
        auto functions = std::make_shared<CT::Aggregate>();
        std::unordered_set<const I::FunctionSymbol*> seen{&root->function};
        functions->items.emplace_back(handle);
        for (size_t i = 0; i < functions->items.size(); ++i) {
            auto decl = std::get<CT::Node>(functions->items[i]).value;
            auto& fn = static_cast<const I::FunctionDecl&>(*decl);
            if (!fn.body)
                throw std::invalid_argument("Missing body in direct call closure: " + fn.function.name);
            I::walk(*fn.body, [&](const I::IRNode& child) {
                chargeIR();
                auto call = dynamic_cast<const I::DirectCallExpr*>(&child);
                if (!call || dynamic_cast<const I::IntrinsicCallExpr*>(call)) return;
                if (!seen.insert(&call->function).second) return;
                auto& target = handle.resolve(call->function);
                functions->items.emplace_back(CT::Node{&target, handle.resolve});
            });
        }
        return functions;
    }
    if (key == "newFrame") {
        auto frame = std::make_shared<CT::IRFrame>();
        frame->function = dynamic_cast<const I::FunctionDecl*>(&n);
        return frame;
    }
    if (auto call = dynamic_cast<const I::DirectCallExpr*>(&n); call && key == "callee") {
        if (!handle.resolve) throw std::invalid_argument("Expected a bound IR call");
        return CT::Node{&handle.resolve(call->function)};
    }
    if (auto post = dynamic_cast<const I::PostfixExpr*>(&n); post && key == "op")
        return text(post->operation == I::BinaryOp::Add ? "++" : "--");
    if (auto logic = dynamic_cast<const I::LogicalExpr*>(&n); logic && key == "op")
        return text(logic->operation == I::LogicalOp::And ? "&&" : "||");
    if (auto unary = dynamic_cast<const I::UnaryExpr*>(&n); unary && key == "op") {
        switch (unary->operation) {
        case I::UnaryOp::Not: return text("!");
        case I::UnaryOp::Negate: return text("-");
        case I::UnaryOp::Complement: return text("~");
        default: break;
        }
    }
    if (key == "kind") return text(I::nodeName(I::kindOf(n)));
    // Context-local identity for the scalar bootstrap bridge. Never a package ID.
    if (key == "bindingId" && binding(n)) return number(binding(n)->id);
    if (key == "integerText") {
        if (auto literal = dynamic_cast<const I::IntegerConstant*>(&n))
            return text(std::to_string(literal->value));
    }
    if (key == "line") return number(n.origin.line);
    if (key == "column") return number(n.origin.column);
    if (key == "childCount") {
        size_t count = 0;
        I::forEachChild(n, [&](const I::IRNode&) { chargeIR(); ++count; });
        return number(count);
    }
    if (key == "fieldCount") return number(I::fieldsOf(I::kindOf(n)).size());
    if (auto binary = dynamic_cast<const I::BinaryExpr*>(&n); binary && key == "op") {
        for (auto& [token, operation] : arithmetic)
            if (operation == binary->operation) return text(token);
    }
    if (auto cmp = dynamic_cast<const I::CompareExpr*>(&n); cmp && key == "op") {
        switch (cmp->operation) {
        case I::CompareOp::Equal: return text("==");
        case I::CompareOp::NotEqual: return text("!=");
        case I::CompareOp::Less: return text("<");
        case I::CompareOp::LessEqual: return text("<=");
        case I::CompareOp::Greater: return text(">");
        case I::CompareOp::GreaterEqual: return text(">=");
        }
    }
    if (key == "isStatement") return flag(dynamic_cast<const I::Stmt*>(&n));
    if (key == "isExpression") return flag(dynamic_cast<const I::Expr*>(&n));
    if (key == "isPlace") return flag(dynamic_cast<const I::PlaceExpr*>(&n));
    if (key == "isConstant") return flag(dynamic_cast<const I::ConstantExpr*>(&n));
    if (key == "writable") {
        auto place = dynamic_cast<const I::PlaceExpr*>(&n);
        return flag(place && place->writable);
    }
    if (key == "hasType") return flag(nodeType(n));
    if (key == "type" && nodeType(n)) return nodeType(n);
    if (key == "hasBinding") return flag(binding(n));
    if (key == "name" && binding(n)) return text(binding(n)->name);
    if (key == "value")
        if (auto literal = dynamic_cast<const I::ConstantExpr*>(&n)) return literal;
    if (auto f = dynamic_cast<const I::FunctionDecl*>(&n)) {
        if (key == "body" && f->body) return CT::Node{f->body};
        if (key == "hasBody") return flag(f->body);
        if (key == "parameterCount") return number(f->parameters.size());
        if (key == "resultType") return &f->function.signature.result;
    }
    auto call = callView(n);
    if (key == "isCall") return flag(call.has_value());
    if (call) {
        if (key == "signature") return &call->signature;
        if (key == "argumentCount") return number(call->arguments.size());
    }
    if (auto x = dynamic_cast<const I::BlockStmt*>(&n)) {
        if (key == "statementCount") return number(x->statements.size());
        if (key == "cleanupCount") return number(x->onFallthrough.size());
    }
    if (auto x = dynamic_cast<const I::CleanupStmt*>(&n)) {
        if (key == "action") return CT::Node{&x->action};
    }
    if (auto x = dynamic_cast<const I::FreeStmt*>(&n)) {
        if (key == "target") return CT::Node{&x->target};
    }
    if (auto x = dynamic_cast<const I::ExprStmt*>(&n)) {
        if (key == "expression") return CT::Node{&x->expression};
    }
    if (auto x = dynamic_cast<const I::VariableDeclStmt*>(&n)) {
        if (key == "hasInitializer") return flag(x->initializer);
        if (key == "initializer" && x->initializer) return CT::Node{x->initializer};
    }
    if (auto x = dynamic_cast<const I::IfStmt*>(&n)) {
        if (key == "condition") return CT::Node{&x->condition};
        if (key == "thenBranch") return CT::Node{&x->thenBranch};
        if (key == "hasElseBranch") return flag(x->elseBranch);
        if (key == "elseBranch" && x->elseBranch) return CT::Node{x->elseBranch};
    }
    if (auto x = dynamic_cast<const I::LoopStmt*>(&n)) {
        if (key == "body") return CT::Node{&x->body};
    }
    if (auto x = dynamic_cast<const I::WhileStmt*>(&n)) {
        if (key == "condition") return CT::Node{&x->condition};
        if (key == "test") return text(I::operationName(x->test));
    }
    if (auto x = dynamic_cast<const I::ForStmt*>(&n)) {
        if (key == "init") return CT::Node{&x->init};
        if (key == "step") return CT::Node{&x->step};
    }
    if (auto x = dynamic_cast<const I::JumpStmt*>(&n)) {
        if (key == "cleanupCount") return number(x->onExit.size());
    }
    if (auto x = dynamic_cast<const I::ReturnStmt*>(&n)) {
        if (key == "hasResult") return flag(x->result);
        if (key == "result" && x->result) return CT::Node{x->result};
        if (key == "cleanupCount") return number(x->onExit.size());
    }
    if (auto x = dynamic_cast<const I::SwitchStmt*>(&n)) {
        if (key == "subject") return CT::Node{&x->subject};
        if (key == "caseCount") return number(x->cases.size());
    }
    if (auto x = dynamic_cast<const I::MatchExpr*>(&n)) {
        if (key == "subject") return CT::Node{&x->subject};
        if (key == "caseCount") return number(x->cases.size());
    }
    if (auto x = dynamic_cast<const I::ThrowStmt*>(&n)) {
        if (key == "error") return CT::Node{&x->error};
    }
    if (auto x = dynamic_cast<const I::TryStmt*>(&n)) {
        if (key == "body") return CT::Node{&x->body};
        if (key == "handler") return CT::Node{&x->handler};
    }
    if (auto x = dynamic_cast<const I::ExtensionStmt*>(&n)) {
        if (key == "expression") return CT::Node{&x->operation};
    }
    if (auto x = dynamic_cast<const I::MaterializeExpr*>(&n)) {
        if (key == "storedValue") return CT::Node{&x->value};
    }
    if (auto x = dynamic_cast<const I::FieldRefExpr*>(&n)) {
        if (key == "fieldIndex") {
            auto& type = dynamic_cast<const I::StructType&>(x->object.type);
            auto& layout = context.definition(type.symbol);
            if (layout.isUnion) throw std::invalid_argument("Unsupported IR union access");
            for (size_t i = 0; i < layout.fields.size(); ++i) {
                chargeIR();
                if (layout.fields[i] == &x->field) return number(i);
            }
            throw std::invalid_argument("Field not in IR record");
        }
        if (key == "object") return CT::Node{&x->object};
    }
    if (auto x = dynamic_cast<const I::IndexExpr*>(&n)) {
        if (key == "object") return CT::Node{&x->object};
        if (key == "indexCount") return number(x->indices.size());
        if (auto array = dynamic_cast<const I::ArrayType*>(&x->object.type)) {
            if (key == "arrayRank") return number(array->shape.size());
            if (key == "arrayLength")
                return &context.create<I::UnsignedConstant>(n.origin, builder.types.integer(64, false), array->length);
        }
    }
    if (auto x = dynamic_cast<const I::SliceExpr*>(&n)) {
        if (key == "object") return CT::Node{&x->object};
        if (key == "hasLower") return flag(x->lower);
        if (key == "lower" && x->lower) return CT::Node{x->lower};
        if (key == "hasUpper") return flag(x->upper);
        if (key == "upper" && x->upper) return CT::Node{x->upper};
    }
    if (auto x = dynamic_cast<const I::AllocateExpr*>(&n)) {
        if (key == "elementType") return &x->element;
        if (key == "hasInitial") return flag(x->initial);
        if (key == "initial" && x->initial) return CT::Node{x->initial};
        if (key == "dimensionCount") return number(x->dimensions.size());
    }
    if (auto x = dynamic_cast<const I::DereferenceExpr*>(&n)) {
        if (key == "pointer") return CT::Node{&x->pointer};
    }
    if (auto x = dynamic_cast<const I::LoadExpr*>(&n)) {
        if (key == "place") return CT::Node{&x->place};
    }
    if (auto x = dynamic_cast<const I::AddressOfExpr*>(&n)) {
        if (key == "place") return CT::Node{&x->place};
    }
    if (auto x = dynamic_cast<const I::BorrowExpr*>(&n)) {
        if (key == "place") return CT::Node{&x->place};
    }
    if (auto x = dynamic_cast<const I::MoveExpr*>(&n)) {
        if (key == "place") return CT::Node{&x->place};
    }
    if (auto x = dynamic_cast<const I::CopyExpr*>(&n)) {
        if (key == "place") return CT::Node{&x->place};
    }
    if (auto x = dynamic_cast<const I::UnaryExpr*>(&n)) {
        if (key == "operation") return text(I::operationName(x->operation));
        if (key == "operand") return CT::Node{&x->operand};
    }
    if (auto x = dynamic_cast<const I::ConversionExpr*>(&n)) {
        if (key == "operation") return text(I::operationName(x->operation));
        if (key == "operand") return CT::Node{&x->operand};
    }
    if (auto x = dynamic_cast<const I::BinaryExpr*>(&n)) {
        if (key == "operation") return text(I::operationName(x->operation));
        if (key == "left") return CT::Node{&x->left};
        if (key == "right") return CT::Node{&x->right};
    }
    if (auto x = dynamic_cast<const I::PointerExpr*>(&n)) {
        if (key == "operation") return text(I::operationName(x->operation));
        if (key == "left") return CT::Node{&x->left};
        if (key == "right") return CT::Node{&x->right};
    }
    if (auto x = dynamic_cast<const I::CompareExpr*>(&n)) {
        if (key == "operation") return text(I::operationName(x->operation));
        if (key == "left") return CT::Node{&x->left};
        if (key == "right") return CT::Node{&x->right};
    }
    if (auto x = dynamic_cast<const I::LogicalExpr*>(&n)) {
        if (key == "operation") return text(I::operationName(x->operation));
        if (key == "left") return CT::Node{&x->left};
        if (key == "right") return CT::Node{&x->right};
    }
    if (auto x = dynamic_cast<const I::IndirectCallExpr*>(&n)) {
        if (key == "callee") return CT::Node{&x->callee};
    }
    if (auto x = dynamic_cast<const I::DirectCallExpr*>(&n)) {
        if (key == "typeArgumentCount") return number(x->typeArguments.size());
    }
    if (auto x = dynamic_cast<const I::GenericCallExpr*>(&n)) {
        if (key == "descriptor") return CT::Node{&x->descriptor};
        if (key == "actualType") return &x->actualType;
    }
    if (auto x = dynamic_cast<const I::BoundGenericExpr*>(&n)) {
        if (key == "descriptor") return CT::Node{&x->descriptor};
    }
    if (auto x = dynamic_cast<const I::AggregateExpr*>(&n)) {
        if (key == "elementCount") return number(x->elements.size());
    }
    if (auto x = dynamic_cast<const I::PointerUpdateExpr*>(&n)) {
        if (key == "target") return CT::Node{&x->target};
        if (key == "offset") return CT::Node{&x->offset};
        if (key == "subtract") return flag(x->subtract);
    }
    if (auto x = dynamic_cast<const I::PostfixExpr*>(&n)) {
        if (key == "target") return CT::Node{&x->target};
        if (key == "operation") return text(I::operationName(x->operation));
    }
    if (auto x = dynamic_cast<const I::AssignExpr*>(&n)) {
        if (key == "target") return CT::Node{&x->target};
        if (key == "storedValue") return CT::Node{&x->value};
    }
    if (auto x = dynamic_cast<const I::ConditionalExpr*>(&n)) {
        if (key == "condition") return CT::Node{&x->condition};
        if (key == "thenValue") return CT::Node{&x->thenValue};
        if (key == "elseValue") return CT::Node{&x->elseValue};
    }
    if (auto x = dynamic_cast<const I::LetExpr*>(&n)) {
        if (key == "initializer") return CT::Node{&x->initializer};
        if (key == "body") return CT::Node{&x->body};
    }
    if (auto x = dynamic_cast<const I::BlockExpr*>(&n)) {
        if (key == "body") return CT::Node{&x->body};
        if (key == "result") return CT::Node{&x->result};
    }
    if (auto x = dynamic_cast<const I::TypeViewExpr*>(&n)) {
        if (key == "operand") return CT::Node{&x->operand};
    }
    if (auto x = dynamic_cast<const I::TypeValueExpr*>(&n)) {
        if (key == "representedType") return &x->represented;
    }
    if (auto x = dynamic_cast<const I::EnumConstant*>(&n)) {
        if (key == "tag") return number(x->tag);
    }
    if (auto x = dynamic_cast<const I::ExtensionExpr*>(&n)) {
        if (key == "operandCount") return number(x->operands.size());
        if (key == "operation") return text(x->operation.qualifiedName);
    }
    throw std::invalid_argument("Unavailable IR property " + key + " on " + std::string(I::nodeName(I::kindOf(n))));
}

Translation::Meta Translation::irMethod(CT::Node handle, const std::string& op, AST::CallExpr call) {
    chargeIR();
    auto args = call.arguments();
    bool parameter = op == "replacingParameterLoads";
    bool local = op == "replacingLocalLoads";
    bool indexPlace = op == "indexOf" || op == "flatIndexOf";
    if (args.size() != (op == "replacing" || parameter || local || op == "withElement" || indexPlace ? 2u : 1u))
        throw std::invalid_argument("Wrong argument count for IRNode." + op);
    auto argument = [&](size_t i) -> const I::IRNode& {
        auto value = evaluate(args.at(i));
        auto node = value ? std::get_if<CT::Node>(&*value) : nullptr;
        if (!node) throw std::invalid_argument("Expected IRNode in " + op);
        return *node->value;
    };
    auto& n = *handle.value;
    auto checkedIndex = [&](size_t size, const std::string& role) {
        auto index = dynamic_cast<const I::IntegerConstant*>(&fold(expression(args.front())));
        if (!index || index->value < 0 || uint64_t(index->value) >= size)
            throw std::invalid_argument("IR " + role + " index out of bounds");
        return static_cast<size_t>(index->value);
    };
    if (op == "fieldName" || op == "hasField") {
        auto fields = I::fieldsOf(I::kindOf(n));
        if (op == "fieldName") {
            auto name = fields[checkedIndex(fields.size(), "field")];
            return &context.create<I::StringConstant>(n.origin, builder.types.primitive(I::TypeKind::String), std::string(name));
        }
        auto key = dynamic_cast<const I::StringConstant*>(&fold(expression(args.front())));
        if (!key) throw std::invalid_argument("Expected constant IR field name");
        bool found = std::find(fields.begin(), fields.end(), key->value) != fields.end();
        return &context.create<I::BoolConstant>(n.origin, builder.types.primitive(I::TypeKind::Bool), found);
    }
    auto elements = [&](size_t i) -> CT::FrameRef {
        auto value = evaluate(args.at(i));
        auto frame = value ? std::get_if<CT::FrameRef>(&*value) : nullptr;
        if (!frame) throw std::invalid_argument("Expected an IR frame in " + op);
        return *frame;
    };
    if (op == "withElements" || op == "withElement") {
        auto aggregate = dynamic_cast<const I::AggregateExpr*>(&n);
        if (!aggregate || (!dynamic_cast<const I::ArrayExpr*>(&n) && !dynamic_cast<const I::ConstructExpr*>(&n)))
            throw std::invalid_argument("Expected an IR array or record");
        auto& original = aggregate->elements;
        auto frame = op == "withElements" ? elements(0) : nullptr;
        auto& source = frame ? frame->elements : original;
        if (source.size() != original.size()) throw std::invalid_argument("IR aggregate size mismatch");
        I::Values items;
        for (size_t i = 0; i < source.size(); ++i) {
            chargeIR();
            if (&source[i]->type != &original[i]->type) throw std::invalid_argument("IR element type mismatch");
            items.push_back(source[i]);
        }
        if (op == "withElement") {
            auto index = checkedIndex(items.size(), "element");
            auto next = dynamic_cast<const I::ValueExpr*>(&argument(1));
            if (!next || &next->type != &items[index]->type) throw std::invalid_argument("IR element type mismatch");
            items[index] = next;
        }
        if (dynamic_cast<const I::ArrayExpr*>(&n))
            return CT::Node{&context.create<I::ArrayExpr>(n.origin, aggregate->type, std::move(items))};
        return CT::Node{&context.create<I::ConstructExpr>(n.origin, aggregate->type, std::move(items))};
    }
    if (op == "materialized") {
        auto tmp = dynamic_cast<const I::MaterializeExpr*>(&n);
        auto value = dynamic_cast<const I::ValueExpr*>(&argument(0));
        if (!tmp || !value || &tmp->type != &value->type)
            throw std::invalid_argument("Invalid materialized IR value");
        return CT::Node{&context.create<I::MaterializeExpr>(n.origin, *value)};
    }
    if (op == "arrayExtent") {
        auto item = dynamic_cast<const I::IndexExpr*>(&n);
        auto array = item ? dynamic_cast<const I::ArrayType*>(&item->object.type) : nullptr;
        if (!array) throw std::invalid_argument("Expected a fixed array index");
        auto extent = array->shape[checkedIndex(array->shape.size(), op)];
        return &context.create<I::UnsignedConstant>(n.origin, builder.types.integer(64, false), extent);
    }
    if (op == "fieldOf" || indexPlace) {
        auto base = dynamic_cast<const I::PlaceExpr*>(&argument(0));
        if (auto field = dynamic_cast<const I::FieldRefExpr*>(&n); op == "fieldOf" && field && base &&
            &base->type == &field->object.type)
            return CT::Node{&context.create<I::FieldRefExpr>(n.origin, *base, field->field)};
        auto item = dynamic_cast<const I::IndexExpr*>(&n);
        auto array = base ? dynamic_cast<const I::ArrayType*>(&base->type) : nullptr;
        if (!indexPlace || !item || !array || &base->type != &item->object.type)
            throw std::invalid_argument("Invalid IR aggregate place");
        if (op == "flatIndexOf") {
            auto offset = dynamic_cast<const I::IntegerConstant*>(&argument(1));
            if (!offset || &offset->type != &builder.types.integer(32) || uint64_t(offset->value) >= array->length)
                throw std::invalid_argument("Invalid flat IR array index");
            return CT::Node{&context.create<I::IndexExpr>(n.origin, item->type, *base, *offset)};
        }
        // Older compiler.ir packages pass a frame of unresolved coordinates.
        auto frame = elements(1);
        auto& indices = frame->elements;
        auto flat = arrayOffset(array, array->length, indices.size(), [&](size_t i) -> uint64_t {
            chargeIR();
            if (auto x = dynamic_cast<const I::IntegerConstant*>(indices[i])) return x->value;
            if (auto x = dynamic_cast<const I::UnsignedConstant*>(indices[i])) return x->value;
            throw std::invalid_argument("Expected an integer IR index");
        });
        if (flat > INT32_MAX) throw std::invalid_argument("IR index exceeds Int32");
        auto& offset = builder.integer(builder.types.integer(32), flat);
        return CT::Node{&context.create<I::IndexExpr>(n.origin, item->type, *base, offset)};
    }
    if (op == "argument") {
        auto view = callView(n);
        if (!view) throw std::invalid_argument("Expected an IR call");
        return CT::Node{view->arguments[checkedIndex(view->arguments.size(), op)]};
    }
    if (op == "caseBody" || op == "casePattern" || op == "isDefaultCase") {
        auto arm = [&](const auto& cases) -> Meta {
            auto& item = cases[checkedIndex(cases.size(), "case")];
            if (op == "caseBody") return CT::Node{&item.body};
            if (op == "isDefaultCase")
                return &context.create<I::BoolConstant>(n.origin, builder.types.primitive(I::TypeKind::Bool), !item.pattern);
            if (!item.pattern) throw std::invalid_argument("Default IR case has no pattern");
            return CT::Node{item.pattern};
        };
        if (auto x = dynamic_cast<const I::SwitchStmt*>(&n)) return arm(x->cases);
        if (auto x = dynamic_cast<const I::MatchExpr*>(&n)) return arm(x->cases);
    }
    if (auto x = dynamic_cast<const I::BlockStmt*>(&n); x && op == "statement")
        return CT::Node{x->statements[checkedIndex(x->statements.size(), op)]};
    if (auto x = dynamic_cast<const I::BlockStmt*>(&n); x && op == "cleanup")
        return CT::Node{x->onFallthrough[checkedIndex(x->onFallthrough.size(), op)]};
    if (auto x = dynamic_cast<const I::JumpStmt*>(&n); x && op == "cleanup")
        return CT::Node{x->onExit[checkedIndex(x->onExit.size(), op)]};
    if (auto x = dynamic_cast<const I::ReturnStmt*>(&n); x && op == "cleanup")
        return CT::Node{x->onExit[checkedIndex(x->onExit.size(), op)]};
    if (auto x = dynamic_cast<const I::IndexExpr*>(&n); x && op == "index")
        return CT::Node{x->indices[checkedIndex(x->indices.size(), op)]};
    if (auto x = dynamic_cast<const I::AllocateExpr*>(&n); x && op == "dimension")
        return CT::Node{x->dimensions[checkedIndex(x->dimensions.size(), op)]};
    if (auto x = dynamic_cast<const I::DirectCallExpr*>(&n); x && op == "typeArgument")
        return x->typeArguments[checkedIndex(x->typeArguments.size(), op)];
    if (auto x = dynamic_cast<const I::AggregateExpr*>(&n); x && op == "element")
        return CT::Node{x->elements[checkedIndex(x->elements.size(), op)]};
    if (auto x = dynamic_cast<const I::ExtensionExpr*>(&n); x && op == "operand")
        return CT::Node{x->operands[checkedIndex(x->operands.size(), op)]};
    if (op == "sameBinding") {
        auto a = binding(n);
        auto b = binding(argument(0));
        return &context.create<I::BoolConstant>(n.origin, builder.types.primitive(I::TypeKind::Bool), a && a == b);
    }
    if (op != "parameterId" && op != "parameterRef" && op != "parameterType" && op != "parameterName" && op != "replacing" && !parameter && !local)
        throw std::invalid_argument("Unavailable IR method " + op + " on " + std::string(I::nodeName(I::kindOf(n))));
    auto fn = dynamic_cast<const I::FunctionDecl*>(&n);
    if (!fn) throw std::invalid_argument("Expected an IR function declaration");
    auto parameterAt = [&] { return fn->parameters[checkedIndex(fn->parameters.size(), "parameter")]; };
    if (op == "parameterRef")
        return CT::Node{&context.create<I::ParameterRefExpr>(n.origin, *parameterAt())};
    if (op == "replacing" || parameter || local) {
        const I::IRNode* old = parameter ? nullptr : &argument(0);
        const I::VariableSymbol* variable = nullptr;
        if (parameter) variable = parameterAt();
        else if (local) {
            auto decl = dynamic_cast<const I::VariableDeclStmt*>(old);
            if (!decl) throw std::invalid_argument("Expected an IR local declaration");
            variable = &decl->variable;
        } else if (!dynamic_cast<const I::Expr*>(old))
            throw std::invalid_argument("IR replacement requires an expression");
        auto& next = argument(1);
        if (variable) {
            auto value = dynamic_cast<const I::ConstantExpr*>(&next);
            if (!value || &value->type != &variable->type)
                throw std::invalid_argument("Expected a constant matching the IR variable type");
        }
        // Unused bindings are valid. Check declaration membership independently of reads.
        bool found = parameter;
        auto& result = I::rewriteWithOriginal(context, n, [&](auto& original, auto& rebuilt) -> const I::IRNode& {
            chargeIR();
            if (&original == old) {
                found = true;
                if (!variable) return next;
            }
            if (variable)
                if (auto load = dynamic_cast<const I::LoadExpr*>(&original); load && binding(load->place) == variable)
                    return next;
            return rebuilt;
        });
        if (!found) throw std::invalid_argument(local ? "IR local does not belong to this function" :
                                                       "IR expression does not belong to this function");
        return CT::Node{&result};
    }
    auto p = parameterAt();
    if (op == "parameterId") {
        if (p->id > INT32_MAX) throw std::invalid_argument("IR parameter ID exceeds Int32");
        return &builder.integer(builder.types.integer(32), p->id);
    }
    if (op == "parameterType") return &p->type;
    return &context.create<I::StringConstant>(n.origin, builder.types.primitive(I::TypeKind::String), p->name);
}
}

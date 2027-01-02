#include "TypeDomain.h"
#include "IRTranslate.h"
#include "IR/Reflection.h"
#include "IR/Schema.h"
#include <set>
#include <algorithm>
#include "SyntaxEditor.h"
#include "AST/Rewrite.h"
#include "AST/TypeSyntax.h"
#include "AST/ValueBindings.h"
#include "AST/Print.h"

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
        if (metaCall(base)) return evaluate(base);
        return reflect(base);
    };
    // Named child properties and indexed methods must retain the inspected
    // module's resolver, just like structural indexing through irChild.
    auto irResult = [](const CT::Node& parent, Meta result) {
        if (auto child = std::get_if<CT::Node>(&result)) child->resolve = parent.resolve;
        return result;
    };
    auto indexOf = [&](A::Expr arg) -> size_t {
        auto value = dynamic_cast<const I::IntegerConstant*>(&fold(expression(arg)));
        if (!value || value->value < 0 || value->value > INT32_MAX)
            throw std::invalid_argument("Expected non-negative constant syntax index");
        return static_cast<size_t>(value->value);
    };
    auto child = [](const SyntaxValue& tree, A::NodeRef node) -> Meta {
        // Hide only the private binding used to preserve a replacement's scope.
        if (tree.environment && node->schema().kind == A::SpliceExpr::kindName()) {
            auto hole = A::SpliceExpr(node).expression();
            if (hole.is<A::Identifier>()) {
                auto name = hole.as<A::Identifier>().name();
                if (name.starts_with("$syntax"))
                    if (auto binding = tree.environment->constant(name)) return *binding;
            }
        }
        return SyntaxValue{A::Syntax(node), tree.environment, nullptr, {}, {}, tree.generation};
    };
    if (expr.is<A::IndexExpr>()) {
        auto index = expr.as<A::IndexExpr>();
        auto base = object(index.object());
        if (!base) return {};
        if (auto node = std::get_if<CT::Node>(&*base)) {
            auto indices = index.indices();
            if (indices.size() != 1) throw std::invalid_argument("Expected one IR child index");
            return irChild(*node, indexOf(indices.front()));
        }
        if (auto syntax = std::get_if<SyntaxValue>(&*base)) {
            auto indices = index.indices();
            if (indices.size() != 1) throw std::invalid_argument("Expected one constant syntax index");
            auto n = indexOf(indices.front());
            auto node = syntax->fragment.node();
            for (const auto& field : node->schema().fields) {
                if (field.type != A::Type::Child) continue;
                auto& slot = node->get(field.name);
                if (n < slot.size()) return child(*syntax, slot[n].asChild());
                n -= slot.size();
            }
            throw std::invalid_argument("Syntax child index out of bounds");
        }
        if (auto pack = std::get_if<Pack>(&*base)) {
            if ((*pack)->runtimeType) return {};
            auto indices = index.indices();
            if ((*pack)->record || indices.size() != 1) throw std::invalid_argument("Expected one array index");
            auto n = indexOf(indices.front());
            if (n >= (*pack)->items.size()) throw std::invalid_argument("Compile-time array index out of bounds");
            return (*pack)->items[n];
        }
        if (!std::holds_alternative<Fields>(*base)) return {};
        auto indices = index.indices();
        if (indices.size() != 1) throw std::invalid_argument("Expected one field index");
        auto n = indexOf(indices.front());
        return std::get<Fields>(*base).at(n);
    }
    if (expr.is<A::MemberExpr>()) {
        auto member = expr.as<A::MemberExpr>();
        auto base = object(member.object());
        if (!base) return {};
        auto key = member.member().name();
        if (auto node = std::get_if<CT::Node>(&*base)) return irResult(*node, irProperty(*node, key));
        if (auto pack = std::get_if<Pack>(&*base)) {
            if ((*pack)->runtimeType) return {};
            if (!(*pack)->record && key == "length") return number((*pack)->items.size());
            auto it = (*pack)->fields.find(key);
            if (it == (*pack)->fields.end()) throw std::invalid_argument("Unknown compile-time field: " + key);
            return (*pack)->items[it->second];
        }
        if (auto syntax = std::get_if<SyntaxValue>(&*base)) {
            if (key == "kind") return text(syntax->fragment.kind());
            if (key == "parentKind") return text(syntax->parentKind);
            if (key == "parentField") return text(syntax->parentField);
            if (key == "line") return number(syntax->fragment.node()->source.line);
            if (key == "column") return number(syntax->fragment.node()->source.column);
            auto node = syntax->fragment.node();
            if (key == "fieldCount") return number(node->schema().fields.size());
            if (key == "childCount") {
                size_t count = 0;
                for (auto& field : node->schema().fields)
                    if (field.type == A::Type::Child) count += node->get(field.name).size();
                return number(count);
            }
            throw std::invalid_argument("Unknown syntax property: " + key);
        }
        if (auto fields = std::get_if<Fields>(&*base)) {
            if (key == "length") return number(fields->size());
            throw std::invalid_argument("Unknown field list property: " + key);
        }
        auto field = std::get_if<Field>(&*base);
        if (!field) return {};
        if (key == "name") return text(field->name);
        if (key == "type") return field->type;
        if (key == "writable") return boolean(field->writable);
        if (key == "offset") {
            if (!field->record) throw std::invalid_argument("Field offset requires a record layout");
            return number(I::nativeLayout(*field->record).offsets.at(field->index));
        }
        throw std::invalid_argument("Unknown field property: " + key);
    }
    auto call = expr.as<A::CallExpr>();
    if (call.callee().is<A::MemberExpr>()) {
        auto member = call.callee().as<A::MemberExpr>();
        auto op = member.member().name();
        static const std::set<std::string> methods{
            "fieldName", "fieldSize", "fieldType", "fieldCard", "fieldTarget", "fieldMatch", "hasField", "text", "integer",
            "child", "children", "withChild", "appendChild", "withoutChild", "instantiate", "rewrite",
            "symbolCount", "symbol", "sameTree", "sortedByName"
        };
        if (op == "nodeCountIR" || op == "nodeAtIR" || op == "putNodeIR") {
            auto base = object(member.object());
            auto frame = base ? std::get_if<CT::FrameRef>(&*base) : nullptr;
            if (!frame) return {};
            chargeIR();
            auto args = call.arguments();
            if (args.size() != (op == "nodeCountIR" ? 0u : op == "nodeAtIR" ? 1u : 2u))
                throw std::invalid_argument("Wrong argument count for IRFrame." + op);
            auto& nodes = (*frame)->nodes;
            if (args.empty()) return number(nodes.size());
            auto index = indexOf(args.front());
            if (op == "nodeAtIR") {
                if (index >= nodes.size()) throw std::invalid_argument("IR frame index out of bounds");
                return nodes[index];
            }
            auto value = evaluate(args[1]);
            auto node = value ? std::get_if<CT::Node>(&*value) : nullptr;
            if (!node) throw std::invalid_argument("Expected IRNode in " + op);
            if (index > nodes.size()) throw std::invalid_argument("IR frame index out of bounds");
            if (index == nodes.size()) nodes.push_back(*node);
            else nodes[index] = *node;
            return *node;
        }
        if (op == "readIR" || op == "writeIR" || op == "bindIR" || op == "declareIR" ||
            op == "appendIR" || op == "peekIR" || op == "initPartIR" || op == "resetPartsIR") {
            auto base = object(member.object());
            auto frame = base ? std::get_if<CT::FrameRef>(&*base) : nullptr;
            if (!frame) return {};
            chargeIR();
            auto args = call.arguments();
            bool unary = op == "readIR" || op == "peekIR" || op == "declareIR" || op == "appendIR" || op == "resetPartsIR";
            if (args.size() != (unary ? 1u : 2u))
                throw std::invalid_argument("Wrong argument count for IRFrame." + op);
            auto nodeAt = [&](size_t i) {
                auto value = evaluate(args.at(i));
                auto node = value ? std::get_if<CT::Node>(&*value) : nullptr;
                if (!node) throw std::invalid_argument("Expected IRNode in " + op);
                return node->value;
            };
            auto valueAt = [&](size_t i) {
                auto value = dynamic_cast<const I::ValueExpr*>(nodeAt(i));
                if (!dynamic_cast<const I::ConstantExpr*>(value) &&
                    !dynamic_cast<const I::ArrayExpr*>(value) && !dynamic_cast<const I::ConstructExpr*>(value))
                    throw std::invalid_argument("Expected a scalar or aggregate IR value");
                return value;
            };
            if (op == "appendIR") {
                auto value = valueAt(0);
                (*frame)->elements.push_back(value);
                return CT::Node{value};
            }
            if (op == "resetPartsIR") {
                auto decl = dynamic_cast<const I::VariableDeclStmt*>(nodeAt(0));
                if (!decl || decl->initializer)
                    throw std::invalid_argument("Expected an uninitialized IR declaration");
                (*frame)->partial[&decl->variable].clear();
                return CT::Node{decl};
            }
            auto& slots = (*frame)->slots;
            if (op == "peekIR" || op == "initPartIR") {
                auto place = dynamic_cast<const I::PlaceExpr*>(nodeAt(0));
                if (!place) throw std::invalid_argument("Expected an IR place");
                auto value = op == "initPartIR" ? valueAt(1) : nullptr;
                // Computed indices have already been evaluated and flattened by resolveIRPlace.
                CT::IRFrame::Path path;
                auto root = place;
                const I::PlaceExpr* parent = nullptr;
                uint64_t count = 0;
                while (true) {
                    chargeIR();
                    uint64_t extent;
                    if (auto item = dynamic_cast<const I::IndexExpr*>(root)) {
                        auto array = dynamic_cast<const I::ArrayType*>(&item->object.type);
                        auto index = item->indices.size() == 1 ?
                            dynamic_cast<const I::IntegerConstant*>(item->indices.front()) : nullptr;
                        if (!array || !index || uint64_t(index->value) >= array->length)
                            throw std::invalid_argument("Expected a resolved fixed array index");
                        extent = array->length;
                        path.push_back(index->value);
                        root = &item->object;
                    } else if (auto field = dynamic_cast<const I::FieldRefExpr*>(root)) {
                        auto type = dynamic_cast<const I::StructType*>(&field->object.type);
                        if (!type) throw std::invalid_argument("Expected an IR record");
                        auto index = irProperty(CT::Node{field}, "fieldIndex");
                        path.push_back(dynamic_cast<const I::IntegerConstant&>(
                            *std::get<const I::ValueExpr*>(index)).value);
                        extent = context.definition(type->symbol).fields.size();
                        root = &field->object;
                    } else break;
                    if (!parent) {
                        parent = root;
                        count = extent;
                    }
                }
                auto local = dynamic_cast<const I::LocalRefExpr*>(root);
                if (!local || (!slots.contains(&local->variable) && !(*frame)->partial.contains(&local->variable)))
                    throw std::invalid_argument("Expected a declared IR local");
                auto key = &local->variable;
                auto legacy = slots.find(key);
                if (!parent) {
                    if (op != "peekIR" || legacy == slots.end()) throw std::invalid_argument("Expected an aggregate element");
                    if (auto value = legacy->second) return CT::Node{value};
                    return CT::Node{place};
                }
                if (legacy != slots.end() && legacy->second)
                    throw std::invalid_argument("Expected a partially initialized local");
                auto index = path.front();
                std::reverse(path.begin(), path.end());
                path.pop_back();
                if (op == "peekIR") {
                    auto entry = (*frame)->partial.find(key);
                    if (entry == (*frame)->partial.end()) return CT::Node{place};
                    const auto& groups = entry->second;
                    auto group = groups.find(path);
                    if (group != groups.end()) {
                        auto part = group->second.find(index);
                        if (part != group->second.end()) return CT::Node{part->second};
                    }
                    return CT::Node{place};
                }
                if (!place->writable || &value->type != &place->type)
                    throw std::invalid_argument("Invalid IR element initialization");
                auto& groups = (*frame)->partial[key];
                auto& parts = groups[path];
                parts[index] = value;
                if (parts.size() != count) return CT::Node{parent};
                // Publish a fully populated node only. The caller propagates it one level up.
                I::Values items;
                for (auto& [offset, element] : parts) {
                    chargeIR();
                    items.push_back(element);
                }
                groups.erase(path);
                if (parent->type.kind == I::TypeKind::Array)
                    return CT::Node{&context.create<I::ArrayExpr>(origin, parent->type, std::move(items))};
                return CT::Node{&context.create<I::ConstructExpr>(origin, parent->type, std::move(items))};
            }
            const I::VariableSymbol* key = nullptr;
            if (op == "bindIR") {
                auto index = indexOf(args.front());
                auto fn = (*frame)->function;
                if (!fn || index >= fn->parameters.size())
                    throw std::invalid_argument("IR parameter index out of bounds");
                key = fn->parameters[index];
            } else {
                auto node = nodeAt(0);
                if (op == "declareIR") {
                    auto decl = dynamic_cast<const I::VariableDeclStmt*>(node);
                    if (!decl || decl->initializer)
                        throw std::invalid_argument("Expected an uninitialized IR declaration");
                    // Re-entering a loop body starts a fresh lifetime for this slot.
                    (*frame)->partial.erase(&decl->variable);
                    slots[&decl->variable] = nullptr;
                    return CT::Node{decl};
                }
                if (auto decl = dynamic_cast<const I::VariableDeclStmt*>(node))
                    key = &decl->variable;
                if (auto ref = dynamic_cast<const I::LocalRefExpr*>(node)) {
                    key = &ref->variable;
                    if (op == "writeIR" && (!key->writable || !slots.contains(key)))
                        throw std::invalid_argument("Invalid IR local assignment");
                }
                if (auto ref = dynamic_cast<const I::ParameterRefExpr*>(node); ref && op == "readIR")
                    key = &ref->variable;
                if (!key) throw std::invalid_argument("Expected a local or parameter in IRFrame." + op);
            }
            if (op == "readIR") {
                auto it = slots.find(key);
                if (it == slots.end()) throw std::invalid_argument("Unbound IR variable: " + key->name);
                if (!it->second) throw std::invalid_argument("Uninitialized IR variable: " + key->name);
                return CT::Node{it->second};
            }
            auto value = valueAt(1);
            // The Elite evaluator selects supported scalar families. Slots enforce exact IR types.
            if (!value || &value->type != &key->type)
                throw std::invalid_argument("Expected a value matching the IR variable type");
            (*frame)->partial.erase(key);
            slots[key] = value;
            return CT::Node{value};
        }
        static const std::set<std::string> irMethods{
            "materialized", "withElements", "withElement", "fieldOf", "indexOf", "flatIndexOf", "arrayExtent",
            "replacingParameterLoads", "replacingLocalLoads", "argument", "sameBinding", "replacing", "parameterName", "parameterType", "parameterId", "parameterRef",
            "fieldName", "hasField",
            "caseBody", "casePattern", "isDefaultCase", "statement", "cleanup",
            "index", "dimension", "typeArgument", "element", "operand"
        };
        std::optional<Meta> receiver;
        if (irMethods.contains(op)) {
            receiver = object(member.object());
            if (receiver)
                if (auto node = std::get_if<CT::Node>(&*receiver)) return irResult(*node, irMethod(*node, op, call));
            // Syntax and IR nodes share fieldName and hasField. Keep going when
            // the receiver is syntax so the method is not treated as a property.
            if (!methods.contains(op)) return {};
        }
        if (op == "append") {
            auto base = object(member.object());
            if (base)
                if (auto fields = std::get_if<Fields>(&*base)) return appendField(*fields, call);
            return {};
        }
        if (!methods.contains(op) && !(embeddedSyntax() && (op == "renameNames" || op == "asType" || op == "bindValues"))) return {};
        auto base = receiver ? receiver : object(member.object());
        if (!base) return {};
        auto tree = std::get_if<SyntaxValue>(&*base);
        if (!tree) return {};
        auto node = tree->fragment.node();
        const auto& schema = node->schema();
        auto args = call.arguments();
        if (op == "sameTree") {
            if (args.size() != 1) throw std::invalid_argument("Expected Syntax.sameTree(other)");
            auto value = evaluate(args.front());
            auto other = value ? std::get_if<SyntaxValue>(&*value) : nullptr;
            if (!other || tree->literal || other->literal)
                throw std::invalid_argument("Expected two syntax trees");
            // The canonical AST representation omits source locations and bindings.
            return boolean(A::print(*node) == A::print(*other->fragment.node()));
        }
        if (op == "symbolCount" || op == "symbol") {
            if (args.size() != 2 && !(op == "symbol" && args.size() == 3))
                throw std::invalid_argument("Expected Syntax." + op + "(kind, name" +
                                            (op == "symbol" ? "[, index])" : ")"));
            auto stringArg = [&](size_t i) {
                auto value = dynamic_cast<const I::StringConstant*>(&fold(expression(args[i])));
                if (!value) throw std::invalid_argument("Expected constant symbol kind and name");
                return value->value;
            };
            auto kind = stringArg(0), name = stringArg(1);
            const auto& target = SyntaxEditor::registry().lookup(kind);
            auto key = std::ranges::find(target.fields, "name", &A::Field::name);
            if (key == target.fields.end() || key->type != A::Type::Child ||
                key->target != A::Identifier::kindName() || key->count != A::Count::One)
                throw std::invalid_argument("Expected a named syntax kind: " + kind);

            // Query only direct children. Never recurse into nested scopes or
            // consult later semantic tables while collecting declarations.
            size_t count = 0, index = args.size() == 3 ? indexOf(args[2]) : 0;
            A::NodeRef found;
            for (const auto& field : schema.fields) {
                if (field.type != A::Type::Child) continue;
                for (const auto& value : node->get(field.name)) {
                    auto item = value.asChild();
                    if (item->schema().kind != kind ||
                        A::Identifier(item->one("name").asChild()).name() != name) continue;
                    if (count++ == index) found = item;
                }
            }
            if (op == "symbolCount") return number(count);
            if (!count) throw std::invalid_argument("Unknown syntax symbol: " + kind + " " + name);
            if (!found) throw std::invalid_argument("Syntax symbol index out of bounds: " + name);
            if (args.size() == 2 && count != 1)
                throw std::invalid_argument("Ambiguous syntax symbol: " + kind + " " + name);
            return child(*tree, found);
        }
        auto insertChild = [&](SyntaxValue& result, const SyntaxValue& other, const A::Field& field) {
            SyntaxEditor edit;
            if ((embeddedSyntax() || other.environment == result.environment) && !other.literal)
                return edit.adopt(other.fragment.node());
            // Preserve lexical bindings without mutating earlier snapshots.
            const auto& groups = other.fragment.node()->schema().categories;
            if (field.target != "Elite.Expr" || std::ranges::find(groups, "Elite.Expr") == groups.end())
                throw std::invalid_argument("Cross-scope syntax replacement requires an expression field");
            result.environment = result.environment->quote(result.fragment).environment;
            auto& symbols = result.environment->symbols;
            auto id = "$syntax" + std::to_string(symbols.size());
            while (symbols.contains(id)) id += "$";
            symbols.emplace(id, Meta{other});
            auto& r = edit.registry();
            return A::SpliceExpr(r, A::Identifier(r, id)).node();
        };
        if (op == "bindValues") {
            if (args.size() != 2) throw std::invalid_argument("Expected names and arguments");
            auto sequence = [&](A::Expr e) {
                auto value = evaluate(e);
                if (!value || !std::holds_alternative<SyntaxValue>(*value))
                    throw std::invalid_argument("Expected syntax sequence");
                return std::get<SyntaxValue>(*value).fragment.as<A::Sequence>().items();
            };
            auto names = sequence(args[0]), values = sequence(args[1]);
            if (names.size() != values.size()) throw std::invalid_argument("Mismatched syntax bindings");
            A::ValueBindings bindings;
            for (size_t i = 0; i < values.size(); ++i) {
                auto name = names[i].as<A::Identifier>().name();
                if (values[i].is<A::ValueArgument>())
                    bindings.emplace(name, values[i].as<A::ValueArgument>().expression());
                else
                    bindings.emplace(name, A::TypeLiteral(SyntaxEditor::registry(), A::TypeExpr(values[i].node())));
            }
            auto result = *tree;
            result.fragment = A::Syntax(A::bindValues(SyntaxEditor::registry(), tree->fragment, std::move(bindings)));
            return result;
        }
        if (op == "asType") {
            if (!args.empty()) throw std::invalid_argument("Expected Syntax.asType()");
            auto result = *tree;
            result.fragment = A::typeSyntax(SyntaxEditor::registry(), tree->fragment.as<A::Expr>());
            return result;
        }
        // Bundled generators can introduce internal spellings. Match each
        // original name once, including names on type applications and labels.
        if (op == "renameNames") {
            if (args.size() < 4 || (args.size() - 1) % 3)
                throw std::invalid_argument("Expected protected types and name rewrite triples");
            auto list = evaluate(args[0]);
            auto syntax = list ? std::get_if<SyntaxValue>(&*list) : nullptr;
            if (!syntax || !syntax->fragment.is<A::Sequence>())
                throw std::invalid_argument("Expected a sequence of type parameter names");
            std::set<std::string> protectedTypes;
            for (auto id : syntax->fragment.as<A::Sequence>().items())
                protectedTypes.insert(id.as<A::Identifier>().name());
            struct Rule { std::string mode, pattern, replacement; };
            std::vector<Rule> rules;
            auto stringArg = [&](size_t i) {
                auto value = dynamic_cast<const I::StringConstant*>(&fold(expression(args[i])));
                if (!value) throw std::invalid_argument("Expected constant name rewrite string");
                return value->value;
            };
            for (size_t i = 1; i < args.size(); i += 3) {
                Rule rule{stringArg(i), stringArg(i + 1), stringArg(i + 2)};
                if (rule.pattern.empty() || (rule.mode != "prefix" && rule.mode != "suffix" && rule.mode != "infix"))
                    throw std::invalid_argument("Invalid name rewrite pattern");
                rules.push_back(std::move(rule));
            }
            A::Rewrite walk{SyntaxEditor::registry()};
            walk.after = [&](A::Syntax current, A::Rewrite::Edge) {
                auto n = current.node();
                if (!current.is<A::Identifier>() && !current.is<A::NamedType>() &&
                    !current.is<A::ApplyType>() && !current.is<A::NamedArg>()) return n;
                auto name = n->one("name").asText();
                if (current.is<A::NamedType>() && protectedTypes.contains(name)) return n;
                for (const auto& [mode, pattern, replacement] : rules) {
                    auto pos = mode == "suffix" ? name.rfind(pattern) : name.find(pattern);
                    if (pos == std::string::npos || (mode == "prefix" && pos != 0) ||
                        (mode == "suffix" && pos + pattern.size() != name.size())) continue;
                    name.replace(pos, pattern.size(), replacement);
                    return walk.registry.replace(*n, "name", {A::Value(name)});
                }
                return n;
            };
            auto result = *tree;
            result.fragment = A::Syntax(walk.visit(node));
            return result;
        }
        if (op == "rewrite") {
            if (args.size() < 2 || !args[1].is<A::Identifier>())
                throw std::invalid_argument("Expected Syntax.rewrite(kind, rule)");
            if (!tree->environment || tree->literal) throw std::invalid_argument("Cannot edit a lifted literal");
            auto kind = dynamic_cast<const I::StringConstant*>(&fold(expression(args[0])));
            SyntaxEditor edit;
            if (!kind || !edit.registry().contains(kind->value))
                throw std::invalid_argument("Expected a registered syntax kind");
            auto rule = args[1].as<A::Identifier>().name();
            checkRewriteRule(rule, args.size() - 1);
            std::vector<Meta> parameters{*tree};
            for (size_t i = 2; i < args.size(); ++i) {
                auto arg = evaluate(args[i]);
                if (!arg || !std::holds_alternative<SyntaxValue>(*arg))
                    throw std::invalid_argument("Expected Syntax rewrite context");
                parameters.push_back(*arg);
            }
            auto result = *tree;
            A::Rewrite walk{edit.registry()};
            // Splices are lexical boundaries. Never expose private binding IDs.
            walk.descend = [](A::Syntax n) { return !n.is<A::SpliceExpr>(); };
            walk.after = [&](A::Syntax n, A::Rewrite::Edge edge) {
                if (n.kind() != kind->value || n.is<A::SpliceExpr>()) return n.node();
                parameters.front() = SyntaxValue{n, result.environment, nullptr,
                    edge.parent ? edge.parent->kind : "", edge.field ? edge.field->name : "", result.generation};
                auto next = std::get<SyntaxValue>(invokeGenerator(run, rule, parameters, args[1].node()->source));
                if (!edge.field) {
                    result = next;
                    return next.fragment.node();
                }
                return insertChild(result, next, *edge.field);
            };
            result.fragment = A::Syntax(walk.visit(edit.adopt(node)));
            return result;
        }
        if (op == "instantiate") {
            if (args.empty() || args.size() % 2)
                throw std::invalid_argument("instantiate expects placeholder and Syntax pairs");
            std::map<std::string, A::Syntax> bindings;
            std::set<std::string> unused;
            for (size_t i = 0; i < args.size(); i += 2) {
                auto key = dynamic_cast<const I::StringConstant*>(&fold(expression(args[i])));
                auto arg = evaluate(args[i + 1]);
                auto value = arg ? std::get_if<SyntaxValue>(&*arg) : nullptr;
                if (!key || !value || value->literal)
                    throw std::invalid_argument("Expected placeholder name and identifier or type syntax");
                auto fragment = value->fragment;
                if (!fragment.is<A::Identifier>()) A::TypeExpr{fragment.node()};
                if (!bindings.emplace(key->value, fragment).second)
                    throw std::invalid_argument("Duplicate syntax placeholder: " + key->value);
                unused.insert(key->value);
            }
            // Substitute simultaneously. Never rewrite a supplied argument or a string literal.
            SyntaxEditor edit, arguments;
            edit.rewrite = [&](A::Syntax current) -> A::NodeRef {
                if (!current.is<A::Identifier>() && !current.is<A::NamedType>() && !current.is<A::NamedArg>()) return {};
                auto& name = current.node()->one("name").asText();
                auto it = bindings.find(name);
                if (it == bindings.end()) return {};
                unused.erase(name);
                auto value = it->second;
                if (!current.is<A::NamedType>() && !value.is<A::Identifier>())
                    throw std::invalid_argument("Expected identifier for syntax placeholder: " + name);
                if (current.is<A::NamedType>() && value.is<A::Identifier>())
                    return A::NamedType(edit.registry(), value.as<A::Identifier>().name()).node();
                if (current.is<A::NamedArg>())
                    return A::NamedArg(edit.registry(), value.as<A::Identifier>().name(),
                        A::Expr(edit.adopt(current.as<A::NamedArg>().value().node()))).node();
                return arguments.adopt(value.node());
            };
            auto result = edit.adopt(node);
            if (!unused.empty()) throw std::invalid_argument("Unused syntax placeholder: " + *unused.begin());
            return SyntaxValue{A::Syntax(result), tree->environment, nullptr, {}, {}, tree->generation};
        }
        bool write = op == "withChild" || op == "appendChild";
        bool indexed = op == "child" || op == "withChild" || op == "withoutChild";
        size_t required = write ? 2 : 1;
        if (args.size() < required || args.size() > required + indexed)
            throw std::invalid_argument("Wrong argument count for Syntax." + op);
        if (op == "fieldName") {
            auto index = indexOf(args[0]);
            if (index >= schema.fields.size()) throw std::invalid_argument("Syntax field index out of bounds");
            return text(schema.fields[index].name);
        }
        auto key = dynamic_cast<const I::StringConstant*>(&fold(expression(args[0])));
        if (!key) throw std::invalid_argument("Expected constant syntax field name");
        auto& name = key->value;
        auto field = std::ranges::find(schema.fields, name, &A::Field::name);
        if (op == "hasField") return boolean(field != schema.fields.end());
        if (field == schema.fields.end()) throw std::invalid_argument(schema.kind + ": unknown field " + name);
        auto& slot = node->get(name);
        if (op == "fieldSize") return number(slot.size());
        if (op == "fieldType") {
            switch (field->type) {
            case A::Type::Child: return text("child");
            case A::Type::Text: return text("text");
            case A::Type::Integer: return text("integer");
            case A::Type::Reference: return text("reference");
            }
        }
        if (op == "fieldCard") {
            switch (field->count) {
            case A::Count::One: return text("one");
            case A::Count::Optional: return text("optional");
            case A::Count::Many: return text("many");
            case A::Count::OneOrMore: return text("oneOrMore");
            }
        }
        if (op == "fieldTarget") return text(field->target);
        if (op == "fieldMatch")
            return text(field->match == A::Match::ExactKind ? "exactKind" : "category");
        if (op == "text" && field->type == A::Type::Text && slot.size() == 1)
            return text(slot.front().asText());
        if (op == "integer" && field->type == A::Type::Integer && slot.size() == 1)
            return &context.create<I::IntegerConstant>(origin, builder.types.integer(64), slot.front().asInteger());
        if (field->type != A::Type::Child || op == "text" || op == "integer")
            throw std::invalid_argument("Incompatible syntax field: " + name);
        if (op == "children") {
            SyntaxEditor edit;
            std::vector<A::Syntax> items;
            for (const auto& item : slot) items.emplace_back(edit.adopt(item.asChild()));
            return SyntaxValue{A::Sequence(edit.registry(), items), tree->environment, nullptr, {}, {}, tree->generation};
        }
        size_t index = args.size() > required ? indexOf(args.back()) : 0;
        if (op != "appendChild" && op != "sortedByName" && index >= slot.size())
            throw std::invalid_argument("Syntax child index out of bounds: " + name);
        if (op == "child") return child(*tree, slot[index].asChild());
        if (!tree->environment || tree->literal) throw std::invalid_argument("Cannot edit a lifted literal");

        SyntaxEditor edit;
        auto& registry = edit.registry();
        auto original = edit.adopt(node);
        auto values = original->get(name);
        auto result = *tree;
        if (op == "sortedByName") {
            if (field->count != A::Count::Many && field->count != A::Count::OneOrMore)
                throw std::invalid_argument("Expected a list of named syntax nodes");
            auto spelling = [](const A::Value& item) {
                return A::Identifier(item.asChild()->one("name").asChild()).name();
            };
            for (const auto& item : values) spelling(item);
            std::ranges::stable_sort(values, {}, spelling);
        } else if (op == "withoutChild") {
            values.erase(values.begin() + index);
        } else {
            auto value = evaluate(args[1]);
            auto other = value ? std::get_if<SyntaxValue>(&*value) : nullptr;
            if (!other) throw std::invalid_argument("Expected Syntax replacement");
            auto replacement = insertChild(result, *other, *field);
            if (op == "appendChild") values.emplace_back(replacement);
            else values[index] = A::Value(replacement);
        }
        result.fragment = A::Syntax(registry.replace(*original, name, std::move(values)));
        return result;
    }
    if (!call.callee().is<A::Identifier>()) return {};
    auto name = call.callee().as<A::Identifier>().name();
    static const std::set<std::string> catalogs{
        "syntaxKindCount", "syntaxKind", "syntaxHasKind", "syntaxFieldCount", "syntaxFieldName",
        "syntaxFieldType", "syntaxFieldCard", "syntaxFieldTarget", "syntaxFieldMatch",
        "irKindCount", "irKind", "irHasKind", "irFieldCount", "irFieldName"
    };
    if (catalogs.contains(name) && !shadowsBuiltin(name)) {
        auto args = call.arguments();
        auto stringArg = [&](size_t i) {
            auto value = dynamic_cast<const I::StringConstant*>(&fold(expression(args.at(i))));
            if (!value) throw std::invalid_argument(name + " expects a constant String");
            return value->value;
        };
        auto indexArg = [&](size_t i) {
            auto value = dynamic_cast<const I::IntegerConstant*>(&fold(expression(args.at(i))));
            if (!value || value->value < 0)
                throw std::invalid_argument(name + " expects a non-negative constant index");
            return static_cast<size_t>(value->value);
        };
        auto cardName = [](A::Count count) {
            switch (count) {
            case A::Count::One: return "one";
            case A::Count::Optional: return "optional";
            case A::Count::Many: return "many";
            case A::Count::OneOrMore: return "oneOrMore";
            }
            return "one";
        };
        auto typeName = [](A::Type type) {
            switch (type) {
            case A::Type::Child: return "child";
            case A::Type::Text: return "text";
            case A::Type::Integer: return "integer";
            case A::Type::Reference: return "reference";
            }
            return "child";
        };
        auto syntaxField = [](const A::Schema& schema, const std::string& key) -> const A::Field& {
            auto field = std::ranges::find(schema.fields, key, &A::Field::name);
            if (field == schema.fields.end())
                throw std::invalid_argument(schema.kind + ": unknown field " + key);
            return *field;
        };
        auto irKind = [&](const std::string& kind) {
            auto found = I::findKind(kind);
            if (!found) throw std::invalid_argument("Unknown IR kind: " + kind);
            return *found;
        };
        if (name == "syntaxKindCount" || name == "irKindCount") {
            if (!args.empty()) throw std::invalid_argument(name + " expects no arguments");
            return number(name == "syntaxKindCount" ? SyntaxEditor::registry().kindCount() : I::kindCount());
        }
        if (name == "syntaxKind" || name == "irKind") {
            if (args.size() != 1) throw std::invalid_argument(name + " expects one index");
            auto index = indexArg(0);
            if (name == "syntaxKind") return text(SyntaxEditor::registry().kindAt(index));
            return text(std::string(I::nodeName(I::kindAt(index))));
        }
        if (name == "syntaxHasKind" || name == "irHasKind") {
            if (args.size() != 1) throw std::invalid_argument(name + " expects one kind");
            auto kind = stringArg(0);
            return boolean(name == "syntaxHasKind" ? SyntaxEditor::registry().contains(kind)
                                                   : I::findKind(kind).has_value());
        }
        if (name == "syntaxFieldCount" || name == "irFieldCount") {
            if (args.size() != 1) throw std::invalid_argument(name + " expects one kind");
            auto kind = stringArg(0);
            if (name == "syntaxFieldCount") return number(SyntaxEditor::registry().lookup(kind).fields.size());
            return number(I::fieldsOf(irKind(kind)).size());
        }
        if (name == "syntaxFieldName" || name == "irFieldName") {
            if (args.size() != 2) throw std::invalid_argument(name + " expects a kind and index");
            auto kind = stringArg(0);
            auto index = indexArg(1);
            if (name == "syntaxFieldName") {
                const auto& fields = SyntaxEditor::registry().lookup(kind).fields;
                if (index >= fields.size()) throw std::invalid_argument("Syntax field index out of bounds");
                return text(fields[index].name);
            }
            auto fields = I::fieldsOf(irKind(kind));
            if (index >= fields.size()) throw std::invalid_argument("IR field index out of bounds");
            return text(std::string(fields[index]));
        }
        if (args.size() != 2) throw std::invalid_argument(name + " expects a kind and field name");
        const auto& schema = SyntaxEditor::registry().lookup(stringArg(0));
        const auto& field = syntaxField(schema, stringArg(1));
        if (name == "syntaxFieldType") return text(typeName(field.type));
        if (name == "syntaxFieldCard") return text(cardName(field.count));
        if (name == "syntaxFieldTarget") return text(field.target);
        return text(field.match == A::Match::ExactKind ? "exactKind" : "category");
    }
    if ((name == "isEmptyType" || name == "isSubsetType") && !shadowsBuiltin(name)) {
        auto args = call.arguments();
        if (args.size() != (name == "isEmptyType" ? 1 : 2))
            throw std::invalid_argument("Wrong argument count: " + name);
        auto operand = [&](A::Expr e) {
            auto value = evaluate(e);
            if (!value) throw std::invalid_argument("Expected a compile-time Type domain");
            return CT::TypeDomain::operand(*value);
        };
        auto domain = operand(args.front());
        if (args.size() == 2) domain = CT::TypeDomain::combine("-", domain, operand(args.back()));
        return boolean(domain->empty(builder.types));
    }
    bool policy = name == "ownershipConstraint" || name == "readConstraint";
    if ((policy || name == "functionsOf" || name == "isEmptyFunction" || name == "isSubsetFunction" ||
         name == "containsFunction" || name == "liveConstraint" || name == "nestedCallConstraint" || name == "disjointConstraint")
        && !shadowsBuiltin(name)) {
        auto args = call.arguments();
        // Resolve one overload by signature using the normal Fn ranking rules.
        if (name == "functionsOf" && args.size() == 2) {
            auto target = args.front();
            if (!target.is<A::Identifier>() && !target.is<A::MemberExpr>())
                throw std::invalid_argument("Expected a named overload set");
            auto sig = dynamic_cast<const I::FunctionType*>(&reflectionTarget(args.back()));
            if (!sig) throw std::invalid_argument("Expected Fn signature in functionsOf");
            auto& fn = functionReference(lookupCallee(target), sig->parameters, &sig->result,
                                         A::print(*target.node()), sig, true);
            return Safety::Domain{{&fn}};
        }
        bool unary = policy || name == "functionsOf" || name == "isEmptyFunction" || name == "disjointConstraint";
        if (args.size() != (unary ? 1u : 2u)) throw std::invalid_argument("Wrong argument count: " + name);
        auto a = functionDomain(args.front());
        if (name == "functionsOf") return a;
        if (name == "isEmptyFunction") return boolean(a.empty());
        if (name == "ownershipConstraint") return Safety::Contract{Safety::Contract::Ownership, a, {}};
        if (name == "readConstraint") return Safety::Contract{Safety::Contract::Reads, a, {}};
        if (name == "disjointConstraint") return Safety::Contract{Safety::Contract::Disjoint, a, {}};
        auto b = functionDomain(args.back());
        if (name == "liveConstraint") return Safety::Contract{Safety::Contract::WhileLive, a, b};
        if (name == "nestedCallConstraint") return Safety::Contract{Safety::Contract::During, a, b};
        return boolean(name == "containsFunction" ? (b - a).empty() : (a - b).empty());
    }
    if (name == "containsType" && !shadowsBuiltin(name)) {
        auto args = call.arguments();
        if (args.size() != 2) throw std::invalid_argument("containsType expects a domain and a concrete Type");
        auto domain = evaluate(args.front());
        if (!domain) throw std::invalid_argument("Expected a compile-time Type domain");
        size_t budget = 65536;
        return boolean(CT::TypeDomain::operand(*domain)->contains(reflectionTarget(args.back()), budget));
    }
    if (name == "arrayOf" && !shadowsBuiltin(name)) {
        auto args = call.arguments();
        if (args.size() < 2) throw std::invalid_argument("arrayOf expects an element type and dimensions");
        const auto& element = reflectionTarget(args.front());
        I::Shape shape;
        for (size_t i = 1; i < args.size(); ++i) {
            auto length = dynamic_cast<const I::IntegerConstant*>(&fold(expression(args[i])));
            if (!length || length->value < 0)
                throw std::invalid_argument("Expected a non-negative fixed array length");
            shape.push_back(length->value);
        }
        return &builder.types.array(element, std::move(shape));
    }
    static const std::set<std::string> builtins{
        "sameType", "hasField", "hasMethod", "typeArgumentCount", "typeArgument",
        "typeOf", "typeName", "sizeOf", "alignOf", "fields", "fieldCount", "isInteger",
        "isFloat", "isSigned", "isStruct", "isUnion", "isEnum", "underlyingType", "isArray", "isPointer", "isFunction", "bitWidth"
    };
    if (!builtins.contains(name) || shadowsBuiltin(name)) return {};
    auto args = call.arguments();
    if (name == "fields" && args.empty()) return Fields{};
    if (name == "sameType" || name == "typeArgument") {
        if (args.size() != 2) throw std::invalid_argument(name + " expects two arguments");
        const auto& target = reflectionTarget(args.front());
        if (name == "sameType") return boolean(&target == &reflectionTarget(args.back()));
        auto record = dynamic_cast<const I::StructType*>(&target);
        auto index = dynamic_cast<const I::IntegerConstant*>(&fold(expression(args.back())));
        if (!record || !index || index->value < 0)
            throw std::invalid_argument("Expected a record and a non-negative type argument index");
        const auto& types = builder.types.definition(*record).typeArguments;
        if (static_cast<size_t>(index->value) >= types.size())
            throw std::invalid_argument("Type argument index out of bounds");
        return types[index->value];
    }
    if (name == "hasField" || name == "hasMethod") {
        if (args.size() != 2 && args.size() != 3)
            throw std::invalid_argument(name + " expects (Type, name[, Type])");
        auto key = dynamic_cast<const I::StringConstant*>(&fold(expression(args[1])));
        if (!key) throw std::invalid_argument("Expected constant member name");
        using Rule = TypeSystem::Requirement;
        auto kind = name == "hasField" ? Rule::Kind::Member : Rule::Kind::Method;
        auto expected = args.size() == 3 ? &reflectionTarget(args.back()) : nullptr;
        if (kind == Rule::Kind::Method && expected && expected->kind != I::TypeKind::Function)
            throw std::invalid_argument("hasMethod requires a Fn signature");
        return boolean(satisfies(reflectionTarget(args.front()), {kind, key->value, expected}));
    }
    if (args.size() != 1) throw std::invalid_argument(name + " expects one argument");
    if (name == "typeOf") return &expression(args.front()).type;
    const auto* type = &reflectionTarget(args.front());
    if (name == "typeArgumentCount") {
        auto record = dynamic_cast<const I::StructType*>(type);
        return number(record ? builder.types.definition(*record).typeArguments.size() : 0);
    }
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

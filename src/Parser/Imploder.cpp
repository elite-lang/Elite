#include "InputError.h"
#include "Imploder.h"
#include "AST/EliteNodes.h"
#include "AST/Print.h"
#include <algorithm>
#include <charconv>
#include <iterator>
#include <set>

namespace Elite::Sdf {

AstBindings::AstBindings()
{
    AST::registerEliteNodes(registry);
}

Imploder::Imploder(std::span<const Production> productions, AstBindings bindings)
    : registry(std::move(bindings.registry))
{
    std::set<std::string> used;
    actions.resize(productions.size());
    for (size_t i = 0; i < productions.size(); ++i) {
        const auto& p = productions[i];
        auto& action = actions[i];
        auto& binding = action.binding;
        if (p.kind == NodeKind::Lexical) {
            binding.kind = "Sdf.Token." + p.sort;
            if (!registry.contains(binding.kind))
                registry.define({binding.kind, {"Elite.Syntax"}, {{"text", AST::Type::Text, {}}}});
            continue;
        }
        if (p.bracket || p.constructor.empty())
            continue;

        const auto key = p.sort + "." + p.constructor;
        const auto local = p.origin.module + "." + p.constructor;
        // Scoped source bindings must belong to the module defining the production.
        auto it = bindings.constructors.find(p.origin.module + ":" + key);
        if (it == bindings.constructors.end()) it = bindings.constructors.find(key);
        if (it != bindings.constructors.end()) {
            binding = it->second;
            used.insert(it->first);
        } else if (registry.contains(local)) {
            binding.kind = local;
        } else {
            action.generic = true;
            binding.kind = key;
            if (!registry.hasCategory(p.sort))
                registry.category(p.sort);
            registry.define({key, {"Elite.Syntax", p.sort},
                {{"children", AST::Type::Child, "Elite.Syntax", AST::Count::Many}}});
            continue;
        }
        const auto& schema = registry.lookup(binding.kind);
        for (const auto& [name, value] : binding.constants) {
            auto field = std::ranges::find(schema.fields, name, &AST::Field::name);
            if (field == schema.fields.end() || (field->type != AST::Type::Text && field->type != AST::Type::Integer))
                throw std::invalid_argument(key + ": expected a text or integer field named " + name);
        }
        for (const auto& name : binding.omitted) {
            auto field = std::ranges::find(schema.fields, name, &AST::Field::name);
            if (field == schema.fields.end() || (field->count != AST::Count::Optional && field->count != AST::Count::Many) ||
                binding.constants.contains(name) || std::ranges::count(binding.omitted, name) != 1)
                throw std::invalid_argument(key + ": invalid omitted field " + name);
        }
        if (!binding.slotOrder.empty()) {
            auto indices = binding.slotOrder;
            std::ranges::sort(indices);
            if (indices.size() + binding.constants.size() + binding.omitted.size() != schema.fields.size())
                throw std::invalid_argument(key + ": wrong slot count");
            for (size_t j = 0; j < indices.size(); ++j)
                if (indices[j] != j)
                    throw std::invalid_argument(key + ": invalid slot permutation");
        }
    }
    for (const auto& [key, binding] : bindings.constructors)
        if (!used.contains(key))
            throw std::invalid_argument("unknown AST constructor binding " + key);
}

namespace {
// Lexemes borrow the input until the parent decides whether to store a
// string, convert a number or materialize a token node.
struct Part {
    AST::NodeRef node;
    std::string_view text;
    std::string_view tokenKind;
};
using Slot = std::vector<Part>;
using Slots = std::vector<Slot>;

AST::Value convert(const AST::Registry& registry, const Part& part, AST::Type type)
{
    if (part.node)
        return AST::Value(part.node);
    if (type == AST::Type::Text)
        return AST::Value(std::string(part.text));
    if (type == AST::Type::Integer) {
        std::int64_t number;
        auto end = part.text.data() + part.text.size();
        auto [ptr, error] = std::from_chars(part.text.data(), end, number);
        if (error != std::errc{} || ptr != end)
            throw std::invalid_argument("invalid decimal integer: " + std::string(part.text));
        return AST::Value(number);
    }
    if (type == AST::Type::Child)
        return AST::Value(registry.make(std::string(part.tokenKind), {{AST::Value(std::string(part.text))}}));
    throw std::invalid_argument("a reference requires name binding");
}

AST::NodeRef construct(const AST::Registry& registry, const AstBinding& binding, const Slots& slots, AST::SourceRange source)
{
    if (binding.quotedString) {
        auto token = slots.at(0).at(0).text;
        if (token.size() < 2 || token.front() != '"' || token.back() != '"')
            throw std::invalid_argument("Expected quoted string");
        std::string value = binding.stringPrefix;
        for (size_t i = 1; i < token.size() - 1; ++i) {
            if (token[i] != '\\') {
                value += token[i];
                continue;
            }
            if (++i >= token.size() - 1) throw std::invalid_argument("Incomplete escape");
            switch (token[i]) {
            case 'n': value += '\n'; break;
            case 't': value += '\t'; break;
            case 'r': value += '\r'; break;
            case '"': case '\\': value += token[i]; break;
            default: throw std::invalid_argument("Unknown string escape");
            }
        }
        return registry.make(binding.kind, {{AST::Value(std::move(value))}}, source);
    }
    if (!binding.overflowKind.empty() && slots.size() == 1 && slots.front().size() == 1) {
        auto token = slots.front().front().text;
        std::uint64_t magnitude;
        auto end = token.data() + token.size();
        auto parsed = std::from_chars(token.data(), end, magnitude);
        if (parsed.ec == std::errc{} && parsed.ptr == end && magnitude > INT64_MAX)
            return registry.make(binding.overflowKind, {{AST::Value(std::string(token))}}, source);
    }
    AST::Fields fields;
    size_t index = 0;
    for (const auto& field : registry.lookup(binding.kind).fields) {
        auto& values = fields.emplace_back();
        if (std::ranges::find(binding.omitted, field.name) != binding.omitted.end()) continue;
        if (auto it = binding.constants.find(field.name); it != binding.constants.end()) {
            values.push_back(convert(registry, Part{{}, it->second, {}}, field.type));
            continue;
        }
        if (index == slots.size())
            throw std::invalid_argument("missing grammar slot for " + binding.kind + "." + field.name);
        auto slot = binding.slotOrder.empty() ? index : binding.slotOrder[index];
        if (slot >= slots.size())
            throw std::invalid_argument("missing grammar slot for " + binding.kind + "." + field.name);
        ++index;
        for (const auto& part : slots[slot])
            values.push_back(convert(registry, part, field.type));
    }
    if (index != slots.size())
        throw std::invalid_argument("extra grammar slots for " + binding.kind);
    return registry.make(binding.kind, std::move(fields), source);
}

Slot flatten(Slots slots)
{
    Slot result;
    for (auto& slot : slots) {
        if (result.empty())
            result = std::move(slot);
        else
            result.insert(result.end(), std::make_move_iterator(slot.begin()), std::make_move_iterator(slot.end()));
    }
    return result;
}
} // namespace

AST::NodeRef Imploder::implode(const Result& forest, std::string_view input) const
{
    if (!forest.accepted()) {
        auto pos = std::min(input.size(), forest.offset());
        throw InputError(std::string(forest.error()), inputRange(input, pos, pos + (pos < input.size())));
    }
    if (auto ambiguity = forest.ambiguity(); !ambiguity.empty())
        throw ParseError(ambiguity);

    std::vector<size_t> lines{0};
    for (size_t i = 0; i < input.size(); ++i)
        if (input[i] == '\n') lines.push_back(i + 1);

    // An explicit postorder stack keeps long left-recursive lists off the
    // call stack. A frame consumes only the slots its own children produced.
    struct Frame {
        NodeId id;
        size_t first;
        size_t next = 0;
    };
    std::vector<Frame> stack{{forest.roots().front(), 0}};
    Slots values;
    while (!stack.empty()) {
        auto& frame = stack.back();
        const auto& n = forest.node(frame.id);
        const auto& p = forest.production(frame.id);
        const auto& action = actions.at(n.production.index);
        const auto& children = n.derivations.front().children;
        if (p.kind == NodeKind::Layout) {
            stack.pop_back();
            continue;
        }
        if (p.kind == NodeKind::Lexical) {
            values.push_back({Part{{}, input.substr(n.begin, n.end - n.begin), action.binding.kind}});
            stack.pop_back();
            continue;
        }
        if (frame.next < children.size()) {
            stack.push_back({children[frame.next++], values.size()});
            continue;
        }
        const size_t first = frame.first;
        stack.pop_back();
        bool repeat = p.sort.starts_with("#repeat.");
        if (!repeat && action.binding.kind.empty())
            continue; // transparent injection, bracket or synthetic root
        Slots slots(std::make_move_iterator(values.begin() + first), std::make_move_iterator(values.end()));
        values.resize(first);
        if (repeat) {
            // Even an absent optional or empty list occupies one schema slot.
            values.push_back(flatten(std::move(slots)));
            continue;
        }
        if (action.generic) {
            auto children = flatten(std::move(slots));
            slots.clear();
            slots.push_back(std::move(children));
        }
        try {
            auto line = std::upper_bound(lines.begin(), lines.end(), n.begin);
            AST::SourceRange range{n.begin, n.end, static_cast<unsigned>(line - lines.begin()),
                                   static_cast<unsigned>(n.begin - line[-1] + 1)};
            if (!action.binding.callee.empty()) {
                auto callee = registry.make("Elite.Identifier", {{AST::Value(action.binding.callee)}}, range);
                auto args = flatten(std::move(slots));
                slots = {{Part{std::move(callee), {}, {}}}, std::move(args)};
            }
            // Type-only families keep their inference patterns and recursive
            // shells. Value-parameter records lower to ordinary type factories.
            if (action.binding.kind == "Elite.GenericStructDecl") {
                bool factory = false;
                std::vector<AST::Parameter> params;
                for (auto& part : slots.at(1)) {
                    auto param = AST::Parameter(part.node);
                    auto type = param.type();
                    if (!param.modifiers().empty() || param.defaultValue() || !type.is<AST::NamedType>())
                        throw std::invalid_argument("Expected a Type or scalar record parameter");
                    auto name = type.as<AST::NamedType>().name();
                    if (name != "Type" && name != "Int" && name != "Bool" && name != "String")
                        throw std::invalid_argument("Unsupported record parameter: " + name);
                    factory |= name != "Type";
                    params.push_back(param);
                }
                if (factory) {
                    auto local = AST::Identifier(registry, "$data");
                    auto record = AST::StructDecl(registry, local, AST::Block(slots.at(2).front().node));
                    auto result = AST::ReturnStmt(registry, AST::Expr(local));
                    auto body = AST::Block(registry, {record, result});
                    auto fn = AST::FunctionDecl(registry, AST::Identifier(slots.front().front().node),
                        AST::NamedType(registry, "Type"), params, body, {});
                    values.push_back({Part{fn.node(), {}, {}}});
                    continue;
                }
                for (size_t i = 0; i < params.size(); ++i) slots[1][i].node = params[i].name().node();
            }
            // Binary set operators have two grammar slots but one argument list.
            if (action.binding.kind == "Elite.ApplyType" &&
                (p.constructor == "Guarded" || p.constructor == "SetDifference" ||
                 p.constructor == "SetUnion" || p.constructor == "SetIntersection")) {
                if ((p.constructor == "SetUnion" || p.constructor == "SetIntersection") &&
                    AST::print(*slots.at(0).at(0).node) == AST::print(*slots.at(1).at(0).node)) {
                    values.push_back(std::move(slots.front()));
                    continue;
                }
                auto args = flatten(std::move(slots));
                slots.clear();
                slots.push_back(std::move(args));
            }
            // Like $variadic, call contracts are erased signature metadata.
            if ((p.constructor == "Disjoint" || p.constructor == "EqualSize" ||
                 p.constructor == "LessEqual" || p.constructor == "ResultBound" ||
                 p.constructor == "Initialized") &&
                action.binding.kind == "Elite.Identifier") {
                auto left = AST::Identifier(slots.at(0).at(0).node).name();
                auto right = AST::Identifier(slots.back().at(0).node).name();
                auto tag = registry.make("Elite.Identifier",
                    {{AST::Value("$contract:" + p.constructor + ":" + left + ":" + right)}}, range);
                values.push_back({Part{tag, {}, {}}});
                continue;
            }
            // Lower trailing type binders to the existing leading Type(...) parameters.
            if ((p.constructor == "WhereFunction" || p.constructor == "ContractFunction") && action.binding.kind == "Elite.FunctionDecl") {
                auto& params = slots.at(2);
                const auto& binders = slots.at(4);
                Slot types;
                for (auto& part : binders) {
                    if (AST::Syntax(part.node).is<AST::Identifier>()) {
                        slots.at(0).push_back(part);
                        continue;
                    }
                    auto binder = AST::Parameter(part.node);
                    auto name = binder.name().name();
                    auto callback = std::ranges::find_if(params, [&](const Part& param) {
                        auto formal = AST::Parameter(param.node);
                        auto type = formal.type();
                        return formal.name().name() == name &&
                               ((type.is<AST::ApplyType>() && type.as<AST::ApplyType>().name() == "Fn") ||
                                (type.is<AST::NamedType>() && type.as<AST::NamedType>().name() == "Function"));
                    });
                    if (callback == params.end()) { types.push_back(part); continue; }
                    auto domain = binder.type().as<AST::ApplyType>().arguments();
                    if (domain.size() != 1 || !domain.front().is<AST::NamedType>())
                        throw std::invalid_argument("Callback where requires a named function set");
                    auto tag = "$member:" + name + ":" + domain.front().as<AST::NamedType>().name();
                    slots.at(0).push_back(Part{registry.make("Elite.Identifier", {{AST::Value(tag)}}, range), {}, {}});
                }
                params.insert(params.begin(), types.begin(), types.end());
                slots.erase(slots.begin() + 4);
            }
            if (p.constructor == "VariadicFunction") {
                auto tag = registry.make("Elite.Identifier", {{AST::Value(std::string("$variadic"))}}, range);
                slots.at(0).push_back(Part{std::move(tag), {}, {}});
            }
            auto node = construct(registry, action.binding, slots, range);
            values.push_back({Part{std::move(node), {}, {}}});
        } catch (const std::invalid_argument& error) {
            throw ParseError("input byte " + std::to_string(n.begin) + ", " + p.origin.describe()
                + ": " + error.what());
        }
    }
    auto roots = flatten(std::move(values));
    if (roots.size() == 1)
        return convert(registry, roots.front(), AST::Type::Child).asChild();
    AST::Slot items;
    for (const auto& part : roots)
        items.push_back(convert(registry, part, AST::Type::Child));
    return registry.make("Elite.Sequence", {std::move(items)});
}

const AST::Registry& Grammar::Parser::astRegistry() const
{
    return imploder->astRegistry();
}

AST::NodeRef Grammar::Parser::parse(std::string_view input, const SyntaxScopes& scopes) const
{
    return imploder->implode(Result(run(input, 0, &scopes)), input);
}

AST::NodeRef Grammar::Parser::parse(std::string_view input) const
{
    return imploder->implode(parseForest(input), input);
}

} // namespace Elite::Sdf

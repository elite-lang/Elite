#include <ranges>
#include "AST/Print.h"
#include "FunctionFactory.h"
#include "TypeDomain.h"
#include "IR/Builtin.h"
#include "Diagnostic.h"
#include "IRTranslate.h"
#include "Specialize.h"
#include "ValueFlow.h"
#include "Elite/IR/Binary.h"
#include "SyntaxEditor.h"
#include "Translater/EmbeddedSyntax.h"
#include "TemplateEvaluation.h"
#include "TemplateInference.h"
#include "Namespace.h"
#include "DefiniteAssignment.h"
#include "IR/Traversal.h"
#include "IR/CloneFunction.h"
#include "IR/Reflection.h"
#include "Comptime.h"
#include "SemanticContext.h"
#include "IR/Schema.h"
#include "Ownership.h"
#include "Overload.h"
#include <set>
#include <deque>
#include <tuple>
#include <bit>
#include <charconv>
#include <cmath>
#include <algorithm>
#include <string_view>

namespace Elite {
namespace Translater {

namespace A = AST;
namespace I = IR;

// Exact-class dispatch entries live on the defining unit. Comptime helpers
// such as inference.hasMethod share the IR context but not that unit's tables.
std::map<const I::IRContext*, std::map<std::pair<const I::ModuleSymbol*, std::string>, const I::FunctionSymbol*>> exactDispatch;


// A syntax value can outlive the generator call. Share its history across
// copies and bound the chain even for iterative rewrites. No AST or IR node
// carries this metadata. Module symbols remain valid for the translation.
struct Generation {
    const I::ModuleSymbol *caller, *owner;
    unsigned line, column, definitionLine, definitionColumn;
    std::string name;
    std::shared_ptr<const Generation> previous;
    size_t depth = 1;

    Generation(const I::ModuleSymbol* from, A::SourceRange site, const I::ModuleSymbol* to,
               A::Identifier id, std::shared_ptr<const Generation> parent = {})
        : caller(from), owner(to), line(site.line), column(site.column),
          definitionLine(id.node()->source.line), definitionColumn(id.node()->source.column),
          name(id.name()), previous(std::move(parent)) {
        if (name.size() > 64) name = name.substr(0, 61) + "...";
        if (previous) depth += previous->depth;
        if (depth > LocatedError::traceLimit) previous = previous->previous;
    }

    void describe(LocatedError& error) const {
        if (previous) previous->describe(error);
        if (!line) return;
        if (depth > LocatedError::traceLimit) error.omitted += depth - LocatedError::traceLimit;
        auto location = [](const I::ModuleSymbol* m, unsigned l, unsigned c) {
            return (m ? m->name : "<input>") + ":" + std::to_string(l) + ":" + std::to_string(c);
        };
        auto frame = location(caller, line, column) + ": note: expanded " + name;
        if (definitionLine) {
            auto definition = caller == owner
                ? std::to_string(definitionLine) + ":" + std::to_string(definitionColumn)
                : location(owner, definitionLine, definitionColumn);
            frame += " (defined at " + definition + ")";
        }
        error.addFrame(std::move(frame));
    }
};

struct Insertion {
    uint64_t begin, end;
    const I::ModuleSymbol *origin, *caller;
    unsigned line, column;
    std::shared_ptr<const Generation> generation;

    void describe(LocatedError& error) const {
        if (error.sourceUnit.empty() && origin) error.sourceUnit = origin->name;
        if (generation) generation->describe(error);
        if (line && caller)
            error.addFrame(caller->name + ":" + std::to_string(line) + ":" +
                           std::to_string(column) + ": note: inserted here");
    }

    template<class F>
    decltype(auto) lower(I::IRContext& context, std::vector<Insertion>* records, F translate) {
        try {
            const auto& result = translate();
            end = context.nextNodeId();
            if (records && begin != end) records->push_back(std::move(*this));
            return result;
        } catch (LocatedError& error) {
            describe(error);
            throw;
        }
    }
};

struct Translation::Run {
    std::vector<Insertion>* insertions = nullptr;
    const IRTranslate& pass;
    I::IRContext& context;
    const I::ModuleSymbol* module;
    Lifecycle lifecycle;
    NamespaceIndex namespaces;
    std::map<std::string, A::AnnotationDecl> annotations;
    // Exports and declaration lookups retain pointers as new overloads arrive.
    std::map<std::string, std::deque<Callable>> callables;
    std::map<A::NodeRef, const Callable*> declarations;
    std::map<std::string, size_t> counts;
    std::map<std::string, Candidates> exports;
    std::map<std::string, const I::Type*> namedTypes;
    std::map<std::string, A::MacroDecl> macros;
    std::map<std::string, A::FunctionDecl> generators;
    std::set<std::string> deferredCalls;
    std::map<std::string, std::vector<A::FunctionDecl>> dependentOverloads;
    std::set<std::string> syntaxExports, typeExports, predicateExports, metadataExports, comptimeExports;
    // ELP must partition the declarations we actually lowered. Replaying
    // expansion requests alongside restored IR would define symbols twice.
    std::vector<A::Decl> expanded;
    // Generated declarations are rebased to a single request range by SyntaxEditor.
    std::map<size_t, std::shared_ptr<const Generation>> expansionSites;
    std::map<std::string, Meta> globals;
    // The expansion frame and the defining unit share IRContext-owned values.
    // A nested template can read earlier bindings before lowering starts.
    std::shared_ptr<I::Values> templateValues;
    Imports fileImports;
    std::function<void(Imports&, const std::string&)> addImport;
    std::map<std::string, A::StructDecl> metaRecords;
    std::map<std::string, A::GenericStructDecl> families;
    // A context belongs to exactly one defining unit. The declaration, not
    // its spelling, distinguishes otherwise identical nominal families.
    TypeSystem::InstanceCache<const Callable*> records;
    TypeSystem::InstanceCache<const I::FunctionSymbol*> functionInstances;
    // Shape identity is local to the module that evaluates recordOf.
    using ShapeKey = std::vector<std::pair<std::string, uint64_t>>;
    std::map<ShapeKey, const I::StructType*> shapes;
    // Invert only canonical applications. Named specializations are nominal.
    std::map<const I::Type*, std::pair<std::string, I::Types>> recordArguments;
    bool layoutsReady = true;
    std::vector<std::pair<A::Syntax, const I::StructType*>> pendingLayouts;
    std::set<const I::StructType*> checkedLayouts;
    I::Declarations generated;
    std::map<std::pair<const I::FunctionSymbol*, const I::Type*>, const I::FunctionDecl*> builderInstances;
    void registerShape(ShapeKey key, const I::StructType& type, const I::StructDecl& layout) {
        shapes.emplace(std::move(key), &type);
        auto& ctor = constructors[&type];
        ctor.record = &type;
        ctor.module = module;
        for (auto field : layout.fields) ctor.parameters.push_back({field->name, &field->type, nullptr});
    }
    void appendGenerated(I::Declarations& members) {
        members.insert(members.end(), generated.begin(), generated.end());
        generated.clear();
    }
    std::set<A::NodeRef> templates;
    I::Types placeholders;
    std::map<std::tuple<uint64_t, uint64_t, std::string>, bool> constraintResults;
    std::map<std::tuple<uint64_t, uint64_t, std::string, TypeSystem::Requirement::Arguments>, bool> predicateResults;
    unsigned steps = 100000;
    std::map<const I::FunctionSymbol*, A::FunctionDecl> sources;
    std::map<const I::FunctionSymbol*, const I::FunctionDecl*> definitions;
    // Only immutable definitions share code. Never memoize generator evaluation.
    std::map<const I::FunctionDecl*, const I::FunctionSymbol*> materializedFunctions;
    std::map<const I::StructType*, Callable> constructors;
    static void appendKey(std::vector<ScalarKey>& parts, const I::ValueExpr& value) {
        auto key = [](const I::ConstantExpr& c) -> ScalarKey {
            if (auto e = dynamic_cast<const I::EnumConstant*>(&c)) return uint64_t(e->tag);
            if (auto i = dynamic_cast<const I::IntegerConstant*>(&c)) return i->value;
            if (auto u = dynamic_cast<const I::UnsignedConstant*>(&c)) return std::bit_cast<int64_t>(u->value);
            if (auto f = dynamic_cast<const I::FloatConstant*>(&c)) return std::bit_cast<uint64_t>(f->value);
            if (auto b = dynamic_cast<const I::BoolConstant*>(&c)) return b->value;
            if (auto s = dynamic_cast<const I::StringConstant*>(&c)) return s->value;
            throw std::invalid_argument("Unsupported specialization argument");
        };
        I::walk(value, [&](const I::IRNode& node) {
            if (auto leaf = dynamic_cast<const I::ConstantExpr*>(&node)) parts.push_back(key(*leaf));
        });
    }
    // Each node requests one more argument, keyed by its scalar leaves.
    struct Demand {
        size_t index;
        std::map<std::vector<ScalarKey>, const I::FunctionSymbol*> variants;
    };
    std::map<const I::FunctionSymbol*, Demand> demands;
    std::set<const I::FunctionSymbol*> runtimeOnly;
    std::set<const I::FunctionSymbol*> residualUses;
    std::map<const I::FunctionSymbol*, const I::FunctionDecl*> interpreted;
    std::set<const I::FunctionSymbol*> interpreterOnly;
    std::map<std::string, A::ConstDecl> pending;
    std::set<std::string> evaluating;
    Ownership ownership;
    std::map<std::tuple<uint64_t, uint64_t, uint64_t>, int> conversionCosts;
    std::string ownershipProvider;
    // File imports only. A provider package can span several source units.
    std::map<std::tuple<bool, std::string, std::string>, std::set<std::string>> checks;
    std::set<std::pair<std::string, std::string>> moduleGenerators;
    std::vector<A::NodeRef> checkedBodies;
    SemanticContext semantic;
    A::NodeRef root;
    void note(A::Expr e, const I::ValueExpr& result) {
        if (checks.empty()) return;
        semantic.types[e.node()] = &result.type;
        semantic.values[e.node()] = &result;
        if (auto load = dynamic_cast<const I::LoadExpr*>(&result)) {
            const I::Symbol* symbol = nullptr;
            if (auto local = dynamic_cast<const I::LocalRefExpr*>(&load->place)) symbol = &local->variable;
            if (auto param = dynamic_cast<const I::ParameterRefExpr*>(&load->place)) symbol = &param->variable;
            if (semantic.declarations.contains(symbol)) semantic.binding[e.node()] = semantic.declarations.at(symbol);
        }
    }
    unsigned serial = 0;
    unsigned depth = 0;
    bool embedded = false;
    unsigned remaining = 10000;

    struct Expansion {
        Run& run;
        explicit Expansion(Run& run) : run(run) {
            if (run.depth >= 64 || !run.remaining)
                throw std::invalid_argument("Syntax expansion limit");
            --run.remaining;
            ++run.depth;
        }
        ~Expansion() { --run.depth; }
    };

    I::Binary::Dependencies links(const IRTranslate::Modules&) const;
    void publish(const std::string&, const I::Module&, const std::vector<A::Decl>&,
                 const IRTranslate::Modules&, const IRTranslate::UnitIO&) const;
    void install(const I::Binary::Image&);

    Run(const IRTranslate& p, I::IRContext& c, const I::ModuleSymbol* m = nullptr)
        : pass(p), context(c), module(m) {}
};

bool Translation::embeddedSyntax() const { return run.embedded; }

A::Syntax invokeEmbedded(const A::Registry& target, A::Program rules, const std::string& entry,
                         const std::vector<A::Syntax>& inputs) {
    I::IRContext context;
    IRTranslate pass;
    Translation::Run run(pass, context);
    run.embedded = true;
    for (auto stmt : rules.statements()) {
        auto fn = stmt.as<A::FunctionDecl>();
        if (!run.generators.emplace(fn.name().name(), fn).second)
            throw std::invalid_argument("Duplicate embedded generator: " + fn.name().name());
    }
    Translation t(run);
    SyntaxEditor edit{target}, input;
    input.restore = &edit;
    std::vector<Translation::Meta> args;
    for (auto fragment : inputs) args.emplace_back(t.quote(A::Syntax(input.adopt(fragment.node()))));
    auto value = t.invokeGenerator(run, entry, std::move(args), {});
    auto output = std::get<Translation::SyntaxValue>(value).fragment;
    return A::Syntax(edit.adopt(output.node()));
}

A::Program expandEmbedded(const A::Registry& target, A::Program rules, A::Program source) {
    auto output = invokeEmbedded(target, rules, "expand", {source});
    if (output.is<A::Block>()) return A::Program(target, output.as<A::Block>().statements());
    return output.as<A::Program>();
}

// Check access again at the import boundary, including for ASTs constructed
// directly by macros that can supply arbitrary identifier strings.
bool Translation::Imports::accessible(const Run& dep, const std::string& key) const {
    auto it = dep.namespaces.restricted.find(key);
    return it == dep.namespaces.restricted.end() ||
           (it->second == I::Visibility::Internal && peers.contains(&dep));
}

// Locals win. Search only direct imports, and allow qualified calls even
// when an unqualified reference would be ambiguous.
template<class Table>
Translation::Run& Translation::Imports::imported(const std::string& name, Table Run::*table, const std::string& kind,
              const std::string& qualifier) const {
    if (!qualifier.empty() && !qualifiers.contains(qualifier))
        throw std::invalid_argument("Unknown package: " + qualifier);
    Run* match = nullptr;
    for (auto& [path, dep] : units) {
        if (!qualifier.empty() && !qualifiers.at(qualifier).contains(path)) continue;
        if (!(dep->*table).contains(name) || !accessible(*dep, name)) continue;
        if (match)
            throw std::invalid_argument("Ambiguous " + kind + ": " + name + " in " +
                                        match->module->name + " and " + path);
        match = dep;
    }
    if (!match) throw std::invalid_argument("Unknown " + kind + ": " + (qualifier.empty() ? "" : qualifier + ".") + name);
    return *match;
}

Translation::Translation(Run& r, Translation* outer)
    : context(r.context), builder(context), run(r),
      visible(outer ? outer->visible : r.fileImports), parent(outer),
      function(outer ? outer->function : nullptr), localOwner(outer ? outer->localOwner : nullptr),
      parameter(outer ? outer->parameter : nullptr), descriptor(outer ? outer->descriptor : nullptr),
      refinement(outer ? outer->refinement : nullptr),
      loop(outer ? outer->loop : nullptr), specializing(outer && outer->specializing),
      quoteScope(outer ? outer->quoteScope : nullptr), interpreting(outer && outer->interpreting) {}

static I::Origin source(const A::Syntax& syntax) {
    const auto& range = syntax.node()->source;
    I::Origin origin;
    origin.line = range.line;
    origin.column = range.column;
    return origin;
}

// Nested translations can share a builder. Restore its origin even on failure.
struct SourceScope {
    I::IRBuilder& builder;
    I::Origin saved;
    SourceScope(I::IRBuilder& b, const A::Syntax& node)
        : builder(b), saved(b.setSource(source(node))) {}
    ~SourceScope() { builder.setSource(std::move(saved)); }
};

template<class F>
static decltype(auto) located(const A::Syntax& syntax, F&& translate) {
    try {
        return translate();
    } catch (const OwnershipError& error) {
        LocatedError diagnostic({0, 0, error.at.line, error.at.column}, error.what());
        if (error.borrow.line) {
            diagnostic.related = {0, 0, error.borrow.line, error.borrow.column};
            diagnostic.note = "borrow begins here";
        }
        throw diagnostic;
    } catch (const RequiredLocal&) {
        throw;
    } catch (const RequiredParameter&) {
        throw;
    } catch (const LocatedError&) {
        throw;
    } catch (const OverloadError& e) {
        LocatedError error(syntax.node()->source, e.what());
        error.details = e.details;
        throw error;
    } catch (const std::invalid_argument& e) {
        if (!syntax.node()->source.line) throw;
        throw LocatedError(syntax.node()->source, e.what());
    }
}

static std::string identifier(A::Expr e) {
    if (!e.is<A::Identifier>()) throw std::invalid_argument("Expected identifier, got " + e.kind());
    return e.as<A::Identifier>().name();
}

const Translation::Binding* Translation::lookup(const std::string& name) const {
    for (auto scope = this; scope; scope = scope->parent) {
        auto it = scope->symbols.find(name);
        if (it == scope->symbols.end()) continue;
        return &it->second;
    }
    return nullptr;
}

Translation::Symbols Translation::snapshot() const {
    Symbols visible;
    for (auto scope = this; scope; scope = scope->parent)
        visible.insert(scope->symbols.begin(), scope->symbols.end());
    return visible;
}

const Translation::Meta* Translation::constant(const std::string& name) const {
    if (auto binding = lookup(name)) {
        auto local = std::get_if<CT::Local>(binding);
        return local ? &local->value : nullptr;
    }
    if (!run.globals.contains(name) && !run.pending.contains(name)) {
        const Meta* imported = nullptr;
        for (auto& [path, dep] : visible.units) {
            auto it = dep->globals.find(name);
            if (it == dep->globals.end() || !visible.accessible(*dep, name)) continue;
            if (!std::ranges::any_of(dep->namespaces.exports, [&](auto& e) {
                return e.second.constant && e.second.key == name;
            })) continue;
            if (imported) throw std::invalid_argument("Ambiguous imported constant: " + name);
            imported = &it->second;
        }
        return imported;
    }
    auto it = run.globals.find(name);
    return it == run.globals.end() ? nullptr : &it->second;
}

const I::Type* Translation::namedType(const std::string& name) {
    if (auto value = constant(name)) {
        if (auto type = std::get_if<const I::Type*>(value)) return *type;
        return nullptr;
    }
    if (auto t = I::builtinType(builder.types, name)) return t;
    if (auto it = run.namedTypes.find(name); it != run.namedTypes.end()) return it->second;
    return nullptr;
}

static bool metaType(A::TypeExpr annotation, bool syntax) {
    return annotation.is<A::NamedType>() &&
           annotation.as<A::NamedType>().name() == (syntax ? "Syntax" : "Type");
}

static bool constrainedBinder(A::TypeExpr ty) {
    return ty.is<A::ApplyType>() && ty.as<A::ApplyType>().name() == "Type";
}

void Translation::checkRewriteRule(const std::string& name, size_t arity) const {
    auto it = run.generators.find(name);
    if (lookup(name) || it == run.generators.end() || !metaType(it->second.result(), true) ||
        it->second.parameters().size() != arity ||
        !std::ranges::all_of(it->second.parameters(), [](auto p) { return metaType(p.type(), true); }))
        throw std::invalid_argument("Expected local rewrite rule with " + std::to_string(arity) + " Syntax parameters returning Syntax: " + name);
}

static bool constraintType(A::TypeExpr annotation, bool list = false) {
    return annotation.is<A::NamedType>() &&
           annotation.as<A::NamedType>().name() == (list ? "Constraint[]" : "Constraint");
}

static bool syntaxFunction(A::FunctionDecl fn) {
    return metaType(fn.result(), true) ||
        std::ranges::any_of(fn.parameters(), [](auto p) { return metaType(p.type(), true); });
}

bool Translation::metadata(A::TypeExpr annotation) const {
    if (annotation.is<A::ArrayType>()) return metadata(annotation.as<A::ArrayType>().element());
    if (!annotation.is<A::NamedType>()) return false;
    auto name = annotation.as<A::NamedType>().name();
    return constraintType(annotation) || constraintType(annotation, true) || name == "Type" || name == "Syntax" || name == "Field" || name == "Fields" || name == "IRNode" || name == "IRFrame" || name == "FunctionBuilder" ||
           run.metaRecords.contains(name);
}

bool Translation::metadataFunction(A::FunctionDecl fn) const {
    if (run.deferredCalls.contains(fn.name().name())) return true;
    // An unannotated Type parameter can still be a runtime generic.
    bool compileTime = std::ranges::any_of(fn.modifiers(), [](auto m) { return m.name() == "comptime"; });
    return metadata(fn.result()) || std::ranges::any_of(fn.parameters(), [&](auto p) {
        return (compileTime && constrainedBinder(p.type())) || (metadata(p.type()) && (compileTime || !metaType(p.type(), false)));
    });
}

static std::pair<std::string, std::string> qualifiedName(A::MemberExpr);

// Disambiguate a type application from a value constructor without
// evaluating operands or allocating a second set of IR nodes.
bool Translation::denotesType(A::Expr expr) {
    if (expr.is<A::TypeLiteral>()) return true;
    if (expr.is<A::UnaryExpr>()) {
        auto u = expr.as<A::UnaryExpr>();
        return u.op() == "~" && denotesType(u.operand());
    }
    if (expr.is<A::BinaryExpr>()) {
        auto b = expr.as<A::BinaryExpr>();
        return (b.op() == "&" || b.op() == "|" || b.op() == "-") && denotesType(b.left());
    }
    if (expr.is<A::Identifier>()) {
        auto name = identifier(expr);
        if (auto c = constant(name)) return CT::typeValue(*c);
        if (CT::TypeDomain::builtin(name) && !shadowsBuiltin(name)) return true;
        if (lookup(name)) return false;
        if (I::builtinType(builder.types, name) || run.namedTypes.contains(name)) return true;
        return std::ranges::any_of(visible.units, [&](auto& e) {
            return e.second->namedTypes.contains(name) && visible.accessible(*e.second, name);
        });
    }
    if (expr.is<A::MemberExpr>()) {
        auto root = expr;
        while (root.is<A::MemberExpr>()) root = root.as<A::MemberExpr>().object();
        if (!root.is<A::Identifier>() || lookup(identifier(root))) return false;
        auto [path, name] = qualifiedName(expr.as<A::MemberExpr>());
        if (!visible.qualifiers.contains(path)) return false;
        for (auto& id : visible.qualifiers.at(path))
            if (visible.units.at(id)->namedTypes.contains(name)) return true;
    }
    if (expr.is<A::CallExpr>()) {
        auto call = expr.as<A::CallExpr>();
        std::string family;
        if (recordFamily(call.callee(), family)) {
            auto args = call.arguments();
            return !args.empty() && std::ranges::all_of(args, [&](auto arg) { return denotesType(arg); });
        }
        if (call.callee().is<A::MemberExpr>()) {
            auto member = call.callee().as<A::MemberExpr>();
            auto root = member.object();
            while (root.is<A::MemberExpr>()) root = root.as<A::MemberExpr>().object();
            if (!root.is<A::Identifier>() || lookup(identifier(root))) return false;
            auto [path, name] = qualifiedName(member);
            return generator(name, path, GeneratorKind::Type);
        }
        if (call.callee().is<A::Identifier>())
            return generator(identifier(call.callee()), {}, GeneratorKind::Type);
    }
    return false;
}

bool Translation::metaCall(A::Expr expr) const {
    if (!expr.is<A::CallExpr>()) return false;
    auto callee = expr.as<A::CallExpr>().callee();
    if (callee.is<A::Identifier>()) {
        auto name = identifier(callee);
        if (lookup(name)) return false;
        if ((name == "irNewFunction" || name == "irOf" || name == "functionOf" || name == "irConstant") && !shadowsBuiltin(name)) return true;
        static const std::set<std::string> catalogs{
            "syntaxKindCount", "syntaxKind", "syntaxHasKind", "syntaxFieldCount", "syntaxFieldName",
            "syntaxFieldType", "syntaxFieldCard", "syntaxFieldTarget", "syntaxFieldMatch",
            "irKindCount", "irKind", "irHasKind", "irFieldCount", "irFieldName"
        };
        if (catalogs.contains(name) && !shadowsBuiltin(name)) return true;
        return run.metaRecords.contains(name) || generator(name, {}, GeneratorKind::Metadata);
    }
    if (!callee.is<A::MemberExpr>()) return false;
    auto root = callee;
    while (root.is<A::MemberExpr>()) root = root.as<A::MemberExpr>().object();
    if (!root.is<A::Identifier>() || lookup(identifier(root))) return false;
    auto [qualifier, name] = qualifiedName(callee.as<A::MemberExpr>());
    return generator(name, qualifier, GeneratorKind::Metadata);
}

bool Translation::matchesMeta(A::TypeExpr annotation, const Meta& value) {
    if (constraintType(annotation)) return std::holds_alternative<ConstraintValue>(value);
    if (constraintType(annotation, true)) return std::holds_alternative<ConstraintList>(value);
    if (annotation.is<A::ArrayType>()) {
        auto array = annotation.as<A::ArrayType>();
        auto pack = std::get_if<Pack>(&value);
        if (!pack || (*pack)->runtimeType || (*pack)->record || !array.size()) return false;
        auto n = dynamic_cast<const I::IntegerConstant*>(&fold(expression(array.size().value())));
        if (!n || n->value < 0 || uint64_t(n->value) != (*pack)->items.size()) return false;
        return std::ranges::all_of((*pack)->items, [&](auto& v) { return matchesMeta(array.element(), v); });
    }
    if (!annotation.is<A::NamedType>()) return false;
    auto name = annotation.as<A::NamedType>().name();
    if (auto pack = std::get_if<Pack>(&value)) {
        auto it = run.metaRecords.find(name);
        return it != run.metaRecords.end() && (*pack)->record == it->second.node();
    }
    return (std::holds_alternative<CT::BuilderRef>(value) && name == "FunctionBuilder") ||
           (std::holds_alternative<CT::FrameRef>(value) && name == "IRFrame") ||
           (std::holds_alternative<CT::Node>(value) && name == "IRNode") ||
           (CT::typeValue(value) && name == "Type") ||
           (std::holds_alternative<SyntaxValue>(value) && name == "Syntax") ||
           (std::holds_alternative<Field>(value) && name == "Field") ||
           (std::holds_alternative<Fields>(value) && name == "Fields");
}

Translation::Meta Translation::checkedMeta(A::Expr expr, A::TypeExpr annotation) {
    if (!metadata(annotation)) {
        auto& target = type(annotation);
        auto& input = checkedExpression(expr, target);
        if (&input.type != &target) throw std::invalid_argument("Compile-time field type mismatch");
        return interpret(input);
    }
    auto value = metaInput(expr, annotation);
    if (!matchesMeta(annotation, value)) throw std::invalid_argument("Compile-time value type mismatch");
    return value;
}

Translation::Meta Translation::metaInput(A::Expr expr, A::TypeExpr annotation) {
    if (annotation.is<A::ArrayType>() && expr.is<A::ListNode>()) {
        auto pack = std::make_shared<CT::Aggregate>();
        auto element = annotation.as<A::ArrayType>().element();
        for (auto item : expr.as<A::ListNode>().items())
            pack->items.push_back(metaInput(A::Expr(item.node()), element));
        return pack;
    }
    auto value = evaluate(expr);
    if (!value) throw std::invalid_argument("Expected compile-time value");
    return *value;
}

Translation::Meta Translation::constructMeta(A::StructDecl decl, A::CallExpr call) {
    auto pack = std::make_shared<CT::Aggregate>();
    pack->record = decl.node();
    auto args = call.arguments();
    auto fields = decl.body().value().statements();
    if (args.size() != fields.size()) throw std::invalid_argument("Wrong compile-time record argument count");
    for (size_t i = 0; i < args.size(); ++i) {
        auto field = fields[i].as<A::VarDecl>();
        pack->fields.emplace(field.name().name(), i);
        pack->items.push_back(checkedMeta(args[i], field.type().value()));
    }
    return Pack(pack);
}

static bool cPointer(const I::Type& t) {
    auto fn = dynamic_cast<const I::FunctionType*>(&t);
    return fn && fn->convention == I::Convention::CPointer;
}

static bool aggregate(const I::Type* t) {
    return t->kind == I::TypeKind::String || t->kind == I::TypeKind::Slice || t->kind == I::TypeKind::Struct || t->kind == I::TypeKind::Array ||
           (t->kind == I::TypeKind::Function && !cPointer(*t));
}

static bool hasHole(A::TypeExpr pattern) {
    if (pattern.is<A::NamedType>()) return pattern.as<A::NamedType>().name() == "_";
    if (pattern.is<A::ApplyType>()) return std::ranges::any_of(pattern.as<A::ApplyType>().arguments(), hasHole);
    if (pattern.is<A::PointerType>()) return hasHole(pattern.as<A::PointerType>().base());
    if (pattern.is<A::ConstType>()) return hasHole(pattern.as<A::ConstType>().base());
    if (pattern.is<A::ArrayType>()) return hasHole(pattern.as<A::ArrayType>().element());
    if (pattern.is<A::RectArrayType>()) return hasHole(pattern.as<A::RectArrayType>().element());
    return false;
}

// Supply known components before lowering, then validate the inferred shape.
// Each occurrence of _ takes evidence from its own position.
const I::ValueExpr& Translation::partialInitializer(A::TypeExpr pattern, A::Expr init, const I::Types& inferred) {
    if (!hasHole(pattern)) return checkedExpression(init, type(pattern));
    if (pattern.is<A::NamedType>()) return expression(init);
    auto lower = [&]() -> const I::ValueExpr& {
        if (!pattern.is<A::ApplyType>()) return expression(init);
        auto app = pattern.as<A::ApplyType>();
        auto parts = app.arguments();
        if (app.name() == "Fn" && init.is<A::LambdaExpr>()) {
            auto fn = init.as<A::LambdaExpr>();
            auto inputs = fn.parameters();
            if (parts.size() != inputs.size() + 1)
                throw std::invalid_argument("Lambda requires a matching Fn signature");
            I::Types hints;
            for (size_t i = 0; i < inputs.size(); ++i) {
                auto annotation = inputs[i].type();
                if (!hasHole(parts[i])) hints.push_back(&type(parts[i]));
                else if (!hasHole(annotation)) hints.push_back(&type(annotation));
                else if (i < inferred.size() && inferred[i]) hints.push_back(inferred[i]);
                else throw LocatedError(annotation.node()->source, "Cannot infer lambda parameter: " + inputs[i].name().name());
            }
            return lambda(fn, nullptr, hints, parts.back());
        }
        if (app.name() == "Fn" && !parts.empty() && std::ranges::all_of(parts, [](auto p) {
                return !hasHole(p) || p.template is<A::NamedType>();
            })) {
            auto name = referenceName(init);
            if (!name.empty()) {
                I::Types slots;
                for (auto part : parts) slots.push_back(hasHole(part) ? nullptr : &type(part));
                auto output = slots.back();
                slots.pop_back();
                auto choices = lookupCallee(init);
                if (choices.size() == 1 && choices.front()->parameter) {
                    // Runtime descriptors bind homogeneous Fn(T, ..., T) signatures.
                    // Leave arity, consistency and runtime type checks to the full binder.
                    auto known = std::ranges::find_if(slots, [](auto t) { return t != nullptr; });
                    if (!output && known != slots.end()) output = *known;
                    if (!output) throw std::invalid_argument("No overload matches Fn type: " + name);
                    for (auto& slot : slots) if (!slot) slot = output;
                    auto cc = aggregate(output) ? I::Convention::Elite : I::Convention::C;
                    return checkedExpression(init, builder.types.function(std::move(slots), *output, cc));
                }
                auto& fn = functionReference(choices, slots, output, name);
                return context.create<I::FunctionRefExpr>(source(init), fn);
            }
        }
        if (init.is<A::CallExpr>()) {
            auto call = init.as<A::CallExpr>();
            std::string family;
            if (auto owner = recordFamily(call.callee(), family)) {
                auto path = app.name();
                auto dot = path.rfind('.');
                if (path.substr(dot + 1) == family &&
                    recordFamily(family, dot == std::string::npos ? "" : path.substr(0, dot)) == owner) {
                    I::Values prepared;
                    auto& ctor = recordConstructor(*owner, family, call, prepared, parts);
                    return apply(ctor, call.arguments(), prepared);
                }
            }
        }
        return expression(init);
    };
    auto& value = lower();
    completeType(pattern, &value.type);
    return value;
}

const I::ValueExpr& Translation::lambda(A::LambdaExpr expr, const I::Type* expected, const I::Types& hints,
                                        std::optional<A::TypeExpr> resultPattern) {
    auto signature = dynamic_cast<const I::FunctionType*>(expected);
    auto params = expr.parameters();
    if (expected && (!signature || signature->parameters.size() != params.size()))
        throw std::invalid_argument("Lambda requires a matching Fn signature");
    auto origin = source(expr);
    auto name = "$lambda" + std::to_string(run.serial++);
    const auto* scope = signature ? nullptr : &context.create<I::LambdaScope>(origin, name, run.module);
    const auto* symbol = signature ? &context.create<I::FunctionSymbol>(origin, name, *signature, run.module) : nullptr;
    Translation body(run, this);
    body.function = symbol;
    body.localOwner = symbol ? &symbol->frame : scope;
    // The descriptor and erased storage belong to the enclosing call frame.
    body.parameter = nullptr;
    body.descriptor = nullptr;
    body.refinement = nullptr;
    body.loop = nullptr;
    body.lambdaFrame = true;
    I::Parameters parameters;
    for (size_t i = 0; i < params.size(); ++i) {
        auto p = params[i];
        if (!p.modifiers().empty()) throw std::invalid_argument("Unsupported lambda parameter annotation");
        auto id = p.name().name();
        auto annotation = p.type();
        bool hole = inference() && annotation.is<A::NamedType>() &&
                    annotation.as<A::NamedType>().name() == "_";
        auto hint = signature ? signature->parameters[i] : i < hints.size() ? hints[i] : nullptr;
        if (hole && !hint)
            throw std::invalid_argument("Cannot infer lambda parameter without a target Fn: " + id);
        const auto& t = hole ? *hint : (hint && inference() && hasHole(annotation) ? completeType(annotation, hint) : type(annotation));
        if (p.defaultValue() || (hint && &t != hint) || body.symbols.contains(id))
            throw std::invalid_argument("Invalid lambda parameter: " + id);
        const auto& param = context.create<I::ParameterSymbol>(source(p), id, t, false, body.localOwner);
        body.symbols.emplace(id, &param);
        parameters.push_back(&param);
    }
    auto syntax = expr.body();
    const auto& result = body.own(syntax.is<A::EffectExpr>()
        ? body.blockValue(syntax, signature ? &signature->result : nullptr, true)
        : signature ? body.checkedExpression(syntax, signature->result)
        : resultPattern ? body.partialInitializer(*resultPattern, syntax) : body.expression(syntax));
    if (!signature) {
        I::Types inputs;
        for (auto p : parameters) inputs.push_back(&p->type);
        auto cc = aggregate(&result.type) || std::ranges::any_of(inputs, aggregate)
                    ? I::Convention::Elite : I::Convention::C;
        signature = &builder.types.function(std::move(inputs), result.type, cc);
        symbol = &context.create<I::FunctionSymbol>(origin, name, *signature, run.module, scope);
    }
    I::Statements code;
    const bool effect = result.type.kind == I::TypeKind::Void;
    if (effect) code.push_back(&context.create<I::ExprStmt>(origin, result));
    code.push_back(&context.create<I::ReturnStmt>(origin, *symbol, effect ? nullptr : &result));
    const auto& block = context.create<I::BlockStmt>(origin, std::move(code));
    auto& decl = context.create<I::FunctionDecl>(origin, *symbol, std::move(parameters), &block,
                                                 false, std::move(body.captures));
    run.generated.push_back(&decl);
    run.definitions.emplace(symbol, &decl);
    if (body.snapshots.empty()) return context.create<I::FunctionRefExpr>(origin, *symbol);
    if (signature->convention == I::Convention::CPointer)
        throw std::invalid_argument("C callbacks cannot capture local variables");
    return context.create<I::ClosureExpr>(origin, *signature, *symbol, std::move(body.snapshots));
}


static const I::PlaceExpr& storageRoot(const I::PlaceExpr&);

// Follow the value-producing edges only. An address used by a preceding
// statement or by the condition does not itself escape the block.
static const I::AddressOfExpr* addressOrigin(const I::ValueExpr& value,
                                             const I::LocalSymbol* local = nullptr) {
    if (auto block = dynamic_cast<const I::BlockExpr*>(&value)) return addressOrigin(block->result, local);
    if (auto assign = dynamic_cast<const I::AssignExpr*>(&value)) return addressOrigin(assign->value, local);
    if (auto branch = dynamic_cast<const I::ConditionalExpr*>(&value)) {
        if (auto addr = addressOrigin(branch->thenValue, local)) return addr;
        return addressOrigin(branch->elseValue, local);
    }
    if (auto match = dynamic_cast<const I::MatchExpr*>(&value))
        for (auto& arm : match->cases)
            if (auto addr = addressOrigin(arm.body, local)) return addr;
    if (auto cast = dynamic_cast<const I::ConversionExpr*>(&value)) return addressOrigin(cast->operand, local);
    if (auto op = dynamic_cast<const I::PointerExpr*>(&value); op && op->operation != I::PointerOp::Difference)
        return addressOrigin(op->left.type.kind == I::TypeKind::Pointer ? op->left : op->right, local);
    auto addr = dynamic_cast<const I::AddressOfExpr*>(&value);
    if (!addr || !local) return addr;
    auto root = dynamic_cast<const I::LocalRefExpr*>(&storageRoot(addr->place));
    return root && &root->variable == local ? addr : nullptr;
}

const I::ValueExpr& Translation::blockValue(A::Expr e, const I::Type* hint, bool lambdaBody) {
    Translation scope(run, this);
    scope.expressionFrame = true;
    scope.loop = nullptr;
    auto items = e.is<A::BlockExpr>() ? e.as<A::BlockExpr>().body().statements()
                                      : e.as<A::EffectExpr>().body().statements();
    std::optional<A::Expr> tail;
    if (e.is<A::BlockExpr>()) tail = e.as<A::BlockExpr>().result();
    // A final explicit lambda return is equivalent to a tail expression.
    if (lambdaBody && !items.empty() && items.back().is<A::ReturnStmt>()) {
        if (auto value = items.back().as<A::ReturnStmt>().value()) tail = value.value();
        items.pop_back();
    }
    const auto& statements = scope.block(items);
    const I::ValueExpr& result = tail
        ? scope.own(hint ? scope.checkedExpression(*tail, *hint) : scope.expression(*tail))
        : context.create<I::VoidExpr>(source(e), builder.types.primitive(I::TypeKind::Void));
    if (result.type.kind == I::TypeKind::Pointer) {
        for (auto stmt : statements.statements)
            if (auto decl = dynamic_cast<const I::VariableDeclStmt*>(stmt);
                decl && addressOrigin(result, &decl->variable))
                throw std::invalid_argument("Cannot yield the address of block-local storage");
    }
    return context.create<I::BlockExpr>(source(e), statements, result);
}

// Only look through operations whose inputs are already known. In particular,
// a call with constant arguments can still have observable runtime effects.
std::optional<bool> Translation::staticCondition(const I::ValueExpr& condition) {
    if (!specializing) return {};
    if (auto flag = dynamic_cast<const I::BoolConstant*>(&condition)) return flag->value;
    if (auto neg = dynamic_cast<const I::UnaryExpr*>(&condition); neg && neg->operation == I::UnaryOp::Not) {
        if (auto value = staticCondition(neg->operand)) return !*value;
    }
    if (auto logical = dynamic_cast<const I::LogicalExpr*>(&condition)) {
        auto lhs = staticCondition(logical->left);
        if (!lhs) return {};
        if (*lhs == (logical->operation == I::LogicalOp::Or)) return lhs;
        return staticCondition(logical->right);
    }
    if (auto cmp = dynamic_cast<const I::CompareExpr*>(&condition)) {
        auto literal = [](const I::ValueExpr& e) {
            return dynamic_cast<const I::ConstantExpr*>(&e) && !dynamic_cast<const I::NullConstant*>(&e);
        };
        if (literal(cmp->left) && literal(cmp->right))
            return dynamic_cast<const I::BoolConstant&>(fold(condition)).value;
    }
    return {};
}

const I::ValueExpr& Translation::conditional(A::IfExpr x, const I::Type* hint) {
    auto& condition = expression(x.condition());
    if (auto choice = staticCondition(condition))
        return blockValue(*choice ? x.thenValue() : x.elseValue(), hint);
    auto& yes = blockValue(x.thenValue(), hint);
    auto& no = blockValue(x.elseValue(), hint);
    return context.create<I::ConditionalExpr>(source(x), condition, yes, no);
}

std::string Translation::referenceName(A::Expr expr) {
    std::string name;
    if (expr.is<A::Identifier>()) {
        auto id = identifier(expr);
        if (!lookup(id) && !constant(id) && !run.pending.contains(id)) name = id;
    } else if (expr.is<A::MemberExpr>()) {
        auto member = expr.as<A::MemberExpr>();
        auto root = member.object();
        while (root.is<A::MemberExpr>()) root = root.as<A::MemberExpr>().object();
        if (root.is<A::Identifier>() && !lookup(identifier(root)) &&
            visible.qualifiers.contains(qualifiedName(member).first)) name = member.member().name();
    }
    return name;
}

const I::ValueExpr& Translation::checkedExpression(A::Expr expr, const I::Type& expected) {
    const auto& result = contextualExpression(expr, expected);
    run.note(expr, result);
    return result;
}

const I::ValueExpr& Translation::contextualExpression(A::Expr expr, const I::Type& expected) {
    if (expr.is<A::BlockExpr>()) return blockValue(expr, &expected);
    if (expr.is<A::IfExpr>()) return conditional(expr.as<A::IfExpr>(), &expected);
    if (expr.is<A::LambdaExpr>())
        return lambda(expr.as<A::LambdaExpr>(), &expected);
    if (expected.kind == I::TypeKind::Function) {
        auto name = referenceName(expr);
        if (!name.empty()) {
            auto choices = lookupCallee(expr);
            if (choices.size() == 1 && choices.front()->parameter) {
                auto& target = static_cast<const I::FunctionType&>(expected);
                auto& fn = *choices.front()->function;
                auto& sig = fn.signature;
                if (target.convention == I::Convention::CPointer)
                    throw std::invalid_argument("Cannot bind a generic descriptor to a C function pointer");
                if (target.parameters.size() + 1 != sig.parameters.size() ||
                    sig.result.kind != I::TypeKind::Parameter ||
                    !std::all_of(sig.parameters.begin() + 1, sig.parameters.end(), [&](auto t) { return t == &sig.result; }) ||
                    !std::ranges::all_of(target.parameters, [&](auto t) { return t == &target.result; }))
                    throw std::invalid_argument("No overload matches Fn type: " + name);
                checkRuntimeType(target.result);
                auto& tag = context.create<I::TypeValueExpr>(source(expr), *sig.parameters.front(), target.result);
                return context.create<I::BoundGenericExpr>(source(expr), target, fn, tag);
            }
            // A qualified reference already identifies its package. An
            // explicit Fn signature suffices to select an exact overload.
            if (choices.front()->generic || expr.is<A::MemberExpr>() || choices.size() > 1) {
                auto& signature = static_cast<const I::FunctionType&>(expected);
                auto& match = functionReference(choices, signature.parameters, &signature.result, name, &signature);
                return context.create<I::FunctionRefExpr>(source(expr), match);
            }
        }
    }
    // Keep the hint local to this exact call even through macro and reflection dispatch.
    struct Restore {
        ResultHint& slot;
        ResultHint saved;
        ~Restore() { slot = std::move(saved); }
    } restore{resultHint, resultHint};
    if (expr.is<A::CallExpr>()) resultHint = {expr.node(), &expected};
    const auto& value = coerce(this->expected(expr, expected), expected);
    if (auto raw = dynamic_cast<const I::FunctionType*>(&expected);
        raw && raw->convention == I::Convention::CPointer && &value.type != raw) {
        if (auto ref = dynamic_cast<const I::FunctionRefExpr*>(&value))
            return context.create<I::FunctionRefExpr>(source(expr), ref->function, *raw);
        throw std::invalid_argument("Expected C function pointer");
    }
    auto from = dynamic_cast<const I::StructType*>(&value.type);
    auto to = dynamic_cast<const I::StructType*>(&expected);
    if (!from || !to || from == to || !from->symbol.owner || from->symbol.owner != to->symbol.owner) return value;
    Run* owner = &run;
    if (from->symbol.owner != run.module) {
        auto unit = visible.units.find(from->symbol.owner->name);
        if (unit == visible.units.end()) return value;
        owner = unit->second;
    }
    auto it = owner->callables.find("$as$" + from->symbol.name + "$" + to->symbol.name);
    if (it == owner->callables.end()) return value;
    return bindArguments({&value}, {0}, &it->second.front(), [&](I::Values args) -> const I::ValueExpr& {
        return builder.call(*it->second.front().function, std::move(args));
    });
}

// A metadata frame translates only the selected branch. Scalar expressions
// still go through the ordinary typed IR evaluator and share its step budget.
struct Translation::MetaExecution {
    static bool builderEffect(Translation& frame, A::Expr input) {
        if (!input.is<A::CallExpr>()) return false;
        auto callee = input.as<A::CallExpr>().callee();
        if (!callee.is<A::MemberExpr>()) return false;
        auto member = callee.as<A::MemberExpr>();
        static const std::set<std::string> effects{"emit", "store", "branch", "loop", "end", "ret"};
        if (!effects.contains(member.member().name()) || !member.object().is<A::Identifier>()) return false;
        auto value = frame.constant(identifier(member.object()));
        if (!value || !std::holds_alternative<CT::BuilderRef>(*value)) return false;
        frame.evaluate(input);
        return true;
    }

    Translation& frame;
    A::FunctionDecl fn;
    const std::vector<Meta>& args;
    Meta& result;

    bool condition(A::Expr expr) {
        auto flag = dynamic_cast<const I::BoolConstant*>(&frame.fold(frame.expression(expr)));
        if (!flag) throw std::invalid_argument("Expected compile-time Bool condition");
        return flag->value;
    }

    Flow block(A::Block body) {
        return executeSequence(body.statements(), [&](A::Stmt stmt) { return exec(stmt); });
    }

    Flow branch(A::Stmt stmt) {
        Translation scope(frame.run, &frame);
        MetaExecution child{scope, fn, args, result};
        return stmt.is<A::Block>() ? child.block(stmt.as<A::Block>()) : child.exec(stmt);
    }

    // Copy just the projected path. Captured syntax environments and the
    // caller's argument continue to see the previous immutable value.
    Meta& destination(A::Expr target, Meta*& binding, Meta& pending) {
        if (target.is<A::Identifier>()) {
            auto id = identifier(target);
            auto owner = &frame;
            while (owner && !owner->symbols.contains(id)) owner = owner->parent;
            auto local = owner ? std::get_if<CT::Local>(&owner->symbols.at(id)) : nullptr;
            if (!local || !local->writable)
                throw std::invalid_argument("Expected mutable Syntax or value binding: " + id);
            binding = &local->value;
            pending = *binding;
            return pending;
        }
        bool member = target.is<A::MemberExpr>();
        if (!member && !target.is<A::IndexExpr>()) throw std::invalid_argument("Invalid compile-time target");
        auto& base = destination(member ? target.as<A::MemberExpr>().object() : target.as<A::IndexExpr>().object(),
                                 binding, pending);
        auto pack = std::get_if<Pack>(&base);
        if (!pack) throw std::invalid_argument("Expected compile-time aggregate");
        size_t index;
        auto type = (*pack)->runtimeType;
        const I::Type* element = nullptr;
        if (member && type) {
            auto record = dynamic_cast<const I::StructType*>(type);
            if (!record) throw std::invalid_argument("Expected a record");
            auto& fields = frame.context.definition(record->symbol).fields;
            auto name = target.as<A::MemberExpr>().member().name();
            auto it = std::ranges::find_if(fields, [&](auto f) { return f->name == name; });
            if (it == fields.end() || !(*it)->writable) throw std::invalid_argument("Not a writable field: " + name);
            index = it - fields.begin();
            element = &(*it)->type;
        } else if (member) {
            auto it = (*pack)->fields.find(target.as<A::MemberExpr>().member().name());
            if (it == (*pack)->fields.end()) throw std::invalid_argument("Unknown compile-time field");
            index = it->second;
        } else {
            auto indices = target.as<A::IndexExpr>().indices();
            auto array = dynamic_cast<const I::ArrayType*>(type);
            if ((*pack)->record || (type && !array)) throw std::invalid_argument("Expected an array");
            if (array) element = &array->element;
            index = arrayOffset(array, (*pack)->items.size(), indices.size(), [&](size_t i) {
                auto n = dynamic_cast<const I::IntegerConstant*>(&frame.fold(frame.expression(indices[i])));
                if (!n) throw std::invalid_argument("Expected integer array index");
                return n->value;
            });
        }
        auto& item = CT::writableElement(*pack, index, frame.run.steps);
        if (element && !std::holds_alternative<Pack>(item))
            item = &emitConstant(frame.context, source(target), *element, item, frame.run.steps);
        return item;
    }

    static bool compatible(const Meta& a, const Meta& b) {
        if (CT::typeValue(a) && CT::typeValue(b)) return true;
        if (a.index() != b.index()) return false;
        if (auto pack = std::get_if<Pack>(&a)) {
            auto& other = std::get<Pack>(b);
            if ((*pack)->runtimeType || other->runtimeType) return (*pack)->runtimeType == other->runtimeType;
            if ((*pack)->record || other->record) return (*pack)->record == other->record;
            return (*pack)->items.size() == other->items.size() &&
                   ((*pack)->items.empty() || compatible((*pack)->items.front(), other->items.front()));
        }
        return true;
    }

    void update(A::Expr expr) {
        bool post = expr.is<A::PostfixExpr>();
        if (!post && !expr.is<A::AssignExpr>())
            throw std::invalid_argument("Expected compile-time assignment");
        // Publish only after evaluating the RHS. A quote can capture the old binding.
        Meta* binding = nullptr;
        Meta pending;
        auto target = post ? expr.as<A::PostfixExpr>().operand() : expr.as<A::AssignExpr>().target();
        auto& slot = destination(target, binding, pending);
        assign(slot, expr, post);
        *binding = std::move(pending);
    }

    void assign(Meta& slot, A::Expr expr, bool post) {
        if (post) {
            auto value = std::get_if<const I::ValueExpr*>(&slot);
            if (!value) throw std::invalid_argument("Expected numeric compile-time variable");
            auto& type = (*value)->type;
            auto op = expr.as<A::PostfixExpr>().op() == "++" ? I::BinaryOp::Add : I::BinaryOp::Subtract;
            const I::ValueExpr* one = nullptr;
            if (auto integer = dynamic_cast<const I::IntegerType*>(&type)) one = &frame.builder.integer(*integer, 1);
            else if (type.kind == I::TypeKind::Float)
                one = &frame.context.create<I::FloatConstant>(source(expr), type, 1.0);
            else throw std::invalid_argument("Expected numeric compile-time variable");
            slot = &frame.fold(frame.builder.binary(op, **value, *one));
            return;
        }
        auto assignment = expr.as<A::AssignExpr>();
        if (assignment.op() != "=") throw std::invalid_argument("Unsupported compile-time assignment");
        if (auto pack = std::get_if<Pack>(&slot); pack && (*pack)->runtimeType) {
            auto& type = *(*pack)->runtimeType;
            auto& rhs = frame.checkedExpression(assignment.value(), type);
            if (&rhs.type != &type) throw std::invalid_argument("Compile-time assignment type mismatch");
            slot = frame.interpret(rhs);
            return;
        }
        if (auto value = std::get_if<const I::ValueExpr*>(&slot)) {
            auto& rhs = frame.checkedExpression(assignment.value(), (*value)->type);
            if (&rhs.type != &(*value)->type) throw std::invalid_argument("Compile-time assignment type mismatch");
            slot = &frame.fold(rhs);
            return;
        }
        auto next = frame.evaluate(assignment.value());
        if (!next || !compatible(slot, *next)) {
            if (std::holds_alternative<SyntaxValue>(slot))
                throw std::invalid_argument("Expected Syntax assignment");
            throw std::invalid_argument("Compile-time assignment type mismatch");
        }
        slot = *next;
    }

    Meta returned(A::Stmt stmt) {
        auto name = fn.name().name();
        auto result = stmt.as<A::ReturnStmt>().value();
        if (result) {
            if (fn.result().is<A::ApplyType>() && fn.result().as<A::ApplyType>().name() == "Fn") {
                const auto& expected = frame.type(fn.result());
                auto ref = dynamic_cast<const I::FunctionRefExpr*>(&frame.checkedExpression(result.value(), expected));
                if (!ref || &ref->type != &expected)
                    throw std::invalid_argument("Generated function signature mismatch: " + name);
                return &ref->function;
            }
            if (!frame.metadata(fn.result())) {
                const auto& target = frame.type(fn.result());
                const auto& value = frame.checkedExpression(result.value(), target);
                if (&value.type != &target)
                    throw std::invalid_argument("Compile-time result type mismatch: " + name);
                if (dynamic_cast<const I::ConstantExpr*>(&value)) return &value;
                return &frame.fold(value);
            }
            return frame.checkedMeta(result.value(), fn.result());
        }
        throw std::invalid_argument("Compile-time result type mismatch: " + name);
    }

    Flow exec(A::Stmt stmt) {
        auto& run = frame.run;
        if (!run.steps) throw std::invalid_argument("Compile-time evaluation: step limit exceeded");
        --run.steps;
        if (stmt.is<A::ReturnStmt>()) {
            result = returned(stmt);
            return Flow::Return;
        }
        if (stmt.is<A::Block>()) return branch(stmt);
        if (stmt.is<A::BreakStmt>()) return Flow::Break;
        if (stmt.is<A::ContinueStmt>()) return Flow::Continue;
        if (stmt.is<A::IfStmt>()) {
            auto item = stmt.as<A::IfStmt>();
            if (condition(item.condition())) return branch(item.thenBranch());
            auto other = item.elseBranch();
            return other ? branch(other.value()) : Flow::Next;
        }
        using Test = I::WhileStmt::Test;
        if (stmt.is<A::ForEachStmt>()) {
            auto loop = stmt.as<A::ForEachStmt>();
            auto source = frame.evaluate(loop.iterable());
            auto items = source ? std::get_if<ConstraintList>(&*source) : nullptr;
            auto fields = source ? std::get_if<Fields>(&*source) : nullptr;
            if (!items && !fields) throw std::invalid_argument("Expected a compile-time Constraint[] or Fields");
            auto count = fields ? fields->size() : items->size();
            for (size_t i = 0; i < count; ++i) {
                Translation scope(run, &frame);
                Meta item = fields ? Meta{fields->at(i)} : Meta{items->at(i)};
                scope.symbols.emplace(loop.name().name(), CT::Local{std::move(item)});
                MetaExecution child{scope, fn, args, result};
                auto flow = child.branch(loop.body());
                if (flow == Flow::Return) return flow;
                if (flow == Flow::Break) break;
            }
            return Flow::Next;
        }
        if (stmt.is<A::ForStmt>()) {
            auto loop = stmt.as<A::ForStmt>();
            Translation scope(run, &frame);
            MetaExecution child{scope, fn, args, result};
            auto init = child.exec(loop.init());
            if (init != Flow::Next) throw std::invalid_argument("Invalid for initializer");
            return executeLoop(Test::While, [&] { return child.condition(loop.condition()); },
                               [&] { return child.branch(loop.body()); }, [&] { child.update(loop.step()); });
        }
        auto repeat = [&](auto loop, Test test) {
            return executeLoop(test, [&] { return condition(loop.condition()); },
                               [&] { return branch(loop.body()); }, [] {});
        };
        if (stmt.is<A::WhileStmt>()) return repeat(stmt.as<A::WhileStmt>(), Test::While);
        if (stmt.is<A::DoWhileStmt>()) return repeat(stmt.as<A::DoWhileStmt>(), Test::DoWhile);
        if (stmt.is<A::DoUntilStmt>()) return repeat(stmt.as<A::DoUntilStmt>(), Test::DoUntil);
        if (stmt.is<A::ExprStmt>()) {
            auto input = stmt.as<A::ExprStmt>().expression();
            if (!builderEffect(frame, input)) update(input);
            return Flow::Next;
        }
        if (stmt.is<A::ConstDecl>()) {
            auto decl = stmt.as<A::ConstDecl>();
            auto value = frame.metaConstant(decl);
            if (!value) value = &frame.foldConstant(decl);
            if (!frame.symbols.emplace(decl.name().name(), *value).second)
                throw std::invalid_argument("Duplicate constant: " + decl.name().name());
            return Flow::Next;
        }
        if (stmt.is<A::VarDecl>()) {
            auto decl = stmt.as<A::VarDecl>();
            auto id = decl.name().name();
            if (!frame.bindConstant(decl)) {
                if (!decl.initializer()) throw std::invalid_argument("Expected compile-time initializer: " + id);
                auto init = decl.initializer().value();
                auto target = decl.type() ? &frame.type(decl.type().value()) : nullptr;
                auto& expr = target ? frame.checkedExpression(init, *target) : frame.expression(init);
                if (target && target != &expr.type) throw std::invalid_argument("Compile-time variable type mismatch");
                if (!frame.symbols.emplace(id, frame.interpret(expr)).second)
                    throw std::invalid_argument("Duplicate variable: " + id);
            }
            std::get<CT::Local>(frame.symbols.at(id)).writable = true;
            return Flow::Next;
        }
        if (stmt.is<A::StructDecl>() && metaType(fn.result(), false)) {
            auto name = fn.name().name();
            auto decl = stmt.as<A::StructDecl>();
            auto local = decl.name().name();
            if (!decl.body()) throw std::invalid_argument("Missing struct body: " + local);
            InstanceKey key(stmt.node());
            I::Types arguments;
            for (auto& arg : args) {
                if (auto t = std::get_if<const I::Type*>(&arg)) {
                    arguments.push_back(*t);
                    key.bind(**t);
                } else if (auto v = frame.runtimeConstant(arg)) {
                    std::vector<ScalarKey> leaves;
                    Run::appendKey(leaves, *v);
                    key.arguments.emplace_back(std::move(leaves));
                } else throw std::invalid_argument("Expected type or constant for record generation");
            }
            // The same declaration may run several times with different
            // field types or array extents supplied by the loop body.
            auto types = frame.fieldTypes(decl.body().value());
            for (auto type : types) key.bind(*type);
            auto& ctor = frame.materializeRecord(std::move(key), name + "$" + local,
                decl.body().value(), stmt, arguments, &types, nullptr);
            if (!frame.symbols.emplace(local, Meta{static_cast<const I::Type*>(ctor.record)}).second)
                throw std::invalid_argument("Duplicate local type: " + local);
            return Flow::Next;
        }
        throw std::invalid_argument("Unsupported compile-time statement: " + stmt.kind());
    }
};

Translation::Meta Translation::invoke(const std::string& name, std::vector<Meta> args) {
    if (name == "Fn" || name == "CFn") {
        if (args.empty()) throw std::invalid_argument("Fn requires a result type");
        I::Types types;
        for (auto& arg : args) {
            auto t = std::get_if<const I::Type*>(&arg);
            if (!t) throw std::invalid_argument("Expected Type in Fn");
            types.push_back(*t);
        }
        auto result = types.back();
        types.pop_back();
        auto cc = name == "CFn" ? I::Convention::CPointer : aggregate(result) || std::ranges::any_of(types, aggregate) ? I::Convention::Elite : I::Convention::C;
        return &builder.types.function(std::move(types), *result, cc);
    }
    auto it = run.generators.find(name);
    if (it == run.generators.end()) throw std::invalid_argument("Unknown type function: " + name);
    auto count = it->second.parameters().size();
    if (args.size() > count) throw std::invalid_argument("Wrong argument count: " + name);
    return executeGenerator(it->second, count, [&](Translation&, size_t i) {
        return i < args.size() ? std::move(args[i]) : Meta{};
    });
}

Translation::Meta Translation::executeGenerator(A::FunctionDecl fn, size_t count,
        const std::function<Meta(Translation&, size_t)>& argument) {
    auto name = fn.name().name();
    if (!run.remaining) throw std::invalid_argument("Compile-time evaluation limit: " + name);
    --run.remaining;
    Translation frame(run);
    std::vector<Meta> values;
    return CT::call(run.depth, name, fn.parameters(), count, true,
        [&](size_t i) { return argument(frame, i); },
        [&](auto p, CT::Local local) {
            auto& value = local.value;
            if (std::holds_alternative<std::monostate>(value)) {
                if (!p.defaultValue()) throw std::invalid_argument("Missing argument: " + p.name().name());
                value = frame.checkedMeta(p.defaultValue().value(), p.type());
            }
            bool matches = false;
            if (constrainedBinder(p.type())) matches = CT::typeValue(value);
            else if (frame.metadata(p.type())) matches = frame.matchesMeta(p.type(), value);
            else if (auto data = std::get_if<Pack>(&value))
                matches = &frame.type(p.type()) == (*data)->runtimeType;
            else if (auto scalar = std::get_if<const I::ValueExpr*>(&value))
                matches = &frame.type(p.type()) == &(*scalar)->type;
            if (!matches) throw std::invalid_argument("Invalid compile-time argument: " + p.name().name());
            values.push_back(value);
            return frame.symbols.emplace(p.name().name(), std::move(local)).second;
        },
        [&](Meta& result) {
            MetaExecution execution{frame, fn, values, result};
            return execution.block(fn.body().value());
        });
}

bool Translation::shadowsBuiltin(const std::string& name) const {
    if (lookup(name)) return true;
    return run.pending.contains(name) || run.globals.contains(name) || run.callables.contains(name) || run.generators.contains(name) ||
        std::ranges::any_of(visible.units, [&](auto& entry) { return entry.second->exports.contains(name); });
}

Translation::SyntaxValue Translation::quote(A::Syntax fragment) {
    auto env = std::shared_ptr<Translation>(new Translation(run));
    env->localOwner = localOwner;
    env->interpreting = interpreting;
    env->symbols = snapshot();
    env->visible = visible;
    return {fragment, std::move(env)};
}

static A::Expr constantSyntax(const A::Registry& registry, A::Expr expr, const I::ValueExpr& scalar) {
    auto make = [&](const char* kind, A::Value value) {
        auto node = registry.make(kind, {{std::move(value)}}, expr.node()->source);
        return A::Expr(node);
    };
    if (auto variant = dynamic_cast<const I::EnumConstant*>(&scalar)) {
        auto& type = static_cast<const I::EnumType&>(scalar.type);
        return A::MemberExpr(registry, A::Identifier(registry, type.symbol.name),
                             A::Identifier(registry, type.variants.at(variant->tag)));
    }
    if (auto record = dynamic_cast<const I::ConstructExpr*>(&scalar)) {
        auto& type = static_cast<const I::StructType&>(scalar.type);
        std::vector<A::Expr> fields;
        for (auto field : record->elements) fields.push_back(constantSyntax(registry, expr, *field));
        return A::CallExpr(registry, A::Identifier(registry, type.symbol.name), fields);
    }
    if (auto array = dynamic_cast<const I::ArrayExpr*>(&scalar)) {
        const auto& shape = static_cast<const I::ArrayType&>(array->type).shape;
        size_t index = 0;
        auto list = [&](auto& self, size_t axis) -> A::Expr {
            std::vector<A::Syntax> items;
            for (size_t n = 0; n < shape.at(axis); ++n)
                items.push_back(axis + 1 < shape.size() ? self(self, axis + 1)
                    : constantSyntax(registry, expr, *array->elements.at(index++)));
            return A::ListNode(registry, items);
        };
        return list(list, 0);
    }
    if (auto i = dynamic_cast<const I::IntegerConstant*>(&scalar)) {
        if (i->value < 0 && !static_cast<const I::IntegerType&>(i->type).isSigned)
            return make(A::WideIntLiteral::kindName(), A::Value(std::to_string(static_cast<uint64_t>(i->value))));
        return make(A::IntLiteral::kindName(), A::Value(i->value));
    }
    if (auto u = dynamic_cast<const I::UnsignedConstant*>(&scalar))
        return make(A::WideIntLiteral::kindName(), A::Value(std::to_string(u->value)));
    if (auto str = dynamic_cast<const I::StringConstant*>(&scalar))
        return make(A::StringLiteral::kindName(), A::Value(str->value));
    if (auto b = dynamic_cast<const I::BoolConstant*>(&scalar))
        return make(A::BoolLiteral::kindName(), A::Value(int64_t(b->value)));
    if (auto f = dynamic_cast<const I::FloatConstant*>(&scalar)) {
        char buf[64];
        auto [end, ec] = std::to_chars(buf, buf + sizeof(buf), f->value);
        if (ec == std::errc{}) return make(A::FloatLiteral::kindName(), A::Value(std::string(buf, end)));
    }
    throw std::invalid_argument("literal expects a compile-time scalar");
}

Translation::SyntaxValue Translation::literal(A::Expr expr) {
    const auto& value = expression(expr);
    if (interpreting) {
        auto syntax = quote(expr);
        syntax.literal = &value;
        return syntax;
    }
    const auto& scalar = fold(value, true);
    return {constantSyntax(SyntaxEditor::registry(), expr, scalar), {}, &scalar};
}

// Resolve the formal slot without changing the caller's evaluation order.
template<class Params, class Name>
static size_t argumentIndex(const Params& params, A::Syntax arg, size_t position, bool& named, Name name) {
    if (!arg.is<A::NamedArg>()) {
        if (named) throw LocatedError(arg.node()->source, "Positional argument after named argument");
        return position;
    }
    named = true;
    auto keyword = arg.as<A::NamedArg>().name();
    auto it = std::ranges::find(params, keyword, name);
    if (it == params.end()) throw LocatedError(arg.node()->source, "Unknown parameter: " + keyword);
    return it - params.begin();
}

// Only group signatures whose leading bindings can all be reconstructed
// from the supplied values. Other generator kinds retain unique names.
static size_t dependentPrefix(A::FunctionDecl fn) {
    auto params = fn.parameters();
    if (params.size() < 2 || (!metaType(params.front().type(), false) && !constrainedBinder(params.front().type())) ||
        std::ranges::none_of(fn.modifiers(), [](auto m) { return m.name() == "comptime"; })) return 0;
    auto key = params.front().name().name();
    size_t prefix = 1;
    std::set<std::string> lengths, used;
    for (size_t i = 0; i < params.size(); ++i) {
        if (params[i].defaultValue()) return 0;
        if (!i) continue;
        auto pattern = params[i].type();
        if (i == prefix && pattern.is<A::NamedType>() && pattern.as<A::NamedType>().name() == "Int") {
            lengths.insert(params[i].name().name());
            ++prefix;
            continue;
        }
        if (pattern.is<A::ArrayType>()) {
            auto array = pattern.as<A::ArrayType>();
            if (!array.size() || !array.size().value().is<A::Identifier>()) return 0;
            used.insert(identifier(array.size().value()));
            pattern = array.element();
        }
        if (!pattern.is<A::NamedType>() || pattern.as<A::NamedType>().name() != key) return 0;
    }
    return prefix < params.size() && used == lengths ? prefix : 0;
}

Translation::Meta Translation::generate(Run& owner, A::FunctionDecl fn,
                                         const std::vector<A::Syntax>& args, bool autoQuote, A::SourceRange site) {
    auto group = owner.dependentOverloads.find(fn.name().name());
    I::Values actual(args.size(), nullptr);
    using Bindings = std::vector<TypeSystem::ParameterBinding>;
    Bindings inferred;
    bool constrained = !fn.parameters().empty() && constrainedBinder(fn.parameters().front().type());
    if (!autoQuote && (constrained || group != owner.dependentOverloads.end())) {
        if (!dependentPrefix(fn)) throw std::invalid_argument("Unsupported constrained compile-time signature: " + fn.name().name());
        auto name = fn.name().name();
        if (args.empty() || std::ranges::any_of(args, [](auto a) { return a.template is<A::NamedArg>(); }))
            throw std::invalid_argument("Expected positional arguments: " + name);
        bool explicitType = denotesType(args.front().as<A::Expr>());
        int best = -1;
        struct Match { Callable rule; Bindings bindings; };
        std::vector<Match> frontier;
        const I::Type* suppliedType = nullptr;
        if (explicitType) {
            auto value = evaluate(args.front().as<A::Expr>());
            if (!value || !std::holds_alternative<const I::Type*>(*value))
                throw std::invalid_argument("Expected concrete Type argument: " + name);
            suppliedType = std::get<const I::Type*>(*value);
        }
        std::vector<A::FunctionDecl> single{fn};
        Translation definition(owner);
        for (auto candidate : group == owner.dependentOverloads.end() ? single : group->second) {
            auto formals = candidate.parameters();
            auto prefix = dependentPrefix(candidate);
            auto start = explicitType ? prefix : 0;
            if (args.size() != formals.size() - prefix + start) continue;
            // Translate each argument once. Only structural mismatches may
            // discard a candidate, never errors evaluating an argument.
            for (size_t i = start; i < args.size(); ++i)
                if (!actual[i]) actual[i] = &expression(args[i].as<A::Expr>());
            Bindings bindings;
            try {
                bindings = TypeSystem::inferParameterPrefix(formals, prefix, builder.types,
                    [&](size_t i) -> const I::Type& { return placeholder(i); },
                    [&](size_t i) -> const I::Type& { return actual[start + i]->type; });
            } catch (const std::invalid_argument&) { continue; }
            auto type = std::get<const I::Type*>(bindings.front());
            // Explicit arguments must agree with the evidence used to check
            // where. Never re-type a literal after selecting an overload.
            if (explicitType) {
                if (suppliedType != type) continue;
                bool matches = true;
                for (size_t i = 1; i < prefix; ++i) {
                    if (!actual[i]) actual[i] = &expression(args[i].as<A::Expr>());
                    auto n = dynamic_cast<const I::IntegerConstant*>(&fold(*actual[i]));
                    if (!n || &n->type != I::builtinType(builder.types, "Int") || n->value < 0 ||
                        uint64_t(n->value) != std::get<uint64_t>(bindings[i])) {
                        matches = false;
                        break;
                    }
                }
                if (!matches) continue;
            }
            Callable rule;
            rule.definingUnit = &owner;
            rule.generic = candidate;
            definition.bindRequirements(rule, formals.front());
            auto& constraints = rule.variables.front().second;
            if (!std::ranges::all_of(constraints, [&](auto& r) { return definition.satisfies(*type, r); }) ||
                !guardsMatch(rule, {type})) continue;
            int score = 0;
            for (size_t i = prefix; i < formals.size(); ++i)
                if (formals[i].type().is<A::ArrayType>()) ++score;
            if (score > best) { frontier.clear(); best = score; }
            if (score == best) frontier.push_back({std::move(rule), std::move(bindings)});
        }
        if (best < 0) throw std::invalid_argument("No matching overload: " + name);
        size_t winner = 0;
        if (frontier.size() > 1) {
            std::vector<CT::Domain> sets;
            for (auto& match : frontier) sets.push_back(overloadDomain(match.rule));
            winner = narrowestDomain(sets);
            if (winner == sets.size()) throw std::invalid_argument("Ambiguous overload: " + name);
        }
        fn = *frontier[winner].rule.generic;
        inferred = std::move(frontier[winner].bindings);
    }
    auto params = fn.parameters();
    std::vector<std::optional<A::Syntax>> supplied(params.size());
    // Defaults and keywords keep normal function call alignment. Only a
    // shorter positional call may infer a contiguous dependent prefix.
    size_t omitted = 0;
    I::Values evidence(params.size(), nullptr);
    if (!inferred.empty()) {
        omitted = params.size() - args.size();
        std::copy(actual.begin(), actual.end(), evidence.begin() + omitted);
    } else if (!autoQuote && !args.empty() && args.size() < params.size() &&
        std::ranges::none_of(args, [](auto arg) { return arg.template is<A::NamedArg>(); }) &&
        std::ranges::none_of(params, [](auto p) { return bool(p.defaultValue()); }) &&
        std::ranges::any_of(params, [](auto p) { return metaType(p.type(), false) || constrainedBinder(p.type()); })) {
        omitted = params.size() - args.size();
        inferred = TypeSystem::inferParameterPrefix(params, omitted, builder.types,
            [&](size_t i) -> const I::Type& { return placeholder(i); },
            [&](size_t i) -> const I::Type& {
                auto& value = expression(args[i].as<A::Expr>());
                evidence[omitted + i] = &value;
                return value.type;
            });
    }
    bool named = false;
    for (size_t i = 0; i < args.size(); ++i) {
        auto arg = args[i];
        auto index = argumentIndex(params, arg, i + omitted, named, [](auto p) { return p.name().name(); });
        if (index >= params.size()) throw std::invalid_argument("Wrong argument count: " + fn.name().name());
        if (supplied[index]) throw std::invalid_argument("Duplicate argument: " + params[index].name().name());
        supplied[index] = arg.is<A::NamedArg>() ? A::Syntax(arg.as<A::NamedArg>().value()) : arg;
    }
    // Resolve annotations and defaults in the defining scope. Explicit
    // expressions and quotations always see the caller's lexical bindings.
    Translation callee(owner);
    auto argument = [&](Translation& frame, size_t i) -> Meta {
        if (i < inferred.size()) {
            if (auto t = std::get_if<const I::Type*>(&inferred[i])) return *t;
            auto length = A::IntLiteral(SyntaxEditor::registry(), std::get<uint64_t>(inferred[i]));
            return frame.checkedMeta(length, params[i].type());
        }
        if (!supplied[i]) return {};
        auto annotation = params[i].type();
        auto arg = *supplied[i];
        if (autoQuote && metaType(annotation, true)) return quote(arg);
        if (constrainedBinder(annotation)) {
            auto value = evaluate(arg.as<A::Expr>());
            if (!value || !CT::typeValue(*value)) throw std::invalid_argument("Expected Type argument");
            return *value;
        }
        const auto* target = frame.metadata(annotation) ? nullptr : &frame.type(annotation);
        try {
            return located(arg, [&]() -> Meta {
                if (!target) return metaInput(arg.as<A::Expr>(), annotation);
                const auto& value = evidence[i] && &evidence[i]->type == target
                    ? *evidence[i] : checkedExpression(arg.as<A::Expr>(), *target);
                if (&value.type != target)
                    throw std::invalid_argument("Scalar argument type mismatch: " + fn.name().name());
                return interpret(value, metaType(fn.result(), false));
            });
        } catch (LocatedError& error) {
            if (error.sourceUnit.empty() && run.module) error.sourceUnit = run.module->name;
            throw;
        }
    };
    return traceGenerator(owner, fn, site, [&] { return callee.executeGenerator(fn, params.size(), argument); });
}

Translation::Meta Translation::invokeGenerator(Run& owner, const std::string& name,
                                               std::vector<Meta> values, A::SourceRange site) {
    return traceGenerator(owner, owner.generators.at(name), site, [&] {
        return Translation(owner).invoke(name, std::move(values));
    });
}

Translation::Meta Translation::traceGenerator(Run& owner, A::FunctionDecl fn, A::SourceRange site,
                                              const std::function<Meta()>& evaluate) {
    if (run.embedded || !site.line) return evaluate();
    try {
        auto result = located(fn.name(), evaluate);
        if (auto tree = std::get_if<SyntaxValue>(&result))
            tree->generation = std::make_shared<Generation>(run.module, site, owner.module,
                                                            fn.name(), tree->generation);
        return result;
    } catch (LocatedError& error) {
        if (error.sourceUnit.empty() && owner.module) error.sourceUnit = owner.module->name;
        Generation(run.module, site, owner.module, fn.name()).describe(error);
        throw;
    }
}

std::optional<Translation::SyntaxValue> Translation::splice(A::SpliceExpr node, const I::ValueExpr*& output) {
    auto expr = node.expression();
    // A generated local with the same name as a generator argument must
    // not shadow that argument inside an antiquotation.
    auto& scope = quoteScope ? *quoteScope : *this;
    if (auto value = scope.evaluate(expr)) {
        if (auto syntax = std::get_if<SyntaxValue>(&*value)) return *syntax;
        if (auto fn = std::get_if<const I::FunctionSymbol*>(&*value))
            output = &context.create<I::FunctionRefExpr>(source(node), **fn);
        else output = scope.runtimeConstant(*value);
        if (!output) throw std::invalid_argument("Splice result has no runtime layout");
    } else {
        if (expr.is<A::Identifier>())
            if (auto arg = std::get_if<Argument>(scope.lookup(identifier(expr))))
                return arg->caller.quote(arg->syntax);
        auto& input = scope.expression(expr);
        output = dynamic_cast<const I::FunctionRefExpr*>(&input);
        if (!output) output = &scope.fold(input, true);
    }
    return {};
}

template<class F>
decltype(auto) Translation::withInsertion(const SyntaxValue& syntax, A::Expr site, F lower) {
    auto at = site.node()->source;
    Insertion trace{context.nextNodeId(), 0, syntax.environment ? syntax.environment->run.module : run.module,
                    run.module, site.is<A::SpliceExpr>() ? at.line : 0, at.column, syntax.generation};
    return trace.lower(context, run.insertions, lower);
}

const I::ValueExpr& Translation::insert(const SyntaxValue& syntax, A::Expr site) {
    if (syntax.literal) return *syntax.literal;
    if (syntax.fragment.is<A::Block>())
        throw std::invalid_argument("Statement syntax requires a statement splice");
    auto& env = *syntax.environment;
    Run::Expansion guard(env.run);
    Translation frame(env.run, &env);
    frame.localOwner = localOwner;
    frame.quoteScope = &env;
    frame.insertionSite = this;
    return withInsertion(syntax, site, [&]() -> const I::ValueExpr& {
        return frame.expression(syntax.fragment.as<A::Expr>());
    });
}


Translation::Run* Translation::generator(const std::string& name, const std::string& qualifier, GeneratorKind kind) const {
    if (qualifier.empty()) {
        if (lookup(name) || run.callables.contains(name)) return nullptr;
        if (auto it = run.generators.find(name); it != run.generators.end()) {
            if (kind == GeneratorKind::Metadata) return metadata(it->second.result()) ? &run : nullptr;
            if (kind == GeneratorKind::Type) return metaType(it->second.result(), false) ? &run : nullptr;
            return syntaxFunction(it->second) ? &run : nullptr;
        }
    }
    auto exports = kind == GeneratorKind::Metadata ? &Run::metadataExports :
                   kind == GeneratorKind::Type ? &Run::typeExports : &Run::syntaxExports;
    if (!std::ranges::any_of(visible.units, [&](const auto& entry) {
        return (entry.second->*exports).contains(name) && visible.accessible(*entry.second, name) &&
               (qualifier.empty() || (visible.qualifiers.contains(qualifier) &&
                visible.qualifiers.at(qualifier).contains(entry.first)));
    })) return nullptr;
    auto label = kind == GeneratorKind::Metadata ? "metadata function" :
                 kind == GeneratorKind::Type ? "type function" : "syntax function";
    return &visible.imported(name, exports, label, qualifier);
}

std::optional<Translation::Meta> Translation::metaConstant(A::ConstDecl decl) {
    auto init = decl.initializer();
    if (decl.type() && metadata(decl.type().value()) && !metaType(decl.type().value(), true) &&
        !metaType(decl.type().value(), false)) return checkedMeta(init, decl.type().value());
    if (!decl.type() && (metaCall(init) || denotesType(init))) return evaluate(init);
    if (decl.type() && metaType(decl.type().value(), false)) {
        auto value = evaluate(init);
        if (!value || !CT::typeValue(*value))
            throw std::invalid_argument("Expected Type initializer: " + decl.name().name());
        return value;
    }
    if (decl.type() ? !metaType(decl.type().value(), true) : !decl.initializer().is<A::QuoteExpr>())
        return {};
    auto value = evaluate(decl.initializer());
    if (!value || !std::holds_alternative<SyntaxValue>(*value))
        throw std::invalid_argument("Expected Syntax initializer: " + decl.name().name());
    return value;
}

// Match the base grammar's ID rule, including its rejected words.
static bool fieldName(const std::string& name) {
    static const std::set<std::string> reserved{
        "return", "if", "else", "while", "for", "do", "until", "break", "continue", "const",
        "let", "operator", "func", "enum", "match", "union", "struct", "namespace", "import",
        "defer", "new", "delete", "null", "true", "false", "macro", "quote"
    };
    auto letter = [](char c) { return c == '_' || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'); };
    return !name.empty() && letter(name.front()) && !reserved.contains(name) &&
           std::ranges::all_of(name, [&](char c) { return letter(c) || (c >= '0' && c <= '9'); });
}

Translation::Fields Translation::appendField(Fields fields, A::CallExpr call) {
    auto args = call.arguments();
    if (args.size() != 2) throw std::invalid_argument("Expected Fields.append(name, type)");
    auto name = dynamic_cast<const I::StringConstant*>(&fold(expression(args.front())));
    if (!name || !fieldName(name->value)) throw std::invalid_argument("Expected a valid field name");
    auto& type = reflectionTarget(args.back());
    if (!fields.tail) fields.tail = std::make_shared<std::vector<Field>>();
    // Forking an older snapshot copies just its visible tail. Linear builds
    // append in amortized constant time without changing previous snapshots.
    if (fields.count != fields.tail->size()) {
        if (fields.count > run.steps) throw std::invalid_argument("Field list copy limit exceeded");
        run.steps -= fields.count;
        auto begin = fields.tail->begin();
        fields.tail = std::make_shared<std::vector<Field>>(begin, begin + fields.count);
    }
    fields.tail->push_back({name->value, &type});
    ++fields.count;
    return fields;
}

bool Translation::runtimeOnly(const I::FunctionSymbol& fn) const {
    return run.runtimeOnly.contains(&fn) || std::ranges::any_of(visible.units, [&](auto& dep) {
        return dep.second->runtimeOnly.contains(&fn);
    });
}

Translation::Meta Translation::buildOperation(CT::FunctionBuilder& draft, A::CallExpr call) {
    chargeIR();
    auto member = call.callee().as<A::MemberExpr>();
    auto op = member.member().name();
    auto args = call.arguments();
    auto at = source(call);
    auto check = [&](size_t count) {
        if (args.size() != count) throw std::invalid_argument("Wrong argument count for FunctionBuilder." + op);
    };
    auto operand = [&](size_t index) -> const I::ValueExpr& {
        auto value = evaluate(args.at(index));
        auto node = value ? std::get_if<CT::Node>(&*value) : nullptr;
        auto item = node ? dynamic_cast<const I::ValueExpr*>(node->value) : nullptr;
        if (!item) throw std::invalid_argument("Expected IR value in FunctionBuilder." + op);
        return *item;
    };
    if (op == "build") {
        check(0);
        if (!draft.completed) throw std::invalid_argument("FunctionBuilder requires a return");
        return CT::Node{draft.completed};
    }
    if (draft.completed) throw std::invalid_argument("FunctionBuilder already completed");
    if (op == "parameter") {
        check(1);
        auto& type = reflectionTarget(args[0]);
        auto& param = context.create<I::ParameterSymbol>(at, "arg" + std::to_string(draft.parameters.size()),
                                                         type, false, draft.scope);
        draft.parameters.push_back(&param);
        return CT::Node{&builder.load(context.create<I::ParameterRefExpr>(at, param))};
    }
    if (op == "constant") {
        check(1);
        return CT::Node{&fold(expression(args[0]))};
    }
    if (op == "local") {
        check(1);
        auto& init = operand(0);
        Translation site(run, this);
        site.localOwner = draft.scope;
        site.builder.setSource(at);
        if (managed(init.type) && !draft.regions.empty())
            throw std::invalid_argument("Managed builder locals require function scope");
        auto& initial = managed(init.type) ? site.notifyBinding(site.own(init), Event::Created) : init;
        auto& tmp = context.create<I::LocalSymbol>(at, "$local" + std::to_string(draft.statements.size()),
                                                  init.type, true, draft.scope);
        draft.statements.push_back(&context.create<I::VariableDeclStmt>(at, tmp, &initial));
        return CT::Node{&builder.load(builder.local(tmp))};
    }
    if (op == "store") {
        check(2);
        auto load = dynamic_cast<const I::LoadExpr*>(&operand(0));
        auto ref = load ? dynamic_cast<const I::LocalRefExpr*>(&load->place) : nullptr;
        if (!ref || ref->variable.owner != draft.scope)
            throw std::invalid_argument("Expected local in this FunctionBuilder");
        if (managed(ref->type)) throw std::invalid_argument("Cannot overwrite a managed builder local");
        auto& stmt = context.create<I::ExprStmt>(at, builder.assign(*ref, operand(1)));
        draft.statements.push_back(&stmt);
        return CT::Node{&stmt};
    }
    if (op == "loop" || op == "branch") {
        check(1);
        auto& condition = operand(0);
        if (condition.type.kind != I::TypeKind::Bool) throw std::invalid_argument("Expected Bool condition");
        auto label = op == "loop" ? &context.create<I::LabelSymbol>(at, "$loop", draft.scope) : nullptr;
        draft.regions.push_back({&condition, label, std::exchange(draft.statements, {})});
        return CT::Node{&condition};
    }
    if (op == "end") {
        check(0);
        if (draft.regions.empty()) throw std::invalid_argument("No open FunctionBuilder region");
        auto region = std::move(draft.regions.back());
        draft.regions.pop_back();
        auto& block = context.create<I::BlockStmt>(at, std::move(draft.statements));
        draft.statements = std::move(region.outer);
        const I::Stmt* stmt;
        if (region.loop) stmt = &context.create<I::WhileStmt>(at, *region.loop, *region.condition, block);
        else stmt = &context.create<I::IfStmt>(at, *region.condition, block, nullptr);
        draft.statements.push_back(stmt);
        return CT::Node{stmt};
    }
    if (op == "convert") {
        check(2);
        auto& value = operand(0);
        return CT::Node{&builder.numericCast(value, reflectionTarget(args[1]))};
    }
    if (op == "getField" || op == "index") {
        check(2);
        auto load = dynamic_cast<const I::LoadExpr*>(&operand(0));
        if (!load) throw std::invalid_argument("Expected an addressable IR operand");
        if (op == "index") return CT::Node{&builder.load(builder.index(load->place, operand(1)))};
        auto key = dynamic_cast<const I::StringConstant*>(&fold(expression(args[1])));
        if (!key) throw std::invalid_argument("Expected field name");
        return CT::Node{&builder.load(builder.field(load->place, key->value))};
    }
    if (op == "unary") {
        check(2);
        auto token = dynamic_cast<const I::StringConstant*>(&fold(expression(args[0])));
        auto& arg = operand(1);
        if (token && token->value == "!" && arg.type.kind == I::TypeKind::Bool)
            return CT::Node{&context.create<I::UnaryExpr>(at, arg.type, I::UnaryOp::Not, arg)};
        if (token && token->value == "-" && (arg.type.kind == I::TypeKind::Integer || arg.type.kind == I::TypeKind::Float))
            return CT::Node{&context.create<I::UnaryExpr>(at, arg.type, I::UnaryOp::Negate, arg)};
        throw std::invalid_argument("Unsupported FunctionBuilder unary operation");
    }
    if (op == "binary") {
        check(3);
        auto token = dynamic_cast<const I::StringConstant*>(&fold(expression(args[0])));
        if (!token) throw std::invalid_argument("Expected binary operation");
        auto& lhs = operand(1);
        auto& rhs = operand(2);
        if (arithmetic.contains(token->value))
            return CT::Node{&builder.binary(arithmetic.at(token->value), lhs, rhs)};
        static const std::map<std::string, I::CompareOp> comparisons{
            {"<", I::CompareOp::Less}, {">", I::CompareOp::Greater}, {"==", I::CompareOp::Equal},
            {"<=", I::CompareOp::LessEqual}, {">=", I::CompareOp::GreaterEqual}, {"!=", I::CompareOp::NotEqual}};
        if (!comparisons.contains(token->value) || &lhs.type != &rhs.type || lhs.type.kind != I::TypeKind::Integer)
            throw std::invalid_argument("Unsupported FunctionBuilder comparison");
        return CT::Node{&context.create<I::CompareExpr>(at, builder.types.primitive(I::TypeKind::Bool),
                                                       comparisons.at(token->value), lhs, rhs)};
    }
    if (op == "call" || op == "inline") {
        if (args.empty()) throw std::invalid_argument("Expected a function target");
        const I::FunctionDecl* definition = nullptr;
        I::Values captures;
        const I::ValueExpr* known = nullptr;
        if (op == "inline" && args[0].is<A::Identifier>()) {
            if (auto binding = constant(identifier(args[0]))) known = runtimeConstant(*binding);
        }
        I::Values inputs;
        std::vector<size_t> order;
        for (size_t i = 1; i < args.size(); ++i) {
            inputs.push_back(&operand(i));
            order.push_back(i - 1);
        }
        if (known || (op == "inline" && args[0].is<A::CallExpr>())) {
            auto& target = known ? *known : fold(expression(args[0]));
            if (auto closure = dynamic_cast<const I::ClosureExpr*>(&target)) {
                definition = &resolveBody(closure->function, false);
                captures = closure->elements;
            } else if (auto ref = dynamic_cast<const I::FunctionRefExpr*>(&target)) {
                definition = &resolveBody(ref->function, false);
            } else throw std::invalid_argument("inline expects a compile-time function value");
        } else {
            auto choices = args[0].is<A::Identifier>() && constant(identifier(args[0]))
                ? Candidates{} : lookupCallee(args[0]);
            Callable projected;
            if (choices.size() == 1 && choices.front()->parameter) {
                auto& target = *choices.front();
                projected = runtimePattern(target);
                if (target.definingUnit->sources.contains(target.function)) {
                    projected.generic = target.definingUnit->sources.at(target.function);
                    projected.parameter = nullptr;
                }
                choices = {&projected};
            }
            if (choices.size() == 1 && (choices.front()->generic || choices.front()->parameter) && !choices.front()->comptime) {
                // The operands are already typed. Reuse the ordinary constraint
                // solver without evaluating their builder syntax a second time.
                std::vector<Actual> actual;
                for (size_t i = 0; i < inputs.size(); ++i)
                    actual.push_back({{}, args[i + 1], nullptr, &inputs[i]->type, inputs[i]});
                auto name = projected.parameter ? projected.function->name : choices.front()->generic->name().name();
                auto selected = selectOverload(choices, actual, nullptr, name);
                if (!selected.best) overloadError(name, choices, actual, false, &selected.failure);
                if (projected.parameter) {
                    definition = &concreteIR(*projected.function, *selected.bindings.at(0));
                } else {
                    auto& symbol = specialize(*selected.best, selected.bindings);
                    definition = &Translation(*selected.best->definingUnit).resolveBody(symbol, false);
                }
            } else {
                definition = &dynamic_cast<const I::FunctionDecl&>(*irFunction(args[0]).value);
            }
        }
        auto& fn = *definition;
        // Bind owned temporaries in the draft frame. Their cleanup runs after
        // result evaluation, including when the callee exits an inner loop.
        Translation site(run, this);
        site.localOwner = draft.scope;
        site.builder.setSource(at);
        auto& result = site.bindArguments(std::move(inputs), order, nullptr,
            [&](I::Values bound) -> const I::ValueExpr& {
                auto& call = site.builder.call(fn.function, bound);
                if (op == "call") return call;
                draft.runtimeOnly |= runtimeOnly(fn.function);
                I::walk(fn, [&](const auto&) { chargeIR(); });
                return I::inlineFunction(context, site.builder, fn, *draft.scope, bound, captures, at);
            });
        return CT::Node{&result};
    }
    if (op == "emit") {
        check(1);
        auto& value = operand(0);
        if (managed(value.type, Event::Exit) && !dynamic_cast<const I::LoadExpr*>(&value)) {
            auto& tmp = context.create<I::LocalSymbol>(at, "$discard", value.type, false, draft.scope);
            auto& decl = context.create<I::VariableDeclStmt>(at, tmp, &value);
            Translation site(run, this);
            site.localOwner = draft.scope;
            site.builder.setSource(at);
            auto& drop = site.lifetime(site.builder.local(tmp), Event::Exit);
            auto& block = context.create<I::BlockStmt>(at, I::Statements{&decl, &drop});
            draft.statements.push_back(&block);
            return CT::Node{&block};
        }
        auto& stmt = context.create<I::ExprStmt>(at, value);
        draft.statements.push_back(&stmt);
        return CT::Node{&stmt};
    }
    if (op == "ret") {
        if (!draft.regions.empty()) throw std::invalid_argument("Unclosed FunctionBuilder region");
        check(draft.result->kind == I::TypeKind::Void ? 0 : 1);
        Translation site(run, this);
        site.localOwner = draft.scope;
        site.builder.setSource(at);
        auto result = args.empty() ? nullptr : &operand(0);
        auto load = dynamic_cast<const I::LoadExpr*>(result);
        auto returned = load ? dynamic_cast<const I::LocalRefExpr*>(&load->place) : nullptr;
        I::Cleanups actions;
        bool moved = false;
        for (auto stmt : std::views::reverse(draft.statements)) {
            auto decl = dynamic_cast<const I::VariableDeclStmt*>(stmt);
            if (!decl || !managed(decl->variable.type)) continue;
            if (returned && &returned->variable == &decl->variable) {
                moved = true;
            } else if (managed(decl->variable.type, Event::Exit)) {
                actions.push_back(&site.cleanup(site.lifetime(site.builder.local(decl->variable), Event::Exit)));
            }
        }
        if (result) result = moved ? &site.notifyBinding(*result, Event::Moved) : &site.own(*result);
        I::Types types;
        for (auto p : draft.parameters) types.push_back(&p->type);
        auto cc = aggregate(draft.result) || std::ranges::any_of(types, aggregate)
            ? I::Convention::Elite : I::Convention::C;
        auto& sig = builder.types.function(std::move(types), *draft.result, cc);
        auto& fn = context.create<I::FunctionSymbol>(at, draft.scope->name, sig, run.module, draft.scope);
        draft.statements.push_back(&context.create<I::ReturnStmt>(at, fn, result, std::move(actions)));
        auto& body = context.create<I::BlockStmt>(at, draft.statements);
        auto& decl = context.create<I::FunctionDecl>(at, fn, draft.parameters, &body, false);
        I::verify(decl);
        if (draft.runtimeOnly) run.runtimeOnly.insert(&fn);
        draft.completed = &decl;
        return CT::Node{&decl};
    }
    throw std::invalid_argument("Unknown FunctionBuilder operation: " + op);
}

std::optional<Translation::Meta> Translation::evaluate(A::Expr expr) {
    if ((expr.is<A::UnaryExpr>() || expr.is<A::BinaryExpr>()) && denotesType(expr)) {
        auto operand = [&](A::Expr e) {
            auto v = evaluate(e);
            if (!v) throw std::invalid_argument("Expected a compile-time Type operand");
            return CT::TypeDomain::operand(*v);
        };
        if (expr.is<A::UnaryExpr>())
            return CT::TypeDomain::combine("~", operand(expr.as<A::UnaryExpr>().operand()));
        auto b = expr.as<A::BinaryExpr>();
        auto left = operand(b.left());
        return CT::TypeDomain::combine(b.op(), left, operand(b.right()));
    }
    if (expr.is<A::TypeLiteral>()) return &type(expr.as<A::TypeLiteral>().type());
    if (auto reflected = reflect(expr)) return reflected;
    if (expr.is<A::CallExpr>() && expr.as<A::CallExpr>().callee().is<A::MemberExpr>()) {
        auto call = expr.as<A::CallExpr>();
        auto member = call.callee().as<A::MemberExpr>();
        auto base = member.object();
        auto binding = base.is<A::Identifier>() ? constant(identifier(base)) : nullptr;
        if (auto handle = binding ? std::get_if<CT::BuilderRef>(binding) : nullptr) {
            return buildOperation(**handle, call);
        }
    }
    if (expr.is<A::Identifier>()) {
        auto name = identifier(expr);
        if (auto value = constant(name)) {
            if (std::holds_alternative<const I::ValueExpr*>(*value)) return {};
            return *value;
        }
        if (lookup(name)) return {};
        if (auto type = namedType(name)) return type;
        if (CT::TypeDomain::builtin(name) && !shadowsBuiltin(name))
            return std::make_shared<const CT::TypeDomain>(name);
    }
    if (expr.is<A::QuoteExpr>()) return quote(expr.as<A::QuoteExpr>().fragment());
    if (expr.is<A::CallExpr>()) {
        auto call = expr.as<A::CallExpr>();
        std::string family;
        if (auto unit = recordFamily(call.callee(), family); unit && denotesType(expr)) {
            I::Types args;
            for (auto arg : call.arguments()) args.push_back(&reflectionTarget(arg));
            return instantiateRecord(*unit, family, args, expr).record;
        }
        std::string name, qualifier;
        Run* owner = &run;
        if (call.callee().is<A::Identifier>()) {
            name = identifier(call.callee());
            if (lookup(name)) return {};
            if (auto record = run.metaRecords.find(name); record != run.metaRecords.end())
                return constructMeta(record->second, call);
            if ((name == "irNewFunction" || name == "irOf" || name == "functionOf" || name == "irConstant") && !shadowsBuiltin(name)) {
                auto args = call.arguments();
                if (args.size() != 1) throw std::invalid_argument(name + " expects one argument");
                if (name == "irNewFunction") {
                    auto draft = std::make_shared<CT::FunctionBuilder>();
                    draft->scope = &context.create<I::LambdaScope>(source(call),
                        "$draft" + std::to_string(run.serial++), run.module);
                    draft->result = &reflectionTarget(args.front());
                    return draft;
                }
                if (name == "irOf") return irFunction(args.front());
                if (name == "functionOf") {
                    auto value = evaluate(args.front());
                    auto info = value ? std::get_if<Pack>(&*value) : nullptr;
                    auto node = value ? std::get_if<CT::Node>(&*value) : nullptr;
                    if (info && (*info)->fields.contains("node"))
                        node = std::get_if<CT::Node>(&(*info)->items.at((*info)->fields.at("node")));
                    auto fn = node ? dynamic_cast<const I::FunctionDecl*>(node->value) : nullptr;
                    if (!fn) throw std::invalid_argument("functionOf expects a function node");
                    if (auto hit = run.materializedFunctions.find(fn); hit != run.materializedFunctions.end())
                        return hit->second;
                    auto& symbol = context.create<I::FunctionSymbol>(source(call),
                        "$generated" + std::to_string(run.serial++), fn->function.signature, run.module);
                    I::walk(*fn, [&](const auto&) { chargeIR(); });
                    auto& decl = I::cloneFunction(context, *fn, symbol);
                    if (!run.ownershipProvider.empty()) checkOwnership(*decl.body);
                    run.generated.push_back(&decl);
                    run.definitions.emplace(&symbol, &decl);
                    if (runtimeOnly(fn->function)) run.runtimeOnly.insert(&symbol);
                    run.materializedFunctions.emplace(fn, &symbol);
                    return &symbol;
                }
                auto& result = fold(expression(args.front()));
                if (!dynamic_cast<const I::ConstantExpr*>(&result))
                    throw std::invalid_argument("irConstant expects a scalar constant");
                return CT::Node{&result};
            }
            if (name == "recordOf" && !shadowsBuiltin(name)) {
                auto args = call.arguments();
                Run::ShapeKey key;
                I::Types types;
                auto add = [&](const std::string& label, const I::Type& type) {
                    if (!fieldName(label)) throw std::invalid_argument("recordOf expects a valid field name");
                    if (type.kind == I::TypeKind::Reference || type.kind == I::TypeKind::Parameter)
                        throw std::invalid_argument("Expected a concrete field type: " + label);
                    key.emplace_back(label, type.id);
                    types.push_back(&type);
                };
                if (args.size() == 1) {
                    auto value = evaluate(args.front());
                    auto list = value ? std::get_if<Fields>(&*value) : nullptr;
                    if (!list || !list->size()) throw std::invalid_argument("recordOf expects nonempty Fields");
                    auto count = list->size();
                    if (count > run.steps) throw std::invalid_argument("Record field limit exceeded");
                    run.steps -= count;
                    for (size_t i = 0; i < count; ++i) {
                        auto field = list->at(i);
                        add(field.name, *field.type);
                    }
                } else {
                    if (args.empty() || args.size() % 2)
                        throw std::invalid_argument("recordOf expects field name and type pairs");
                    for (size_t i = 0; i < args.size(); i += 2) {
                        auto text = dynamic_cast<const I::StringConstant*>(&fold(expression(args[i])));
                        if (!text) throw std::invalid_argument("recordOf expects a valid field name");
                        add(text->value, reflectionTarget(args[i + 1]));
                    }
                }
                if (auto it = run.shapes.find(key); it != run.shapes.end()) return it->second;
                auto at = source(call);
                auto& symbol = context.create<I::TypeSymbol>(at, "$record$" + std::to_string(run.serial++), run.module);
                auto& record = builder.types.record(symbol);
                std::vector<const I::FieldSymbol*> fields;
                for (size_t i = 0; i < types.size(); ++i)
                    fields.push_back(&context.create<I::FieldSymbol>(source(args[args.size() == 1 ? 0 : 2 * i]), key[i].first, *types[i], true, &symbol));
                auto& decl = context.create<I::StructDecl>(at, symbol, std::move(fields));
                builder.types.define(decl);
                run.registerShape(std::move(key), record, decl);
                run.generated.push_back(&decl);
                if (run.layoutsReady) checkLayout(record);
                else run.pendingLayouts.emplace_back(call, &record);
                return &record;
            }
            if (run.embedded && (name == "syntaxIdentifier" || name == "syntaxFresh")) {
                auto args = call.arguments();
                if (args.size() != 1) throw std::invalid_argument("Expected one identifier spelling");
                auto text = dynamic_cast<const I::StringConstant*>(&fold(expression(args.front())));
                if (!text || text->value.empty()) throw std::invalid_argument("Expected a nonempty identifier");
                auto spelling = text->value;
                if (name == "syntaxFresh") spelling = "$" + spelling + "$" + std::to_string(run.serial++);
                return quote(A::Identifier(SyntaxEditor::registry(), spelling));
            }
            if (name == "syntaxError" && !shadowsBuiltin(name)) {
                auto args = call.arguments();
                if (args.size() != 1) throw std::invalid_argument("syntaxError expects one message");
                auto message = dynamic_cast<const I::StringConstant*>(&fold(expression(args.front())));
                if (!message) throw std::invalid_argument("syntaxError expects a constant String");
                if (!run.embedded) throw LocatedError(call.node()->source, message->value);
                throw std::invalid_argument(message->value);
            }
            if (name == "literal" && !shadowsBuiltin(name)) {
                auto args = call.arguments();
                if (args.size() != 1) throw std::invalid_argument("literal expects one argument");
                return literal(args.front());
            }
            if (name != "Fn" && !run.generators.contains(name)) owner = generator(name);
        } else if (call.callee().is<A::MemberExpr>()) {
            auto root = call.callee().as<A::MemberExpr>().object();
            while (root.is<A::MemberExpr>()) root = root.as<A::MemberExpr>().object();
            if (!root.is<A::Identifier>() || lookup(identifier(root))) return {};
            std::tie(qualifier, name) = qualifiedName(call.callee().as<A::MemberExpr>());
            owner = generator(name, qualifier);
        } else return {};
        if (!owner) owner = generator(name, qualifier, GeneratorKind::Metadata);
        if (!owner) return {};
        if (auto fn = owner->generators.find(name); fn != owner->generators.end() &&
            Translation(*owner).metadataFunction(fn->second)) {
            auto args = call.arguments();
            return generate(*owner, fn->second, {args.begin(), args.end()}, false, call.node()->source);
        }
        std::vector<Meta> values;
        for (auto arg : call.arguments()) {
            auto value = evaluate(arg);
            if (!value) throw std::invalid_argument("Expected compile-time argument to " + name);
            values.push_back(*value);
        }
        return invoke(name, std::move(values));
    }
    return {};
}

void Translation::chargeIR() {
    if (!run.steps) throw std::invalid_argument("Compile-time IR inspection limit exceeded");
    --run.steps;
}

CT::Node Translation::irFunction(A::Expr target) {
    if (target.is<A::Identifier>()) {
        if (auto value = constant(identifier(target)))
            if (auto fn = std::get_if<const I::FunctionSymbol*>(&*value))
                return CT::Node{&resolveBody(**fn, false)};
    }
    if (!target.is<A::Identifier>() && !target.is<A::MemberExpr>())
        throw std::invalid_argument("irOf expects a named function");
    auto choices = lookupCallee(target);
    if (choices.size() != 1) throw std::invalid_argument("irOf requires an unambiguous function");
    const auto& entry = *choices.front();
    auto symbol = entry.function;
    auto owner = entry.definingUnit;
    if (!symbol || !owner || entry.comptime || !entry.staticParameters.empty() || entry.generic)
        throw std::invalid_argument("irOf expects a concrete runtime function");
    const I::FunctionDecl* decl = nullptr;
    if (auto it = owner->definitions.find(symbol); it != owner->definitions.end()) {
        decl = it->second;
        if (!decl) throw std::invalid_argument("Cyclic IR inspection: " + symbol->name);
    } else if (auto src = owner->sources.find(symbol); src != owner->sources.end()) {
        if (!owner->layoutsReady) throw std::invalid_argument("irOf requires completed module signatures");
        Run::Expansion guard(*owner);
        decl = Translation(*owner).define(src->second, *symbol);
    }
    if (!decl) throw std::invalid_argument("No runtime IR for " + symbol->name);
    I::verify(*decl);
    return {decl, [owner](const I::FunctionSymbol& fn) -> const I::FunctionDecl& {
        return Translation(*owner).resolveBody(fn, false);
    }};
}

const I::ValueExpr* Translation::runtimeConstant(const Meta& value) {
    if (auto leaf = std::get_if<const I::ValueExpr*>(&value)) return *leaf;
    if (auto data = std::get_if<Pack>(&value); data && (*data)->runtimeType)
        return &emitConstant(context, builder.source(), *(*data)->runtimeType, value, run.steps);
    return nullptr;
}

const I::ValueExpr& Translation::fold(const I::ValueExpr& expr, bool staged) {
    auto value = interpret(expr, staged);
    if (auto result = runtimeConstant(value)) return *result;
    throw std::invalid_argument("Compile-time result has no runtime layout");
}

const I::FunctionDecl& Translation::resolveBody(const I::FunctionSymbol& fn, bool interpretingCall) {
    auto checkStage = [&](const Run& unit) {
        if (interpretingCall && unit.runtimeOnly.contains(&fn))
            throw std::invalid_argument("Cannot execute @runtime function at compile time: " + fn.name);
    };
    checkStage(run);
    if (auto it = run.definitions.find(&fn); it != run.definitions.end()) {
        if (!it->second) throw std::invalid_argument("Cyclic compile-time dependency: " + fn.name);
        return *it->second;
    }
    Run* owner = &run;
    // Nested compile-time calls can reach private dependencies of a
    // direct import. Follow symbol ownership without exporting their names.
    std::set<Run*> visited;
    auto findOwner = [&](auto& visit, const Imports& imports) -> Run* {
        for (auto& [path, dep] : imports.units) {
            if (dep->module == fn.owner) return dep;
            if (visited.insert(dep).second)
                if (auto found = visit(visit, dep->fileImports)) return found;
        }
        return nullptr;
    };
    if (auto found = findOwner(findOwner, visible)) owner = found;
    checkStage(*owner);
    if (auto found = owner->definitions.find(&fn); found != owner->definitions.end()) {
        if (!found->second) throw std::invalid_argument("Cyclic compile-time dependency: " + fn.name);
        return *found->second;
    }
    if (auto it = owner->sources.find(&fn); it != owner->sources.end()) {
        Translation compiler(*owner);
        compiler.interpreting = interpretingCall;
        return *compiler.define(it->second, fn);
    }
    throw std::invalid_argument("No compile-time body for " + fn.name);
}

const I::FunctionDecl& Translation::concreteIR(const I::FunctionSymbol& fn, const I::Type& type) {
    checkRuntimeType(type);
    auto& instance = run.builderInstances[{&fn, &type}];
    if (!instance) {
        auto& original = resolveBody(fn, false);
        instance = &specializeIRTarget(context, original, type, *run.module, run.serial);
        run.generated.push_back(instance);
        run.definitions.emplace(&instance->function, instance);
        if (runtimeOnly(fn)) run.runtimeOnly.insert(&instance->function);
    }
    return *instance;
}

Translation::Meta Translation::interpret(const I::ValueExpr& expr, bool staged) {
    if ((expr.type.kind == I::TypeKind::Struct || expr.type.kind == I::TypeKind::Array) && managed(expr.type))
        throw std::invalid_argument("Compile-time result requires runtime lifecycle handlers");
    auto result = evaluateValue(expr, [&](const I::FunctionSymbol& fn) -> const I::FunctionDecl& {
        return resolveBody(fn, true);
    }, run.steps, run.depth, staged, nullptr,
    [&](const I::FunctionSymbol& fn, const I::Type& type) -> const I::FunctionDecl& {
        return concreteIR(fn, type);
    });
    // Keep aggregates in the evaluator until a runtime expression needs IR.
    if (std::holds_alternative<Pack>(result)) return result;
    return &emitConstant(context, builder.source(), expr.type, result, run.steps);
}

const I::ValueExpr& Translation::foldConstant(A::ConstDecl decl) {
    if (run.depth >= 64) throw std::invalid_argument("Compile-time dependency limit");
    ++run.depth;
    struct Guard { unsigned& depth; ~Guard() { --depth; } } guard{run.depth};
    auto target = decl.type() ? &type(decl.type().value()) : nullptr;
    auto init = decl.initializer();
    auto previous = std::exchange(interpreting, true);
    const auto& input = target ? checkedExpression(init, *target) : expression(init);
    interpreting = previous;
    const auto& value = fold(input);
    if (target && target != &value.type)
        throw std::invalid_argument("Constant type mismatch: " + decl.name().name());
    return value;
}

bool Translation::bindConstant(A::VarDecl decl) {
    if (!decl.initializer()) return false;
    if (decl.type() && metadata(decl.type().value()) && !metaType(decl.type().value(), true) &&
        !metaType(decl.type().value(), false)) {
        auto value = checkedMeta(decl.initializer().value(), decl.type().value());
        if (!symbols.emplace(decl.name().name(), value).second) throw std::invalid_argument("Duplicate variable");
        return true;
    }
    auto value = evaluate(decl.initializer().value());
    if (!value) return false;
    auto name = decl.name().name();
    bool annotated = decl.type() && !(inference() && decl.type().value().is<A::NamedType>() &&
        decl.type().value().as<A::NamedType>().name() == "_");
    if (auto data = std::get_if<Pack>(&*value); data && (*data)->runtimeType) {
        if (annotated && &type(decl.type().value()) != (*data)->runtimeType)
            throw std::invalid_argument("Aggregate binding type mismatch: " + name);
    } else if (auto constant = std::get_if<const I::ValueExpr*>(&*value)) {
        if (annotated && &type(decl.type().value()) != &(*constant)->type)
            throw std::invalid_argument("Reflection result type mismatch: " + name);
    } else if (auto fn = std::get_if<const I::FunctionSymbol*>(&*value)) {
        if (annotated && &type(decl.type().value()) != &(*fn)->signature)
            throw std::invalid_argument("Function binding signature mismatch: " + name);
    } else if (annotated && !matchesMeta(decl.type().value(), *value))
        throw std::invalid_argument("Compile-time binding type mismatch: " + name);
    if (!symbols.emplace(name, *value).second)
        throw std::invalid_argument("Duplicate variable: " + name);
    return true;
}

const I::Type& Translation::completeType(A::TypeExpr syntax, const I::Type* evidence) {
    auto mismatch = [&] {
        return LocatedError(syntax.node()->source, "Partial type mismatch: got " + I::typeName(*evidence));
    };
    if (!hasHole(syntax)) {
        if (&type(syntax) != evidence) throw mismatch();
        return *evidence;
    }
    if (syntax.is<A::NamedType>()) return *evidence;
    if (syntax.is<A::ConstType>()) return completeType(syntax.as<A::ConstType>().base(), evidence);
    if (syntax.is<A::PointerType>()) {
        auto pointer = dynamic_cast<const I::PointerType*>(evidence);
        auto base = syntax.as<A::PointerType>().base();
        if (!pointer || pointer->writable == base.is<A::ConstType>()) throw mismatch();
        completeType(base, &pointer->element);
    } else if (syntax.is<A::ArrayType>() || syntax.is<A::RectArrayType>()) {
        if (auto heap = dynamic_cast<const I::HeapArrayType*>(evidence)) {
            if (!syntax.is<A::ArrayType>() || syntax.as<A::ArrayType>().size() || heap->rank != 1)
                throw mismatch();
            completeType(syntax.as<A::ArrayType>().element(), &heap->element);
        } else {
            auto array = dynamic_cast<const I::ArrayType*>(evidence);
            if (!array) throw mismatch();
            if (syntax.is<A::ArrayType>()) {
                auto size = syntax.as<A::ArrayType>().size();
                if (!size || array->shape.size() != 1) throw mismatch();
                auto n = dynamic_cast<const I::IntegerConstant*>(&fold(expression(size.value())));
                if (!n || n->value < 0 || uint64_t(n->value) != array->length) throw mismatch();
                completeType(syntax.as<A::ArrayType>().element(), &array->element);
            } else {
                auto rect = syntax.as<A::RectArrayType>();
                auto dims = rect.remaining();
                dims.insert(dims.begin(), rect.first());
                if (dims.size() != array->shape.size()) throw mismatch();
                for (size_t i = 0; i < dims.size(); ++i) {
                    auto length = dynamic_cast<const I::IntegerConstant*>(&fold(expression(dims[i])));
                    if (!length || length->value < 0 || uint64_t(length->value) != array->shape[i]) throw mismatch();
                }
                completeType(rect.element(), &array->element);
            }
        }
    } else {
        auto app = syntax.as<A::ApplyType>();
        auto path = app.name();
        auto dot = path.rfind('.');
        auto family = path.substr(dot + 1);
        I::Types actual;
        if (path == "Fn" || path == "CFn") {
            auto fn = dynamic_cast<const I::FunctionType*>(evidence);
            if (!fn || (path == "CFn") != (fn->convention == I::Convention::CPointer)) throw mismatch();
            actual = fn->parameters;
            actual.push_back(&fn->result);
        } else {
            auto owner = recordFamily(family, dot == std::string::npos ? "" : path.substr(0, dot));
            if (!owner) throw mismatch();
            auto it = owner->recordArguments.find(evidence);
            if (it == owner->recordArguments.end() || it->second.first != family) throw mismatch();
            actual = it->second.second;
        }
        auto parts = app.arguments();
        if (parts.size() != actual.size()) throw mismatch();
        for (size_t i = 0; i < parts.size(); ++i) completeType(parts[i], actual[i]);
    }
    return *evidence;
}

const I::Type& Translation::type(A::TypeExpr syntax) {
    if (syntax.is<A::RefType>()) {
        auto ref = syntax.as<A::RefType>();
        return builder.types.pointer(type(ref.base()), ref.mode() == "mut ref");
    }
    if (syntax.is<A::PointerType>()) {
        auto base = syntax.as<A::PointerType>().base();
        bool writable = !base.is<A::ConstType>();
        if (!writable) base = base.as<A::ConstType>().base();
        return builder.types.pointer(type(base), writable);
    }
    if (syntax.is<A::RectArrayType>()) {
        auto array = syntax.as<A::RectArrayType>();
        auto dimensions = array.remaining();
        dimensions.insert(dimensions.begin(), array.first());
        I::Shape shape;
        for (auto dim : dimensions) {
            auto length = dynamic_cast<const I::IntegerConstant*>(&fold(expression(dim)));
            if (!length || length->value < 0)
                throw std::invalid_argument("Expected a non-negative fixed array length");
            shape.push_back(length->value);
        }
        return builder.types.array(type(array.element()), std::move(shape));
    }
    if (syntax.is<A::ArrayType>()) {
        auto array = syntax.as<A::ArrayType>();
        auto size = array.size();
        if (!size) return builder.types.heapArray(type(array.element()), 1);
        auto length = dynamic_cast<const I::IntegerConstant*>(&fold(expression(size.value())));
        if (!length || length->value < 0)
            throw std::invalid_argument("Expected a non-negative fixed array length");
        return builder.types.array(type(array.element()), length->value);
    }
    if (syntax.is<A::FunctionType>()) {
        auto fn = syntax.as<A::FunctionType>();
        I::Types args;
        for (auto p : fn.parameters()) args.push_back(&type(p));
        return builder.types.function(std::move(args), type(fn.result()));
    }
    if (syntax.is<A::ApplyType>()) {
        auto call = syntax.as<A::ApplyType>();
        auto path = call.name();
        auto dot = path.rfind('.');
        auto local = path.substr(dot + 1);
        if (auto unit = recordFamily(local, dot == std::string::npos ? "" : path.substr(0, dot))) {
            I::Types args;
            for (auto arg : call.arguments()) args.push_back(&type(arg));
            return *instantiateRecord(*unit, local, args, syntax).record;
        }
        std::vector<Meta> args;
        for (auto arg : call.arguments()) {
            if (arg.is<A::ValueArgument>()) {
                args.emplace_back(&fold(expression(arg.as<A::ValueArgument>().expression())));
                continue;
            }
            if (arg.is<A::NamedType>()) {
                auto token = arg.as<A::NamedType>().name();
                if (!token.empty() && token.front() >= '0' && token.front() <= '9') {
                    int32_t n;
                    auto end = token.data() + token.size();
                    auto parsed = std::from_chars(token.data(), end, n);
                    if (parsed.ec != std::errc{} || parsed.ptr != end)
                        throw std::invalid_argument("Invalid Int type argument: " + token);
                    args.emplace_back(&builder.integer(builder.types.integer(32), n));
                    continue;
                }
                if (auto value = constant(token)) {
                    args.push_back(*value);
                    continue;
                }
            }
            args.emplace_back(&type(arg));
        }
        auto owner = generator(local, dot == std::string::npos ? "" : path.substr(0, dot), GeneratorKind::Type);
        auto value = owner ? Translation(*owner).invoke(local, std::move(args))
                           : invoke(call.name(), std::move(args));
        if (auto t = std::get_if<const I::Type*>(&value)) return **t;
        throw std::invalid_argument("Expected a type from " + call.name());
    }
    auto name = syntax.as<A::NamedType>().name();
    if (parameter && name == parameter->symbol.name) {
        auto binding = lookup(name);
        auto symbol = binding ? std::get_if<const I::VariableSymbol*>(binding) : nullptr;
        if (symbol && *symbol == descriptor) return refinement ? *refinement : *parameter;
    }
    if (auto result = namedType(name)) return *result;
    return located(syntax, [&]() -> const I::Type& {
        auto separator = name.rfind('.');
        if (separator == std::string::npos)
            return *visible.imported(name, &Run::namedTypes, "type").namedTypes.at(name);
        auto path = name.substr(0, separator);
        auto local = name.substr(separator + 1);
        return *visible.imported(local, &Run::namedTypes, "type", path).namedTypes.at(local);
    });
}

static bool numericLiteral(A::Expr);

Translation::Run* Translation::recordFamily(const std::string& name, const std::string& package) const {
    if (package.empty()) {
        if (run.families.contains(name)) return &run;
        if (run.callables.contains(name) || run.namedTypes.contains(name)) return nullptr;
    } else if (!visible.qualifiers.contains(package)) return nullptr;
    for (auto& [path, unit] : visible.units)
        if (unit->families.contains(name) && (package.empty() || visible.qualifiers.at(package).contains(path)))
            return &visible.imported(name, &Run::families, "record template", package);
    return nullptr;
}

Translation::Run* Translation::recordFamily(A::Expr callee, std::string& name) const {
    if (callee.is<A::Identifier>()) {
        name = identifier(callee);
        return lookup(name) ? nullptr : recordFamily(name);
    }
    if (!callee.is<A::MemberExpr>()) return nullptr;
    auto root = callee;
    while (root.is<A::MemberExpr>()) root = root.as<A::MemberExpr>().object();
    if (!root.is<A::Identifier>() || lookup(identifier(root))) return nullptr;
    std::string package;
    std::tie(package, name) = qualifiedName(callee.as<A::MemberExpr>());
    return recordFamily(name, package);
}

const Translation::Callable& Translation::instantiateRecord(Run& unit, const std::string& name,
        const I::Types& args, A::Syntax site, Callable* named) {
    auto decl = unit.families.at(name);
    auto params = decl.parameters();
    if (params.size() != args.size()) throw std::invalid_argument("Wrong type argument count: " + name);
    Translation frame(unit);
    // The caller may still be declaring local types passed to an imported family.
    frame.layoutOwner = layoutOwner ? layoutOwner : this;
    for (size_t i = 0; i < args.size(); ++i)
        frame.symbols.emplace(params[i].name(), Meta{args[i]});
    auto& result = frame.materializeRecord(InstanceKey(decl.node(), args),
        name, decl.body(), site, args, nullptr, named);
    if (!layoutOwner && run.layoutsReady) {
        for (auto& [at, record] : run.pendingLayouts)
            located(at, [&] { checkLayout(*record); });
        run.pendingLayouts.clear();
    }
    return result;
}

const Translation::Callable& Translation::materializeRecord(InstanceKey key, const std::string& name,
        A::Block body, A::Syntax site, const I::Types& args, const I::Types* fields, Callable* named) {
    auto& cache = run.records;
    if (!named) {
        if (auto found = cache.find(key)) return **found;
    }
    Run::Expansion guard(run);
    Callable shell;
    auto& ctor = named ? *named : shell;
    if (!named) {
        auto& symbol = context.create<I::TypeSymbol>(source(site), name + "$" + std::to_string(run.serial++), run.module);
        ctor.record = &builder.types.record(symbol);
        ctor.module = run.module;
    }
    // Only a pointer to the in-progress shell is visible during recursion.
    // Never leave a partial layout in the completed instance cache.
    auto pending = cache.begin(std::move(key), &ctor, name);
    auto& layout = defineRecord(body, fields ? *fields : fieldTypes(body), source(site), ctor, false, args);
    if (named) return *named;
    run.generated.push_back(&layout);
    if (!fields) {
        run.recordArguments.emplace(ctor.record, std::pair{name, args});
        layoutOwner->run.pendingLayouts.emplace_back(site, ctor.record);
    }
    auto record = ctor.record;
    auto& completed = run.constructors.emplace(record, std::move(shell)).first->second;
    pending.publish(&completed);
    return completed;
}

const Translation::Callable& Translation::recordConstructor(Run& unit, const std::string& name,
        A::CallExpr call, I::Values& prepared, const std::vector<A::TypeExpr>& patterns) {
    auto decl = unit.families.at(name);
    auto fields = decl.body().statements();
    auto args = call.arguments();
    prepared.resize(args.size());
    std::map<std::string, const I::Type*> bindings;
    for (auto param : decl.parameters()) bindings.emplace(param.name(), nullptr);
    std::map<std::string, A::TypeExpr> annotations;
    if (!patterns.empty()) {
        auto params = decl.parameters();
        if (params.size() != patterns.size()) throw std::invalid_argument("Wrong type argument count: " + name);
        for (size_t i = 0; i < params.size(); ++i) {
            annotations.emplace(params[i].name(), patterns[i]);
            if (!hasHole(patterns[i])) bindings.at(params[i].name()) = &type(patterns[i]);
        }
    }
    Translation scope(unit);
    // Match in the family's declaration scope. A null actual probes whether
    // this field participates in inference before evaluating its initializer.
    auto match = [&](auto&& self, A::TypeExpr pattern, const I::Type* actual) -> bool {
        if (pattern.is<A::ConstType>()) pattern = pattern.as<A::ConstType>().base();
        if (pattern.is<A::NamedType>()) {
            auto it = bindings.find(pattern.as<A::NamedType>().name());
            if (it == bindings.end()) return false;
            if (actual && it->second && it->second != actual)
                throw std::invalid_argument("Conflicting types for " + name + "." + it->first);
            if (actual) it->second = actual;
            return true;
        }
        if (!pattern.is<A::ApplyType>()) return false;
        auto app = pattern.as<A::ApplyType>();
        auto path = app.name();
        auto dot = path.rfind('.');
        auto family = path.substr(dot + 1);
        auto owner = scope.recordFamily(family, dot == std::string::npos ? "" : path.substr(0, dot));
        if (!owner) return false;
        auto params = app.arguments();
        const I::Types* resolved = nullptr;
        if (actual) {
            auto found = owner->recordArguments.find(actual);
            if (found == owner->recordArguments.end() || found->second.first != family ||
                found->second.second.size() != params.size())
                throw std::invalid_argument("Expected record application: " + path);
            resolved = &found->second.second;
        }
        bool participates = false;
        for (size_t j = 0; j < params.size(); ++j)
            participates |= self(self, params[j], resolved ? (*resolved)[j] : nullptr);
        return participates;
    };
    for (size_t i = 0; i < args.size(); ++i) {
        auto arg = args[i];
        size_t index = i;
        if (arg.is<A::NamedArg>()) {
            auto named = arg.as<A::NamedArg>();
            arg = named.value();
            index = 0;
            while (index < fields.size() && fields[index].as<A::VarDecl>().name().name() != named.name()) ++index;
            if (index == fields.size()) throw std::invalid_argument("Unknown field: " + named.name());
        }
        if (index >= fields.size()) throw std::invalid_argument("Too many arguments: " + name);
        auto pattern = fields[index].as<A::VarDecl>().type().value();
        if (pattern.is<A::ConstType>()) pattern = pattern.as<A::ConstType>().base();
        if (!annotations.empty() && pattern.is<A::NamedType>()) {
            auto it = annotations.find(pattern.as<A::NamedType>().name());
            if (it != annotations.end()) {
                if (!hasHole(it->second)) continue; // apply() checks against the bound field type.
                if (!it->second.is<A::NamedType>()) {
                    prepared[i] = &partialInitializer(it->second, arg);
                    match(match, pattern, &prepared[i]->type);
                    continue;
                }
            }
        }
        if (arg.is<A::NullLiteral>() || !match(match, pattern, nullptr)) continue;
        prepared[i] = &expression(arg);
        match(match, pattern, &prepared[i]->type);
    }
    I::Types types;
    for (auto param : decl.parameters()) {
        auto t = bindings.at(param.name());
        if (!t) throw std::invalid_argument("Cannot infer type argument: " + name + "." + param.name());
        types.push_back(t);
    }
    return instantiateRecord(unit, name, types, call);
}

static A::Identifier recordName(A::Decl decl) {
    if (decl.is<A::RecordSpecialization>()) return decl.as<A::RecordSpecialization>().name();
    return decl.is<A::UnionDecl>() ? decl.as<A::UnionDecl>().name() : decl.as<A::StructDecl>().name();
}

void Translation::declareType(A::Decl decl) {
    auto name = decl.is<A::EnumDecl>() ? decl.as<A::EnumDecl>().name().name()
                                       : recordName(decl).name();
    if (I::builtinType(builder.types, name) || name == "Type" || name == "Syntax" ||
        name == "Fn" || name == "CFn" || name == "IRNode" || name == "IRFrame" || name == "FunctionBuilder" || run.namedTypes.contains(name))
        throw std::invalid_argument("Duplicate type: " + name);
    const auto& symbol = context.create<I::TypeSymbol>(source(decl), name, run.module, run.namespaces.scopes.at(decl.node()));
    if (decl.is<A::EnumDecl>()) {
        auto enumeration = decl.as<A::EnumDecl>();
        auto base = enumeration.underlying()
            ? dynamic_cast<const I::IntegerType*>(&type(enumeration.underlying().value()))
            : &builder.types.integer(32);
        if (!base) throw std::invalid_argument("Enum underlying type must be an integer");
        std::vector<std::string> names;
        std::vector<uint64_t> values;
        std::set<std::string> seen;
        std::set<uint64_t> used;
        const auto maximum = UINT64_MAX >> (64 - base->bits + unsigned(base->isSigned));
        for (auto item : enumeration.variants()) {
            auto id = item.name().name();
            if (!seen.insert(id).second) throw std::invalid_argument("Duplicate enum variant: " + id);
            uint64_t n = 0;
            if (item.initializer()) {
                auto expr = item.initializer().value();
                if (!numericLiteral(expr)) throw std::invalid_argument("Expected integer literal for enum variant: " + id);
                const auto& value = expected(expr, *base);
                if (auto i = dynamic_cast<const I::IntegerConstant*>(&value)) n = i->value;
                else if (auto u = dynamic_cast<const I::UnsignedConstant*>(&value)) n = u->value;
                else throw std::invalid_argument("Expected integer literal for enum variant: " + id);
            } else if (!values.empty()) {
                if (values.back() == maximum) throw std::invalid_argument("Enum value out of range: " + id);
                n = values.back() + 1;
            }
            if (!used.insert(n).second) throw std::invalid_argument("Duplicate enum value: " + id);
            names.push_back(id);
            values.push_back(n);
        }
        run.namedTypes.emplace(name, &context.create<I::EnumType>(source(decl), symbol, std::move(names),
                                                                 *base, std::move(values)));
        return;
    }
    const auto& type = builder.types.record(symbol);
    run.namedTypes.emplace(name, &type);
    // Only generated view constructors accept a raw owner and method slots.
    // The public class name is reserved for its field-based factory.
    auto body = decl.is<A::StructDecl>() ? decl.as<A::StructDecl>().body() : A::OptionalChild<A::Block>{};
    auto fields = body ? body.value().statements() : std::vector<A::Stmt>{};
    bool view = !fields.empty() && fields.front().is<A::VarDecl>() &&
                fields.front().as<A::VarDecl>().name().name() == "$owner";
    auto& ctor = run.callables[view ? "$view$" + name : name].emplace_back();
    ctor.module = run.module;
    ctor.record = &type;
    if (!view) run.exports[name].push_back(&ctor);
}

const I::ValueExpr* Translation::defaultValue(A::OptionalChild<A::Expr> syntax,
                                              const I::Type& type, const std::string& name) {
    if (!syntax) return nullptr;
    auto value = syntax.value();
    return located(value, [&]() -> const I::ValueExpr* {
        if (!value.is<A::IntLiteral>() && !value.is<A::WideIntLiteral>() && !value.is<A::FloatLiteral>() &&
            !value.is<A::BoolLiteral>() && !value.is<A::StringLiteral>() &&
            !value.is<A::NullLiteral>() && !(type.kind == I::TypeKind::Enum && value.is<A::MemberExpr>()))
            throw std::invalid_argument("Expected literal default: " + name);
        const auto& result = checkedExpression(value, type);
        if (&result.type != &type) throw std::invalid_argument("Default type mismatch: " + name);
        return &result;
    });
}

I::Types Translation::fieldTypes(A::Block body) {
    I::Types types;
    for (auto s : body.statements()) {
        if (!s.is<A::VarDecl>()) throw std::invalid_argument("Expected field in record");
        auto field = s.as<A::VarDecl>();
        if (!field.type())
            throw std::invalid_argument("Expected explicitly typed field: " + field.name().name());
        auto syntax = field.type().value();
        if (syntax.is<A::ConstType>()) syntax = syntax.as<A::ConstType>().base();
        if (syntax.is<A::RefType>()) throw std::invalid_argument("Reference fields are unsupported");
        types.push_back(&type(syntax));
    }
    return types;
}

const I::StructDecl& Translation::defineRecord(A::Block body, const I::Types& types, I::Origin origin,
                                                Callable& ctor, bool overlap, I::Types args) {
    const auto& symbol = ctor.record->symbol;
    std::vector<const I::FieldSymbol*> fields;
    for (auto s : body.statements()) {
        auto field = s.as<A::VarDecl>();
        auto name = field.name().name();
        const bool writable = !field.type().value().is<A::ConstType>();
        const auto& t = *types.at(fields.size());
        if (!overlap) ctor.parameters.push_back({name, &t, defaultValue(field.initializer(), t, name)});
        fields.push_back(&context.create<I::FieldSymbol>(source(field), name, t, writable, &symbol));
    }
    auto& layout = context.create<I::StructDecl>(origin, symbol, std::move(fields), overlap, std::move(args));
    builder.types.define(layout);
    return layout;
}

// Preserve the signature equivalence of Type(A, B) and Type(AllOf(A, B)).
// Keep the original calls in the executable tree, including their order.
static TypeSystem::Requirements signatureRequirements(const TypeSystem::Requirements& rules) {
    TypeSystem::Requirements result;
    auto append = [&](auto& self, const TypeSystem::Requirement& rule) -> void {
        if (rule.kind == TypeSystem::Requirement::Kind::Reflected && rule.name == "inference.AllOf") {
            for (const auto& child : rule.children) self(self, child);
            return;
        }
        if (std::ranges::find(result, rule) != result.end())
            throw std::invalid_argument("Duplicate generic constraint");
        result.push_back(rule);
    };
    for (auto& rule : rules) append(append, rule);
    return result;
}

void Translation::prescan(A::Decl decl) {
    if (decl.is<A::RecordSpecialization>()) {
        auto spec = decl.as<A::RecordSpecialization>();
        auto path = spec.family().name();
        auto dot = path.rfind('.');
        auto name = path.substr(dot + 1);
        auto unit = recordFamily(name, dot == std::string::npos ? "" : path.substr(0, dot));
        if (!unit) throw std::invalid_argument("Unknown record template: " + path);
        I::Types args;
        for (auto arg : spec.arguments()) args.push_back(&type(arg));
        instantiateRecord(*unit, name, args, decl, &run.callables.at(spec.name().name()).front());
        return;
    }
    if (decl.is<A::StructDecl>() || decl.is<A::UnionDecl>()) {
        const bool overlap = decl.is<A::UnionDecl>();
        const auto& symbol = static_cast<const I::StructType&>(*run.namedTypes.at(recordName(decl).name())).symbol;
        if (!overlap && !decl.as<A::StructDecl>().body())
            throw std::invalid_argument("Missing struct body: " + symbol.name);
        auto body = overlap ? decl.as<A::UnionDecl>().body() : decl.as<A::StructDecl>().body().value();
        auto hidden = "$view$" + symbol.name;
        auto& ctor = run.callables.at(run.callables.contains(hidden) ? hidden : symbol.name).front();
        defineRecord(body, fieldTypes(body), source(decl), ctor, overlap);
        return;
    }
    if (decl.is<A::MacroDecl>()) {
        auto macro = decl.as<A::MacroDecl>();
        auto name = macro.name().name();
        std::set<std::string> names;
        for (auto p : macro.parameters())
            if (!names.insert(p.name()).second)
                throw std::invalid_argument("Duplicate macro parameter: " + p.name());
        if (run.pass.macros.count(name) || !run.macros.emplace(name, macro).second)
            throw std::invalid_argument("Duplicate macro: " + name);
        return;
    }
    if (!decl.is<A::FunctionDecl>())
        throw std::invalid_argument("Unsupported declaration: " + decl.kind());
    auto fn = decl.as<A::FunctionDecl>();
    auto name = fn.name().name();
    auto modifiers = fn.modifiers();
    std::set<std::string> seen;
    std::vector<std::string> hooks;
    std::string builtin;
    for (auto item : modifiers) {
        auto tag = item.name();
        if (!seen.insert(tag).second)
            throw std::invalid_argument("Duplicate annotation: @" + tag);
        if (tag.starts_with("$intrinsic:") || tag.starts_with("$asm:")) {
            if (!builtin.empty() || fn.body() || name == "main")
                throw std::invalid_argument("Expected one builtin on a bodyless function");
            I::checkBuiltin(tag);
            builtin = tag;
            continue;
        }
        if (tag == "native" && !fn.body()) continue;
        if (tag == "c" || tag == "$variadic" || tag == "public" || tag == "private" || tag == "runtime" || tag == "comptime") continue;
        if (run.lifecycle.declared(tag)) hooks.push_back(tag);
        else if (!run.annotations.contains(tag))
            throw std::invalid_argument("Unsupported modifiers: @" + tag);
        else if (!fn.body())
            throw std::invalid_argument("Function annotation requires a body: @" + tag);
    }
    if (!builtin.empty() && seen.size() != 1 + seen.count("public") + seen.count("private"))
        throw std::invalid_argument("Conflicting builtin modifiers");
    if (seen.contains("public") && (seen.contains("private") || !hooks.empty()))
        throw std::invalid_argument("Conflicting visibility: " + name);
    I::Types params;
    auto& set = run.callables[name];
    if ((!set.empty() && set.front().record) || run.globals.contains(name))
        throw std::invalid_argument("Duplicate function or constructor: " + name);
    if (run.counts[name] > 1 && (!fn.body() || name == "main"))
        throw std::invalid_argument("Cannot overload entry point or external function: " + name);
    Callable candidate;
    candidate.module = run.module;
    auto& metadata = candidate.parameters;
    candidate.comptime = seen.contains("comptime");
    if (candidate.comptime && seen.contains("runtime"))
        throw std::invalid_argument("Conflicting stages @runtime and @comptime: " + name);
    const bool isPublic = hooks.empty() && !seen.contains("private");
    // The signature determines the ABI. Policy imports only rank conversions
    // and constraints. One direct Type slot can use the erased runtime ABI.
    auto formals = fn.parameters();
    bool specializeTypes = !builtin.empty() || run.counts[name] > 1;
    if (!formals.empty()) {
        auto first = formals.front();
        auto simple = [](A::TypeExpr t) { return t.is<A::NamedType>(); };
        specializeTypes |= !first.modifiers().empty() || !simple(first.type()) || !simple(fn.result());
        bool used = false;
        for (size_t i = 1; i < formals.size(); ++i) {
            auto t = formals[i].type();
            specializeTypes |= !simple(t) || metaType(t, false);
            used |= simple(t) && t.as<A::NamedType>().name() == first.name().name();
        }
        if (metaType(first.type(), false) && used && !specializeTypes && fn.body() && !shadowsBuiltin("fields")) {
            // Traversing the fields of a type needs its concrete layout. Other
            // uses of the descriptor keep the existing erased runtime ABI.
            auto needsLayout = [&](auto& visit, A::Syntax node) -> bool {
                if (node.is<A::QuoteExpr>() || node.is<A::FunctionDecl>()) return false;
                if (node.is<A::ForEachStmt>()) {
                    auto range = node.as<A::ForEachStmt>().iterable();
                    if (range.is<A::CallExpr>()) {
                        auto call = range.as<A::CallExpr>();
                        auto args = call.arguments();
                        if (call.callee().is<A::Identifier>() && identifier(call.callee()) == "fields" &&
                            args.size() == 1 && args[0].is<A::Identifier>() &&
                            identifier(args[0]) == first.name().name()) return true;
                    }
                }
                for (auto& field : node.node()->schema().fields)
                    if (field.type == A::Type::Child)
                        for (auto child : node.node()->get(field.name))
                            if (visit(visit, A::Syntax(child.asChild()))) return true;
                return false;
            };
            specializeTypes = needsLayout(needsLayout, fn.body().value());
        }
        if (metaType(first.type(), false) && !used && !specializeTypes) {
            // A descriptor may be inspected without appearing in any value
            // slot. An entirely unused binder, however, cannot be inferred.
            auto mentions = [&](auto& self, A::Syntax s) -> bool {
                if (s.is<A::Identifier>()) return s.as<A::Identifier>().name() == first.name().name();
                for (auto& field : s.node()->schema().fields)
                    if (field.type == A::Type::Child)
                        for (auto value : s.node()->get(field.name))
                            if (self(self, A::Syntax(value.asChild()))) return true;
                return false;
            };
            specializeTypes = fn.result().as<A::NamedType>().name() == first.name().name() ||
                !fn.body() || !mentions(mentions, fn.body().value());
        }
    }
    if (specializeTypes && declareGeneric(candidate, fn)) {
        std::vector<TypeSystem::Requirements> signature;
        for (const auto& variable : candidate.variables) signature.push_back(signatureRequirements(variable.second));
        if (builtin.empty() && (!fn.body() || name == "main" || !hooks.empty() || seen.size() > seen.count("public") + seen.count("private") + seen.count("runtime")))
            throw std::invalid_argument("Invalid generic function: " + name);
        auto duplicate = [&](const Callable& other) {
            if (&other == &candidate || !other.generic || other.parameters.size() != candidate.parameters.size() ||
                other.variables.size() != candidate.variables.size()) return false;
            if (other.guards.size() != candidate.guards.size()) return false;
            for (size_t i = 0; i < other.guards.size(); ++i)
                if (A::print(*other.guards[i].node()) != A::print(*candidate.guards[i].node())) return false;
            for (size_t i = 0; i < other.variables.size(); ++i)
                if (signatureRequirements(other.variables[i].second) != signature[i]) return false;
            for (size_t i = 0; i < other.parameters.size(); ++i)
                if (other.parameters[i].type != candidate.parameters[i].type) return false;
            return true;
        };
        if (std::ranges::any_of(set, duplicate))
            throw std::invalid_argument("Duplicate generic signature: " + name);
        candidate.definingUnit = &run;
        run.templates.insert(fn.node());
        candidate.exported = isPublic;
        auto& stored = set.emplace_back(std::move(candidate));
        if (isPublic) run.exports[name].push_back(&stored);
        return;
    }
    // Type- and syntax-producing generators were removed by the earlier pass.
    // A leading Type on an ordinary function is a runtime binder.
    auto& generic = candidate.parameter;
    if (!formals.empty() && metaType(formals.front().type(), false)) {
        if (!fn.body() || name == "main") throw std::invalid_argument("Expected a runtime generic body");
        auto first = formals.front();
        const auto& symbol = context.create<I::TypeParameterSymbol>(source(first), first.name().name(), run.module);
        generic = &context.create<I::TypeParameter>(source(first), symbol);
    }
    auto signatureType = [&](A::TypeExpr syntax) -> const I::Type& {
        if (generic && syntax.is<A::NamedType>() && syntax.as<A::NamedType>().name() == generic->symbol.name)
            return *generic;
        return type(syntax);
    };
    std::map<std::string, A::SourceRange> names;
    for (auto p : fn.parameters()) {
        auto at = p.name().node()->source;
        auto [first, fresh] = names.emplace(p.name().name(), at);
        if (!fresh) {
            LocatedError error(at, "Duplicate parameter: " + p.name().name());
            error.related = first->second;
            error.note = "first declared here";
            throw error;
        }
        if (!p.modifiers().empty()) candidate.staticParameters.push_back(params.size());
        auto syntax = p.type();
        if (syntax.is<A::ConstType>()) syntax = syntax.as<A::ConstType>().base();
        if (generic && p.defaultValue()) throw std::invalid_argument("Generic defaults are unsupported");
        // Slice parameters only borrow for the duration of a call. Keep the
        // type out of owning fields, return types and external signatures.
        auto parameterType = [&]() -> const I::Type& {
            if (syntax.is<A::ApplyType>() && syntax.as<A::ApplyType>().name() == "Slice") {
                auto args = syntax.as<A::ApplyType>().arguments();
                if (args.size() != 1 || !fn.body() || p.defaultValue() || generic || seen.contains("c"))
                    throw std::invalid_argument("Expected a borrowed Slice(T) parameter on an Elite function");
                const auto& element = type(args.front());
                if (element.kind == I::TypeKind::Void || managed(element))
                    throw std::invalid_argument("Invalid slice element");
                return builder.types.slice(element, false);
            }
            return generic && params.empty() ? builder.types.primitive(I::TypeKind::RuntimeType)
                                             : signatureType(syntax);
        };
        const auto& t = parameterType();
        if (generic && (syntax.is<A::RefType>() || managed(t)))
            throw std::invalid_argument("Generic arguments must be plain values");
        params.push_back(&t);
        auto name = p.name().name();
        auto mode = syntax.is<A::RefType>() ? syntax.as<A::RefType>().mode() : "";
        if (!mode.empty() && !p.type().is<A::RefType>())
            throw std::invalid_argument("Use ref T for a read-only reference");
        if (!mode.empty() && (p.defaultValue() || !fn.body()))
            throw std::invalid_argument("Reference parameters require a body and no default");
        metadata.push_back({name, &t, defaultValue(p.defaultValue(), t, name), mode});
    }
    if (candidate.comptime || !candidate.staticParameters.empty()) {
        if (!fn.body() || name == "main" || !hooks.empty())
            throw std::invalid_argument("@comptime requires a function body without a runtime entry point: " + name);
    }
    if (fn.result().is<A::RefType>())
        throw std::invalid_argument("Returning a borrowed reference is not supported");
    const auto& result = signatureType(fn.result());
    if (generic && managed(result)) throw std::invalid_argument("Generic result must be a plain value");
    // Aggregate values retain the native Elite ABI. Use @c for by-value exports.
    const bool scalar = !aggregate(&result) && !std::any_of(params.begin(), params.end(), aggregate);
    if (seen.contains("native") && (seen.contains("c") || seen.contains("$variadic")))
        throw std::invalid_argument("Conflicting calling conventions");
    const auto cc = seen.contains("native") ? I::Convention::Elite :
                    seen.contains("$variadic") ? I::Convention::CVariadic :
                    seen.contains("c") || !fn.body() || (!generic && isPublic && scalar) ? I::Convention::C : I::Convention::Elite;
    const auto& sig = builder.types.function(std::move(params), result, cc);
    for (const auto& previous : set)
        if (previous.function && previous.function->signature.parameters == sig.parameters)
            throw LocatedError(fn.name().node()->source, "Duplicate overload: " + name);
    const bool op = isOperator(name);
    if (op) {
        located(fn.name(), [&] { validateOperator(name, sig); });
        for (auto& param : metadata)
            if (param.fallback) throw std::invalid_argument("Operator parameters cannot have defaults");
    }
    auto linkName = op || run.counts[name] > 1 ? mangle(name, sig.parameters) : name;
    if (linkName != name && run.counts.contains(linkName))
        throw std::invalid_argument("Conflicting overload symbol: " + linkName);
    if (!builtin.empty()) I::checkBuiltin(builtin, &sig);
    candidate.function = &context.create<I::FunctionSymbol>(source(fn), linkName, sig, run.module,
                                                           nullptr, run.namespaces.scopes.at(fn.node()), builtin);
    if (linkName.starts_with("$call$"))
        exactDispatch[&context][{run.module, linkName}] = candidate.function;
    if (seen.contains("runtime")) run.runtimeOnly.insert(candidate.function);
    for (const auto& modifier : hooks) {
        auto record = sig.parameters.size() == 1 ? dynamic_cast<const I::StructType*>(sig.parameters[0]) : nullptr;
        if (!record || record->symbol.owner != run.module || !fn.body() ||
            (result.kind != I::TypeKind::Void && !(run.lifecycle.copying(modifier) && &result == record)) ||
            metadata.front().fallback)
            throw std::invalid_argument("Expected @" + modifier + " on func(local record) -> Void");
        run.lifecycle.bind(modifier, *record, *candidate.function);
    }
    candidate.definingUnit = &run;
    candidate.exported = isPublic;
    auto& stored = set.emplace_back(std::move(candidate));
    run.declarations.emplace(fn.node(), &stored);
    run.sources.emplace(stored.function, fn);
    if (isPublic) run.exports[name].push_back(&stored);
}

// Share placeholders by position so alpha-equivalent signatures compare equal.
const I::Type& Translation::placeholder(size_t index) {
    if (index == run.placeholders.size()) {
        auto& symbol = context.create<I::TypeParameterSymbol>({}, "$T" + std::to_string(index), run.module);
        run.placeholders.push_back(&context.create<I::TypeParameter>({}, symbol));
    }
    return *run.placeholders.at(index);
}

const I::FunctionSymbol& Translation::specialize(const Callable& candidate, const I::Types& bindings) {
    auto& unit = *candidate.definingUnit;
    auto fn = *candidate.generic;
    auto key = InstanceKey(fn.node(), bindings);
    auto& functions = unit.functionInstances;
    if (auto found = functions.find(key)) return **found;
    Run::Expansion guard(unit);
    Translation body(unit);
    body.specializing = true;
    for (size_t i = 0; i < bindings.size(); ++i)
        body.symbols.emplace(candidate.variables[i].first, Meta{bindings[i]});
    I::Types inputs;
    auto formals = fn.parameters();
    for (size_t i = bindings.size(); i < formals.size(); ++i)
        inputs.push_back(&body.type(formals[i].type()));
    const auto& result = body.type(fn.result());
    auto convention = aggregate(&result) || std::ranges::any_of(inputs, aggregate)
        ? I::Convention::Elite : I::Convention::C;
    const auto& signature = builder.types.function(std::move(inputs), result, convention);
    auto name = fn.name().name() + "$generic" + std::to_string(unit.serial++);
    std::string builtin;
    if (!fn.body()) {
        for (auto mod : fn.modifiers())
            if (mod.name().starts_with("$")) builtin = mod.name();
        I::checkBuiltin(builtin, &signature);
    }
    const auto& symbol = context.create<I::FunctionSymbol>(source(fn), name, signature, unit.module,
                                                            nullptr, unit.namespaces.scopes.at(fn.node()), builtin);
    auto pending = functions.begin(std::move(key), &symbol, name);
    if (std::ranges::any_of(fn.modifiers(), [](auto m) { return m.name() == "runtime"; }))
        unit.runtimeOnly.insert(&symbol);
    body.localOwner = body.function = &symbol;
    I::Parameters params;
    for (auto& p : candidate.parameters) {
        auto& param = context.create<I::ParameterSymbol>(source(fn), p.name,
                            *signature.parameters[params.size()], false, &symbol);
        body.symbols.emplace(p.name, &param);
        params.push_back(&param);
    }
    const I::BlockStmt* code = nullptr;
    if (fn.body()) {
        auto block = fn.body().value();
        SourceScope scope(body.builder, block);
        code = &body.block(block.statements());
        body.checkOwnership(*code);
    }
    auto& decl = context.create<I::FunctionDecl>(source(fn), symbol, std::move(params), code, false);
    unit.definitions.emplace(&symbol, &decl);
    unit.generated.push_back(&decl);
    pending.publish(&symbol);
    return symbol;
}

const I::ValueExpr& Translation::operatorPolicy(const std::string& hook, const std::string& input,
                                                I::TypeKind result) {
    auto& policy = visible.imported(hook, &Run::exports, "operator policy", "inference");
    const auto& rules = policy.exports.at(hook);
    auto fn = rules.size() == 1 ? rules.front()->function : nullptr;
    auto& string = builder.types.primitive(I::TypeKind::String);
    if (!fn || fn->signature.parameters != I::Types{&string} || fn->signature.result.kind != result)
        throw std::invalid_argument("Expected inference." + hook + "(String) -> " +
                                    I::typeName(builder.types.primitive(result)));
    auto& tag = context.create<I::StringConstant>(builder.source(), string, input);
    return fold(builder.call(*fn, {&tag}));
}

bool Translation::hasTypePredicate(const std::string& package, const std::string& name) const {
    if (!visible.qualifiers.contains(package)) return false;
    return std::ranges::any_of(visible.units, [&](const auto& entry) {
        auto& [path, dep] = entry;
        return visible.qualifiers.at(package).contains(path) && dep->predicateExports.contains(name) &&
               visible.accessible(*dep, name);
    });
}

// The predicate's formal type disambiguates a member label such as "value"
// from a type expression such as Fn(Int). Resolve types at the generic site.
TypeSystem::Requirement Translation::reflectedRequirement(const std::string& package,
        const std::string& name, const std::vector<A::TypeExpr>& args) {
    auto& owner = visible.imported(name, &Run::predicateExports, "type predicate", package);
    auto formals = owner.generators.at(name).parameters();
    TypeSystem::Requirement result{TypeSystem::Requirement::Kind::Reflected, package + "." + name};
    bool pack = constraintType(formals.back().type(), true);
    if (pack && args.size() + 1 < formals.size())
        throw std::invalid_argument(name + " expects at least one constraint");
    if (!pack && formals.size() != args.size() + 1) {
        if (formals.size() == 2 && constraintType(formals[1].type()))
            throw std::invalid_argument(name + " expects exactly one constraint");
        throw std::invalid_argument("Wrong constraint argument count: " + result.name);
    }
    for (size_t i = 0; i < args.size(); ++i) {
        auto formal = formals[i + 1].type();
        if (constraintType(formal, true)) {
            result.arguments.emplace_back(result.children.size());
            for (; i < args.size(); ++i) result.children.push_back(requirement(args[i]));
            break;
        }
        if (constraintType(formal)) {
            result.arguments.emplace_back(result.children.size());
            result.children.push_back(requirement(args[i]));
        } else if (metaType(formal, false)) {
            result.arguments.emplace_back(&type(args[i]));
        } else {
            if (!args[i].is<A::NamedType>())
                throw std::invalid_argument("Expected name for " + result.name + "." + formals[i + 1].name().name());
            result.arguments.emplace_back(args[i].as<A::NamedType>().name());
        }
    }
    return result;
}

// A null parameter denotes a Type value, which has no runtime IR type.
Translation::Run* Translation::reflectedPolicy(const std::string& name, I::Types params, const I::Type& result) {
    if (!inference() || !std::ranges::any_of(visible.units, [&](const auto& entry) {
        auto& [path, dep] = entry;
        return visible.qualifiers.at("inference").contains(path) && dep->comptimeExports.contains(name) &&
               visible.accessible(*dep, name);
    })) return nullptr;
    auto& owner = visible.imported(name, &Run::comptimeExports, "inference policy", "inference");
    Translation scope(owner);
    auto fn = owner.generators.at(name);
    auto args = fn.parameters();
    bool valid = args.size() == params.size() && !scope.metadata(fn.result()) && &scope.type(fn.result()) == &result;
    for (size_t i = 0; valid && i < params.size(); ++i) {
        auto annotation = args[i].type();
        valid = params[i] ? !scope.metadata(annotation) && &scope.type(annotation) == params[i]
                          : metaType(annotation, false);
    }
    if (!valid) throw std::invalid_argument("Expected inference." + name + " with matching compile-time signature");
    return &owner;
}

static void appendLegacyTypeFacts(I::IRBuilder& builder, I::Values& args, const I::Type& type) {
    auto& integer = builder.types.integer(32);
    auto i = dynamic_cast<const I::IntegerType*>(&type);
    auto f = dynamic_cast<const I::FloatType*>(&type);
    args.push_back(&builder.integer(integer, i ? (i->isSigned ? 0 : 1) : f ? 2 : 3));
    args.push_back(&builder.integer(integer, i ? i->bits : f ? f->bits : 0));
}

void Translation::constraintPolicy() {
    if (inference() || !run.addImport) return;
    // Only the private constraint evaluation scope sees the embedded policy.
    // This must not enable implicit numeric conversions in its caller.
    run.addImport(visible, "$constraints");
    visible.qualifiers.emplace("inference", visible.qualifiers.at("$constraints"));
}

Translation::Run* Translation::recordOwner(const I::StructType& record) const {
    if (!record.symbol.owner || record.symbol.owner == run.module) return &run;
    auto it = visible.units.find(record.symbol.owner->name);
    return it == visible.units.end() ? nullptr : it->second;
}

// Exact class views store $instance and omit $method$ slots. Each method has
// one $call$Class$Method entry that forwards to the leaf implementation.
const I::FunctionSymbol* Translation::exactMethod(const I::StructType& record, const std::string& method) const {
    auto key = "$call$" + record.symbol.name + "$" + method;
    auto find = [&](Run* unit) -> const I::FunctionSymbol* {
        if (!unit) return nullptr;
        auto it = unit->callables.find(key);
        if (it == unit->callables.end() || it->second.size() != 1) return nullptr;
        return it->second.front().function;
    };
    if (auto* found = find(recordOwner(record))) return found;
    if (auto it = exactDispatch.find(&context); it != exactDispatch.end()) {
        auto owner = dynamic_cast<const I::ModuleSymbol*>(record.symbol.owner);
        if (auto found = it->second.find({owner, key}); found != it->second.end()) return found->second;
    }
    if (auto* found = find(&run)) return found;
    for (auto& [_, unit] : visible.units)
        if (auto* found = find(unit)) return found;
    return nullptr;
}

bool Translation::satisfies(const I::Type& t, const TypeSystem::Requirement& rule) {
    if (rule.kind == TypeSystem::Requirement::Kind::Policy) {
        if (rule.expected) return rule.expected == &t;
        if (rule.name == "Any") return true;
        if (rule.name == "Never") return false;
        // This is the generic's defining Run, even for imported overloads.
        if (!rule.predicate) {
            auto binding = run.globals.find(rule.name);
            if (binding != run.globals.end()) {
                if (auto domain = std::get_if<CT::Domain>(&binding->second)) {
                    size_t budget = 65536;
                    return (*domain)->contains(t, budget);
                }
                if (auto exact = std::get_if<const I::Type*>(&binding->second)) return *exact == &t;
            }
        }
    }
    if (!inference() && run.addImport) {
        Translation scope(run, this);
        scope.constraintPolicy();
        return scope.satisfies(t, rule);
    }
    using Kind = TypeSystem::Requirement::Kind;
    if (rule.kind == Kind::Reflected) {
        auto dot = rule.name.rfind('.');
        auto name = rule.name.substr(dot + 1);
        auto& owner = visible.imported(name, &Run::predicateExports, "type predicate", rule.name.substr(0, dot));
        auto key = std::tuple{owner.module->id, t.id, rule.name, rule.arguments};
        // Child constraints capture their declaration environment. Cache only
        // leaves, since the scalar argument key does not identify subtrees.
        if (rule.children.empty()) {
            if (auto it = run.predicateResults.find(key); it != run.predicateResults.end()) return it->second;
        }
        std::vector<Meta> values{Meta{&t}};
        auto bindConstraint = [&](const TypeSystem::Requirement& child) {
            return ConstraintValue{[owner = &run, &child](const I::Type& input) {
                return Translation(*owner).satisfies(input, child);
            }};
        };
        auto formals = owner.generators.at(name).parameters();
        for (auto& arg : rule.arguments) {
            if (auto index = std::get_if<size_t>(&arg)) {
                if (constraintType(formals[values.size()].type(), true)) {
                    ConstraintList list;
                    for (size_t i = *index; i < rule.children.size(); ++i)
                        list.push_back(bindConstraint(rule.children[i]));
                    values.emplace_back(std::move(list));
                } else values.emplace_back(bindConstraint(rule.children.at(*index)));
            } else if (auto type = std::get_if<const I::Type*>(&arg)) values.emplace_back(*type);
            else values.emplace_back(&context.create<I::StringConstant>(builder.source(),
                builder.types.primitive(I::TypeKind::String), std::get<std::string>(arg)));
        }
        auto value = Translation(owner).invoke(name, std::move(values));
        auto result = dynamic_cast<const I::BoolConstant*>(std::get<const I::ValueExpr*>(value));
        if (!result) throw std::invalid_argument("Expected Bool from type predicate: " + rule.name);
        if (rule.children.empty()) run.predicateResults.emplace(key, result->value);
        return result->value;
    }
    if (rule.kind == Kind::Operator) {
        auto result = binaryResult(rule.name, t, t);
        return result && result == (rule.expected ? rule.expected : &t);
    }
    if (rule.kind != Kind::Policy) {
        auto record = dynamic_cast<const I::StructType*>(&t);
        if (!record) return false;
        auto& fields = context.definition(record->symbol).fields;
        if (rule.kind == Kind::Implements) {
            auto target = dynamic_cast<const I::StructType*>(rule.expected);
            if (!target || target->symbol.owner != record->symbol.owner ||
                fields.empty() || fields.front()->name != "$owner") return false;
            auto* owner = &run;
            if (record->symbol.owner != run.module) {
                auto it = visible.units.find(record->symbol.owner->name);
                if (it == visible.units.end()) return false;
                owner = it->second;
            }
            // Concrete classes have a factory with the class name. Interface
            // views have only the generated view constructor.
            if (!owner->callables.contains("$view$" + target->symbol.name) ||
                owner->counts.contains(target->symbol.name)) return false;
            // OO expansion emits these projections only for declared views.
            return target == record || owner->callables.contains("$as$" + record->symbol.name + "$" + target->symbol.name);
        }
        auto key = rule.kind == Kind::Method ? "$method$" + rule.name : rule.name;
        if (std::ranges::any_of(fields, [&](auto field) {
                return field->name == key && (!rule.expected || &field->type == rule.expected);
            }))
            return true;
        if (rule.kind != Kind::Method || fields.empty() || fields.front()->name != "$owner" ||
            std::ranges::none_of(fields, [](auto field) { return field->name == "$instance"; }))
            return false;
        auto* impl = exactMethod(*record, rule.name);
        if (!impl) return false;
        if (!rule.expected) return true;
        auto expected = dynamic_cast<const I::FunctionType*>(rule.expected);
        auto& actual = impl->signature;
        if (!expected || actual.parameters.size() != expected->parameters.size() + 1 ||
            &actual.result != &expected->result)
            return false;
        for (size_t i = 0; i < expected->parameters.size(); ++i)
            if (actual.parameters[i + 1] != expected->parameters[i]) return false;
        return true;
    }
    auto& constraint = rule.name;
    auto fn = rule.predicate;
    if (!fn) {
        auto& string = builder.types.primitive(I::TypeKind::String);
        auto& boolean = builder.types.primitive(I::TypeKind::Bool);
        if (auto owner = reflectedPolicy("acceptType", {&string, nullptr}, boolean)) {
            auto key = std::tuple{owner->module->id, t.id, constraint};
            if (auto it = run.constraintResults.find(key); it != run.constraintResults.end()) return it->second;
            auto& tag = context.create<I::StringConstant>(builder.source(), string, constraint);
            auto value = Translation(*owner).invoke("acceptType", {&tag, &t});
            bool accepted = dynamic_cast<const I::BoolConstant&>(*std::get<const I::ValueExpr*>(value)).value;
            run.constraintResults.emplace(key, accepted);
            return accepted;
        }
        auto& policy = visible.imported("acceptType", &Run::exports, "type constraint", "inference");
        fn = policy.exports.at("acceptType").front()->function;
        if (!fn) throw std::invalid_argument("Expected inference.acceptType function");
    }
    auto key = std::tuple{fn->id, t.id, constraint};
    if (auto it = run.constraintResults.find(key); it != run.constraintResults.end()) return it->second;
    auto& string = builder.types.primitive(I::TypeKind::String);
    I::Values args;
    if (!rule.predicate) args.push_back(&context.create<I::StringConstant>(builder.source(), string, constraint));
    appendLegacyTypeFacts(builder, args, t);
    args.push_back(&context.create<I::StringConstant>(builder.source(), string, I::typeName(t)));
    auto* valid = dynamic_cast<const I::BoolConstant*>(&fold(builder.call(*fn, std::move(args))));
    if (!valid) throw std::invalid_argument("Expected Bool from type constraint: " + constraint);
    run.constraintResults.emplace(key, valid->value);
    return valid->value;
}

bool Translation::inference() const {
    return visible.qualifiers.contains("inference");
}

int Translation::conversionCost(const I::Type& from, const I::Type& to) {
    if (&from == &to) return 0;
    if (auto owner = reflectedPolicy("implicitCost", {nullptr, nullptr}, builder.types.integer(32))) {
        auto key = std::tuple{owner->module->id, from.id, to.id};
        auto& cache = run.conversionCosts;
        if (auto it = cache.find(key); it != cache.end()) return it->second;
        auto value = Translation(*owner).invoke("implicitCost", {&from, &to});
        int cost = dynamic_cast<const I::IntegerConstant&>(*std::get<const I::ValueExpr*>(value)).value;
        cache.emplace(key, cost);
        return cost;
    }
    auto& policy = visible.imported("implicitCost", &Run::exports, "conversion policy", "inference");
    auto fn = policy.exports.at("implicitCost").front()->function;
    if (!fn) throw std::invalid_argument("Expected inference.implicitCost function");
    auto key = std::tuple{fn->id, from.id, to.id};
    auto& cache = run.conversionCosts;
    if (auto it = cache.find(key); it != cache.end()) return it->second;

    const auto& integer = builder.types.integer(32);
    if (&fn->signature.result != &integer || fn->signature.parameters != I::Types(4, &integer))
        throw std::invalid_argument("Expected inference.implicitCost(Int, Int, Int, Int) -> Int");
    I::Values args;
    appendLegacyTypeFacts(builder, args, from);
    appendLegacyTypeFacts(builder, args, to);
    const auto& result = fold(builder.call(*fn, std::move(args)));
    int cost = dynamic_cast<const I::IntegerConstant&>(result).value;
    cache.emplace(key, cost);
    return cost;
}

int64_t Translation::promotionRank(const I::Type& target, int64_t total) {
    auto& wide = builder.types.integer(64);
    if (auto owner = reflectedPolicy("promotionRank", {&wide, nullptr}, wide)) {
        auto value = Translation(*owner).invoke("promotionRank", {&builder.integer(wide, total), &target});
        return dynamic_cast<const I::IntegerConstant&>(*std::get<const I::ValueExpr*>(value)).value;
    }
    // Older inference packages only provide implicitCost.
    if (!inference() || !std::ranges::any_of(visible.units, [&](const auto& entry) {
        auto& [path, dep] = entry;
        return visible.qualifiers.at("inference").contains(path) && dep->exports.contains("promotionRank") &&
               visible.accessible(*dep, "promotionRank");
    })) return total;
    auto& policy = visible.imported("promotionRank", &Run::exports, "promotion policy", "inference");
    const auto& rules = policy.exports.at("promotionRank");
    auto fn = rules.size() == 1 ? rules.front()->function : nullptr;
    auto& integer = builder.types.integer(32);
    if (!fn || fn->signature.parameters != I::Types{&wide, &integer, &integer} || &fn->signature.result != &wide)
        throw std::invalid_argument("Expected inference.promotionRank(Int64, Int, Int) -> Int64");
    I::Values args{&builder.integer(wide, total)};
    appendLegacyTypeFacts(builder, args, target);
    return dynamic_cast<const I::IntegerConstant&>(fold(builder.call(*fn, std::move(args)))).value;
}

int Translation::overloadRank(int cost, int converted, int defaults, int generic) {
    if (!inference()) return (converted + defaults) * 3 + generic;
    auto& package = visible.imported("overloadRank", &Run::exports, "overload policy", "inference");
    auto fn = package.exports.at("overloadRank").front()->function;
    const auto& integer = builder.types.integer(32);
    if (!fn || fn->signature.parameters != I::Types(3, &integer) || &fn->signature.result != &integer)
        throw std::invalid_argument("Expected inference.overloadRank(Int, Int, Int) -> Int");
    auto& result = fold(builder.call(*fn, {&builder.integer(integer, cost), &builder.integer(integer, converted),
                                          &builder.integer(integer, defaults)}));
    int rank = dynamic_cast<const I::IntegerConstant&>(result).value;
    if (rank < 0 || !generic) return rank;
    auto& rules = visible.imported("genericRank", &Run::exports, "generic policy", "inference");
    auto adjust = rules.exports.at("genericRank").front()->function;
    if (!adjust || adjust->signature.parameters != I::Types(2, &integer) || &adjust->signature.result != &integer)
        throw std::invalid_argument("Expected inference.genericRank(Int, Int) -> Int");
    auto& adjusted = fold(builder.call(*adjust, {&builder.integer(integer, rank), &builder.integer(integer, generic)}));
    return dynamic_cast<const I::IntegerConstant&>(adjusted).value;
}

void Translation::checkOwnership(const I::IRNode& node) {
    if (run.ownershipProvider.empty()) return run.ownership.checkViews(node);
    run.ownership.check(node, [&](const char* rule, int state, int slot) {
        auto& package = visible.imported(rule, &Run::exports, "ownership rule", run.ownershipProvider);
        const auto& rules = package.exports.at(rule);
        if (rules.size() != 1) throw std::invalid_argument("Ambiguous ownership rule: " + std::string(rule));
        auto fn = rules.front()->function;
        if (!fn) throw std::invalid_argument("Expected ownership function");
        const auto& integer = builder.types.integer(32);
        I::Values args{&builder.integer(integer, state)};
        if (slot >= 0) args.push_back(&builder.integer(integer, slot));
        auto result = dynamic_cast<const I::IntegerConstant*>(&fold(builder.call(*fn, args)));
        if (!result || &result->type != &integer)
            throw std::invalid_argument("Ownership rule must return Int");
        return static_cast<int>(result->value);
    });
}

const I::FunctionDecl* Translation::define(A::FunctionDecl fn, const I::FunctionSymbol& symbol,
                                            const Known& known) {
    if (!interpreting && (run.demands.contains(&symbol) || run.interpreterOnly.contains(&symbol)))
        return nullptr;
    // Explicit demands precede any additional demands inferred from splices.
    if (!interpreting) {
        for (auto index : run.declarations.at(fn.node())->staticParameters) {
            if (known.contains(index)) continue;
            run.demands.emplace(&symbol, Run::Demand{index, {}});
            return nullptr;
        }
    }
    Translation body(run);
    auto target = run.declarations.at(fn.node());
    body.function = &symbol;
    body.interpreting = interpreting;
    body.specializing = !known.empty();
    body.parameter = target->parameter;
    // A call from a constant can request a later definition before the module
    // walk reaches it. A null entry marks a body still being translated.
    auto& definitions = interpreting ? run.interpreted : run.definitions;
    auto [entry, fresh] = definitions.emplace(body.function, nullptr);
    if (!fresh) {
        if (!entry->second) throw std::invalid_argument("Cyclic compile-time dependency: " + fn.name().name());
        return entry->second;
    }
    body.localOwner = body.function;
    I::Parameters params;
    std::map<const I::ParameterSymbol*, size_t> positions;
    size_t index = 0;
    for (auto p : fn.parameters()) {
        auto name = p.name().name();
        auto position = index++;
        if (auto it = known.find(position); it != known.end()) {
            body.symbols.emplace(name, Meta{it->second});
            continue;
        }
        const auto& type = *body.function->signature.parameters.at(params.size());
        const auto& sym = context.create<I::ParameterSymbol>(source(p), name, type, false,
                                                             body.function);
        if (!body.symbols.emplace(name, &sym).second)
            throw std::invalid_argument("Duplicate parameter: " + name);
        if (body.parameter && params.empty()) body.descriptor = &sym;
        if (p.type().is<A::RefType>()) run.ownership.references.insert(&sym);
        params.push_back(&sym);
        positions.emplace(&sym, position);
        if (!run.checks.empty()) {
            run.semantic.declarations[&sym] = p.node();
            run.semantic.types[p.node()] = &type;
        }
    }
    const I::BlockStmt* code = nullptr;
    if (fn.body()) {
        auto block = fn.body().value();
        SourceScope scope(body.builder, block);
        I::Statements prefix;
        for (auto item : fn.modifiers()) {
            auto it = run.annotations.find(item.name());
            if (it == run.annotations.end()) continue;
            auto rule = it->second;
            auto handler = run.callables.at(rule.handler().name()).front().function;
            const auto& action = context.create<I::ExprStmt>(source(item), body.builder.call(*handler, {}));
            if (rule.event().name() == "onEnter") {
                prefix.push_back(&action);
            } else {
                const auto& exit = body.cleanup(action);
                body.registered.push_back(&exit);
                prefix.push_back(&exit);
            }
        }
        try {
            code = &body.block(block.statements(), std::move(prefix));
            body.checkOwnership(*code);
        } catch (const RequiredLocal&) {
            if (interpreting || !known.empty()) throw;
            definitions.erase(entry);
            run.interpreterOnly.insert(&symbol);
            return nullptr;
        } catch (const RequiredParameter& request) {
            if (interpreting) throw;
            auto it = positions.find(&request.parameter);
            if (it == positions.end()) throw;
            run.definitions.erase(entry);
            run.demands.emplace(&symbol, Run::Demand{it->second, {}});
            return nullptr;
        }
    }
    entry->second = &context.create<I::FunctionDecl>(source(fn), *body.function, std::move(params), code,
                                                    target->exported && known.empty() && !body.function->lexical.space &&
                                                    body.function->lexical.visibility == I::Visibility::Public);
    if (interpreting) checkInterpretedBody(*entry->second);
    return entry->second;
}

const I::Module& IRTranslate::translate(I::IRContext& ctx, A::Module root, std::string name) const {
    return module(ctx, root.declarations(), std::move(name));
}

const I::Module& IRTranslate::translate(I::IRContext& ctx, A::Program root, std::string name) const {
    std::vector<A::Decl> declarations;
    for (auto s : root.statements()) declarations.emplace_back(s.node());
    return module(ctx, declarations, std::move(name));
}

const I::Module& IRTranslate::module(I::IRContext& ctx, const std::vector<A::Decl>& declarations,
                                     std::string name) const {
    const auto& symbol = ctx.create<I::ModuleSymbol>({}, std::move(name));
    Translation::Run run(*this, ctx, &symbol);
    Translation t(run);
    for (auto d : declarations)
        if (d.is<A::ImportDecl>()) throw std::invalid_argument("Missing package loader for " + d.as<A::ImportDecl>().path());
    const auto& result = t.lowerModule(declarations);
    t.checkStages();
    return passes.run(ctx, result);
}

void Translation::checkLayout(const I::StructType& root) {
    // Pointer fields break cycles. Arrays still embed their elements by value.
    std::set<const I::StructType*> active;
    auto visit = [&](auto& self, const I::StructType& record) -> void {
        if (run.checkedLayouts.contains(&record)) return;
        if (!active.insert(&record).second)
            throw std::invalid_argument("Recursive value field in " + record.symbol.name);
        for (auto field : builder.types.definition(record).fields) {
            auto member = &field->type;
            while (auto array = dynamic_cast<const I::ArrayType*>(member))
                member = &array->element;
            if (auto nested = dynamic_cast<const I::StructType*>(member)) self(self, *nested);
        }
        active.erase(&record);
        run.checkedLayouts.insert(&record);
    };
    visit(visit, root);
}

const I::Module& Translation::lowerModule(const std::vector<A::Decl>& input) {
    run.layoutsReady = false;
    auto& t = *this;
    // Dependencies have been translated. Expand before collecting any local
    // symbols so a generated type can occur even in an earlier signature.
    auto& expanded = run.expanded;
    expanded.reserve(input.size());
    auto expand = [&](A::ExpansionDecl request, const A::Block* module, const std::string& package = "") {
        located(request, [&] {
            auto name = request.callee().name();
            auto& owner = visible.imported(name, &Run::syntaxExports, "declaration generator", package);
            auto fn = owner.generators.at(name);
            if (!metaType(fn.result(), true) || !std::ranges::all_of(fn.parameters(),
                    [](auto param) { return metaType(param.type(), true); }))
                throw std::invalid_argument("Declaration generator requires Syntax parameters and result: " + name);
            auto args = request.arguments();
            if (module) args.insert(args.begin(), *module);
            auto result = std::get<SyntaxValue>(generate(owner, fn, args, true, request.node()->source));
            if (result.generation) run.expansionSites[request.node()->source.begin] = result.generation;
            if (!result.fragment.is<A::Block>())
                throw std::invalid_argument("Expected a quoted declaration block from " + name);

            // Rebuild at the request site. Free names resolve in the consuming
            // module. Imports and further expansion requests cannot alter this pass.
            SyntaxEditor edit;
            edit.site = request.node()->source;
            edit.rewrite = [&](A::Syntax node) -> A::NodeRef {
                if (node.is<A::ExpansionDecl>() || node.is<A::ImportDecl>() || node.is<A::SpliceExpr>())
                    throw std::invalid_argument("Unsupported generated syntax in " + name + ": " + node.kind());
                return {};
            };
            for (auto item : result.fragment.as<A::Block>().statements()) {
                if (!item.is<A::StructDecl>() && !item.is<A::EnumDecl>() && !item.is<A::UnionDecl>() &&
                    !item.is<A::FunctionDecl>() && !item.is<A::ConstDecl>())
                    throw std::invalid_argument("Expected a type, function or constant declaration from " + name);
                expanded.emplace_back(edit.adopt(item.node()));
            }
        });
    };

    std::vector<A::ExpansionDecl> deferred;
    for (auto d : input) {
        if (!d.is<A::ExpansionDecl>()) {
            expanded.push_back(d);
            continue;
        }
        auto request = d.as<A::ExpansionDecl>();
        if (request.scope() == "declarations") expand(request, nullptr);
        else if (request.scope() == "module") deferred.push_back(request);
        else throw LocatedError(d.node()->source, "Unknown declaration expansion scope");
    }
    // All module generators see the same snapshot, including ordinary
    // expansions but excluding imports, requests and one another's output.
    if (!deferred.empty() || !run.moduleGenerators.empty()) {
        SyntaxEditor edit;
        std::vector<A::Stmt> items;
        for (auto d : expanded)
            if (!d.is<A::ImportDecl>()) items.emplace_back(edit.adopt(d.node()));
        A::Block snapshot(edit.registry(), items);
        for (auto request : deferred) expand(request, &snapshot);
        for (const auto& [package, name] : run.moduleGenerators) {
            auto callee = A::Identifier(edit.registry(), name);
            expand(A::ExpansionDecl(edit.registry(), "module", callee, {}), &snapshot, package);
        }
        if (!run.moduleGenerators.empty()) {
            std::vector<A::Stmt> all;
            for (auto& d : expanded) {
                d = A::Decl(edit.adopt(d.node()));
                all.emplace_back(d.node());
            }
            run.root = A::Program(edit.registry(), all).node();
        }
    }
    expanded = expandFunctionFactories(expanded);
    auto declarations = run.namespaces.bind(context, *run.module, expanded);
    // Propagate compile-time-only layout through nested records before
    // registering runtime types. Declaration order must not affect staging.
    bool changed;
    do {
        changed = false;
        for (auto d : declarations) {
            if (!d.is<A::StructDecl>()) continue;
            auto decl = d.as<A::StructDecl>();
            if (!decl.body()) continue;
            auto fields = decl.body().value().statements();
            if (!std::ranges::any_of(fields, [&](auto s) {
                if (!s.template is<A::VarDecl>()) return false;
                auto type = s.template as<A::VarDecl>().type();
                return type && metadata(type.value());
            })) continue;
            auto [it, fresh] = run.metaRecords.emplace(decl.name().name(), decl);
            if (it->second.node() != decl.node()) throw std::invalid_argument("Duplicate compile-time record");
            if (!fresh) continue;
            changed = true;
            std::set<std::string> names;
            for (auto s : fields) {
                if (!s.is<A::VarDecl>()) throw std::invalid_argument("Expected compile-time record field");
                auto field = s.as<A::VarDecl>();
                if (!field.type() || field.initializer() || !names.insert(field.name().name()).second)
                    throw std::invalid_argument("Invalid compile-time field: " + field.name().name());
            }
        }
    } while (changed);
    auto runtime = declarations;
    std::erase_if(runtime, [&](A::Decl d) {
        return d.is<A::StructDecl>() && run.metaRecords.contains(d.as<A::StructDecl>().name().name());
    });
    for (auto d : runtime)
        if (d.is<A::RecordSpecialization>() || d.is<A::UnionDecl>() || d.is<A::StructDecl>() || d.is<A::EnumDecl>())
            located(d, [&] { t.declareType(d); });
    for (auto d : runtime) {
        if (!d.is<A::GenericStructDecl>()) continue;
        located(d, [&] {
            auto family = d.as<A::GenericStructDecl>();
            auto name = family.name().name();
            if (run.namedTypes.contains(name) || !run.families.emplace(name, family).second)
                throw std::invalid_argument("Duplicate type: " + name);
            std::set<std::string> parameters;
            for (auto param : family.parameters())
                if (!parameters.insert(param.name()).second)
                    throw std::invalid_argument("Duplicate type parameter: " + param.name());
            for (auto field : family.body().statements())
                if (!field.is<A::VarDecl>() || !field.as<A::VarDecl>().type())
                    throw std::invalid_argument("Expected explicitly typed field in " + name);
        });
    }
    // Resolve annotation definitions independently of declaration order.
    for (auto d : runtime) {
        if (d.is<A::AnnotationDecl>()) {
            auto rule = d.as<A::AnnotationDecl>();
            located(d, [&] {
                auto tag = rule.name().name();
                auto event = rule.event().name();
                if (tag == "native" || tag == "c" || tag == "$variadic" || tag == "public" || tag == "private" || tag == "runtime" || tag == "comptime")
                    throw std::invalid_argument("Reserved modifier: @" + tag);
                if (event != "onEnter" && event != "onExit")
                    throw std::invalid_argument("Unknown function event: " + event);
                if (!run.annotations.emplace(tag, rule).second)
                    throw std::invalid_argument("Duplicate annotation: @" + tag);
            });
            continue;
        }
        if (!d.is<A::LifecycleDecl>()) continue;
        auto rule = d.as<A::LifecycleDecl>();
        located(d, [&] {
            run.lifecycle.declare(rule.name().name(), rule.event().name(),
                                  rule.policy().name(), rule.priority());
        });
    }
    for (auto& [tag, rule] : run.annotations)
        if (run.lifecycle.declared(tag)) throw std::invalid_argument("Duplicate annotation: @" + tag);
    // An @comptime caller needs the same evaluation frame as its
    // dependent callee. Propagate backwards before prescan, in any source order.
    std::map<std::string, std::vector<std::string>> callers;
    std::vector<std::string> pendingCalls;
    std::map<std::string, size_t> declarationCounts;
    for (auto d : runtime) {
        if (!d.is<A::FunctionDecl>()) continue;
        auto fn = d.as<A::FunctionDecl>();
        auto name = fn.name().name();
        ++declarationCounts[name];
        if (!fn.body() || std::ranges::none_of(fn.modifiers(), [](auto m) { return m.name() == "comptime"; })) continue;
        auto params = fn.parameters();
        if (params.size() > 1 && (metaType(params.front().type(), false) || constrainedBinder(params.front().type()))) {
            pendingCalls.push_back(name);
            continue;
        }
        // A nested function or quoted fragment has its own evaluation stage.
        auto collect = [&](auto& self, A::Syntax node) -> void {
            if (node.is<A::FunctionDecl>() || node.is<A::LambdaExpr>() || node.is<A::QuoteExpr>()) return;
            if (node.is<A::CallExpr>()) {
                auto target = node.as<A::CallExpr>().callee();
                if (target.is<A::Identifier>()) callers[identifier(target)].push_back(name);
            }
            for (auto& field : node.node()->schema().fields)
                if (field.type == A::Type::Child)
                    for (auto& value : node.node()->get(field.name))
                        self(self, A::Syntax(value.asChild()));
        };
        collect(collect, fn.body().value());
    }
    while (!pendingCalls.empty()) {
        auto name = pendingCalls.back();
        pendingCalls.pop_back();
        for (auto& caller : callers[name])
            if (declarationCounts[caller] == 1 && run.deferredCalls.insert(caller).second)
                pendingCalls.push_back(caller);
    }
    // Register generators before resolving any dependent signatures.
    for (auto d : runtime) {
        if (!d.is<A::FunctionDecl>()) continue;
        auto fn = d.as<A::FunctionDecl>();
        auto name = fn.name().name();
        ++run.counts[name];
        for (auto p : fn.parameters()) {
            auto tags = p.modifiers();
            for (auto tag : tags)
                if (tag.name() != "comptime")
                    throw std::invalid_argument("Unsupported parameter annotation: @" + tag.name());
            if (tags.size() > 1) throw std::invalid_argument("Duplicate parameter annotation: @comptime");
        }
        // A type-only factory is evaluated at compile time. A generic with
        // value parameters can create a different closure on every call.
        bool runtimeGeneric = std::ranges::any_of(fn.parameters(), [](auto p) {
            return !metaType(p.type(), false) && !metaType(p.type(), true) && p.modifiers().empty();
        });
        bool generatesFunction = !runtimeGeneric && fn.result().is<A::ApplyType>() &&
            fn.result().as<A::ApplyType>().name() == "Fn" &&
            std::ranges::any_of(fn.parameters(), [](auto p) { return metaType(p.type(), false); });
        bool syntax = syntaxFunction(fn);
        bool typeFactory = metaType(fn.result(), false);
        bool returnsMeta = metadata(fn.result());
        auto params = fn.parameters();
        auto boolResult = fn.result().is<A::NamedType>() && fn.result().as<A::NamedType>().name() == "Bool";
        auto compileTime = std::ranges::any_of(fn.modifiers(), [](auto m) { return m.name() == "comptime"; });
        bool predicate = compileTime && boolResult && !params.empty() && metaType(params.front().type(), false) &&
            std::ranges::all_of(params, [](auto p) {
                auto t = p.type();
                return !p.defaultValue() && (metaType(t, false) || constraintType(t) || constraintType(t, true) ||
                    (t.template is<A::NamedType>() && t.template as<A::NamedType>().name() == "String"));
            });
        bool helper = compileTime && (constraintType(fn.result()) || constraintType(fn.result(), true) ||
            (boolResult && std::ranges::any_of(params, [](auto p) {
                return constraintType(p.type()) || constraintType(p.type(), true);
            })));
        if (predicate)
            for (size_t i = 1; i + 1 < params.size(); ++i)
                if (constraintType(params[i].type(), true))
                    throw std::invalid_argument("Constraint[] must be the final predicate parameter: " + name);
        if (!generatesFunction && !predicate && !metadataFunction(fn)) continue;
        auto modifiers = fn.modifiers();
        if (std::erase_if(modifiers, [](auto mod) { return mod.name() == "comptime"; }) > 1)
            throw std::invalid_argument("Duplicate annotation: @comptime");
        if (!fn.body() || (!modifiers.empty() && (!(syntax || predicate || helper || returnsMeta) || modifiers.size() != 1 ||
            (modifiers.front().name() != "public" && modifiers.front().name() != "private"))))
            throw std::invalid_argument("Invalid compile-time function: " + name);
        auto [first, inserted] = run.generators.emplace(name, fn);
        if (!inserted) {
            if (!dependentPrefix(first->second) || !dependentPrefix(fn) || returnsMeta || metadata(first->second.result()))
                throw std::invalid_argument("Invalid compile-time function: " + name);
            auto& group = run.dependentOverloads[name];
            if (group.empty()) group.push_back(first->second);
            group.push_back(fn);
        }
        if (modifiers.empty() || modifiers.front().name() == "public") {
            if (returnsMeta) run.metadataExports.insert(name);
            if (typeFactory) run.typeExports.insert(name);
            else if (syntax) run.syntaxExports.insert(name);
            if (predicate) run.predicateExports.insert(name);
            if (compileTime)
                run.comptimeExports.insert(name);
        }
    }
    for (auto d : runtime) {
        if (d.is<A::ConstDecl>()) {
            auto decl = d.as<A::ConstDecl>();
            auto name = decl.name().name();
            if (run.globals.contains(name) || run.callables.contains(name) || run.namedTypes.contains(name)
                || run.generators.contains(name) || !run.pending.emplace(name, decl).second)
                throw std::invalid_argument("Duplicate constant: " + name);
        }
    }
    for (auto d : runtime) {
        if (d.is<A::ConstDecl>()) {
            auto decl = d.as<A::ConstDecl>();
            if (auto value = metaConstant(decl)) run.globals.emplace(decl.name().name(), *value);
            continue;
        }
        if (d.is<A::ImportDecl>() || d.is<A::EnumDecl>() ||
            d.is<A::GenericStructDecl>() || d.is<A::LifecycleDecl>() || d.is<A::AnnotationDecl>()) continue;
        if (d.is<A::VarDecl>()) {
            located(d, [&] {
                auto decl = d.as<A::VarDecl>();
                auto name = decl.name().name();
                if (run.globals.contains(name) || run.pending.contains(name) || run.callables.contains(name) ||
                    run.generators.contains(name) || run.namedTypes.contains(name))
                    throw std::invalid_argument("Duplicate declaration: " + name);
                if (!bindConstant(decl))
                    throw std::invalid_argument("Expected file-level compile-time value: " + name);
                run.globals.emplace(name, std::get<CT::Local>(symbols.extract(name).mapped()).value);
            });
            continue;
        }
        if (d.is<A::FunctionDecl>()) {
            auto fn = d.as<A::FunctionDecl>();
            auto it = run.generators.find(fn.name().name());
            if (it != run.generators.end()) {
                if (it->second.node() != fn.node()) {
                    auto group = run.dependentOverloads.find(it->first);
                    if (group == run.dependentOverloads.end() || std::ranges::none_of(group->second,
                        [&](auto member) { return member.node() == fn.node(); }))
                        throw std::invalid_argument("Duplicate function: " + it->first);
                }
                continue;
            }
        }
        located(d, [&] { t.prescan(d); });
        if (!run.checks.empty() && d.is<A::FunctionDecl>()) {
            auto body = d.as<A::FunctionDecl>().body();
            if (body) run.checkedBodies.push_back(body.value().node());
        }
    }

    for (auto& [tag, rule] : run.annotations) {
        located(rule, [&] {
            auto it = run.callables.find(rule.handler().name());
            auto fn = it == run.callables.end() || it->second.size() != 1 ? nullptr : it->second.front().function;
            if (!fn || it->second.front().comptime || !fn->signature.parameters.empty() || fn->signature.result.kind != I::TypeKind::Void)
                throw std::invalid_argument("Expected local func() -> Void handler for @" + tag);
            for (auto mod : run.sources.at(fn).modifiers())
                if (run.annotations.contains(mod.name()))
                    throw std::invalid_argument("Annotated handler for @" + tag);
        });
    }
    for (auto& [name, decl] : run.pending) {
        if (run.callables.contains(name)) throw std::invalid_argument("Duplicate constant: " + name);
        if (!run.globals.contains(name)) located(decl, [&] { t.read(decl.name()); });
    }

    run.layoutsReady = true;
    for (auto d : runtime)
        if (d.is<A::RecordSpecialization>() || d.is<A::UnionDecl>() || d.is<A::StructDecl>())
            located(d, [&] { checkLayout(static_cast<const I::StructType&>(*run.namedTypes.at(recordName(d).name()))); });
    for (auto& [at, record] : run.pendingLayouts)
        located(at, [&] { checkLayout(*record); });
    run.pendingLayouts.clear();
    I::Declarations members;
    for (auto d : runtime) {
        if (d.is<A::EnumDecl>()) {
            auto type = run.namedTypes.at(d.as<A::EnumDecl>().name().name());
            members.push_back(&context.create<I::EnumDecl>(source(d), static_cast<const I::EnumType&>(*type)));
        } else if (d.is<A::RecordSpecialization>() || d.is<A::UnionDecl>() || d.is<A::StructDecl>()) {
            const auto& record = static_cast<const I::StructType&>(*run.namedTypes.at(recordName(d).name())).symbol;
            const auto& layout = builder.types.definition(builder.types.record(record));
            if (layout.isUnion) {
                auto check = [&](auto& self, const I::Type& type) -> void {
                    if (type.kind == I::TypeKind::Function)
                        throw std::invalid_argument("Union requires trivial fields: " + record.name);
                    if (auto array = dynamic_cast<const I::ArrayType*>(&type)) self(self, array->element);
                    if (auto nested = dynamic_cast<const I::StructType*>(&type))
                        for (auto field : context.definition(nested->symbol).fields) self(self, field->type);
                };
                check(check, builder.types.record(record));
            }
            members.push_back(&layout);
        } else if (d.is<A::FunctionDecl>()) {
            if (run.templates.contains(d.node()) || run.generators.contains(d.as<A::FunctionDecl>().name().name())) continue;
            located(d, [&] {
                auto fn = d.as<A::FunctionDecl>();
                const auto& callable = *run.declarations.at(fn.node());
                auto symbol = callable.function;
                if (callable.comptime) {
                    Translation compiler(run);
                    compiler.interpreting = true;
                    compiler.define(fn, *symbol);
                    return;
                }
                if (auto decl = t.define(fn, *symbol)) members.push_back(decl);
            });
        }
    }
    // Lifecycle declarations and recursive layout checks are complete here.
    for (auto& [symbol, fn] : run.sources) {
        const auto& sig = symbol->signature;
        if (sig.convention == I::Convention::Elite) continue;
        auto managedRecord = [&](const I::Type* t) {
            return t->kind == I::TypeKind::Struct && managed(*t);
        };
        if (managedRecord(&sig.result) || std::ranges::any_of(sig.parameters, managedRecord))
            throw LocatedError(fn.node()->source, "C ABI requires unmanaged records");
    }
    run.appendGenerated(members);
    return context.create<I::Module>({}, *run.module, std::move(members));
}

IRTranslate::Modules IRTranslate::translatePackage(I::IRContext& ctx, const std::string& entry,
                                                 const Loader& load) const {
    return translateUnits(ctx, {entry}, load, [](const auto&, const auto& path) { return Units{path}; });
}

// Keep dependency keys independent of the package's installation directory.
I::Binary::Dependencies Translation::Run::links(const IRTranslate::Modules& modules) const {
    I::Binary::Dependencies result;
    for (const auto& [path, targets] : fileImports.qualifiers)
        for (const auto& id : targets) {
            auto unit = fileImports.units.at(id);
            auto module = modules.at(id);
            // The linker's view also exposes host-only bodies. Never append
            // these to the actual target module sent to the backend.
            I::Declarations host;
            for (const auto& [key, choices] : unit->callables)
                for (const auto& choice : choices) {
                    if (!choice.comptime) continue;
                    auto fn = choice.function;
                    host.push_back(unit->definitions.contains(fn) ? unit->definitions.at(fn)
                                                                  : unit->interpreted.at(fn));
                }
            if (!host.empty()) {
                host.insert(host.end(), module->members.begin(), module->members.end());
                module = &context.create<I::Module>({}, *unit->module, std::move(host));
            }
            result.emplace(path + "/" + id.substr(id.find_last_of('/') + 1), module);
        }
    return result;
}

void Translation::Run::publish(const std::string& name, const I::Module& result,
                              const std::vector<A::Decl>& declarations,
                              const IRTranslate::Modules& modules, const IRTranslate::UnitIO& io) const {
    // Lifecycle and partial-evaluation rules currently consult their defining
    // syntax. Keep those units intact until these rules have a portable form.
    auto syntaxOnly = [&] { io.publish(name, {}, declarations); };
    // Factory-local nominal records need their declaration/argument key.
    // Until the image carries that key, replay the producer as one unit so
    // imported signatures and new applications resolve to the same record.
    if (!runtimeOnly.empty() || !families.empty() || records.size() != 0 || !interpreterOnly.empty() || !annotations.empty())
        return syntaxOnly();
    // Already materialized specializations may share generated declarations.
    // Preserve their generating unit when that relationship is not portable.
    for (auto& [fn, demand] : demands)
        if (!demand.variants.empty()) return syntaxOnly();
    std::vector<A::Decl> residual;
    I::Binary::Image image{&result};
    image.nextGenerated = serial;
    for (auto d : declarations) {
        if (d.is<A::ImportDecl>()) {
            image.imports.push_back(d.as<A::ImportDecl>().path());
            continue;
        }
        if (d.is<A::RecordSpecialization>() || d.is<A::LifecycleDecl>()) return syntaxOnly();
        // Metadata records have no runtime declaration in the typed image.
        if (d.is<A::StructDecl>() && metaRecords.contains(d.as<A::StructDecl>().name().name())) {
            residual.push_back(d);
            continue;
        }
        if (d.is<A::StructDecl>() || d.is<A::UnionDecl>() || d.is<A::EnumDecl>()) continue;
        if (auto it = this->declarations.find(d.node()); it != this->declarations.end() &&
            !demands.contains(it->second->function)) continue;
        residual.push_back(d);
    }
    for (const auto& [key, overloads] : callables) {
        for (const auto& c : overloads) {
            if (c.generic || demands.contains(c.function)) continue;
            const I::Symbol* symbol = c.function;
            bool visible = c.exported;
            if (c.record) {
                symbol = &c.record->symbol;
                visible = exports.contains(key);
            }
            if (!symbol) return syntaxOnly();
            if (c.comptime) image.compileTime.push_back(interpreted.at(c.function));
            I::Binary::Binding binding{key, symbol, visible, c.comptime};
            for (auto& p : c.parameters)
                binding.parameters.push_back({p.name, p.mode, p.type, p.fallback});
            image.bindings.push_back(std::move(binding));
        }
    }
    try {
        io.publish(name, I::Binary::encode(image, links(modules)), residual);
    } catch (const I::Binary::Unsupported&) {
        syntaxOnly();
    }
}

void Translation::Run::install(const I::Binary::Image& image) {
    I::TypeContext types(context);
    serial = image.nextGenerated;
    for (auto d : image.runtime->members) {
        if (auto fn = dynamic_cast<const I::FunctionDecl*>(d))
            definitions.emplace(&fn->function, fn);
        else if (auto record = dynamic_cast<const I::StructDecl*>(d)) {
            const auto& type = types.record(record->record);
            if (record->record.name.starts_with("$record$")) {
                ShapeKey key;
                for (auto field : record->fields) key.emplace_back(field->name, field->type.id);
                registerShape(std::move(key), type, *record);
            } else namedTypes.emplace(record->record.name, &type);
        } else if (auto e = dynamic_cast<const I::EnumDecl*>(d))
            namedTypes.emplace(e->symbol.name, &e->type);
    }
    // The evaluator can resolve these bodies, but they are not runtime members.
    for (auto fn : image.compileTime) definitions.emplace(&fn->function, fn);
    for (auto& b : image.bindings) {
        auto& c = callables[b.name].emplace_back();
        c.module = module;
        c.exported = b.exported;
        c.comptime = b.comptime;
        if (auto fn = dynamic_cast<const I::FunctionSymbol*>(b.symbol)) {
            c.function = fn;
            c.definingUnit = this;
            if (!fn->signature.parameters.empty() &&
                fn->signature.parameters.front()->kind == I::TypeKind::RuntimeType) {
                c.parameter = dynamic_cast<const I::TypeParameter*>(&fn->signature.result);
                for (auto t : fn->signature.parameters)
                    if (auto p = dynamic_cast<const I::TypeParameter*>(t)) c.parameter = p;
                if (!c.parameter) {
                    auto& tag = context.create<I::TypeParameterSymbol>({}, "$T", module);
                    c.parameter = &context.create<I::TypeParameter>({}, tag);
                }
            }
        } else c.record = &types.record(dynamic_cast<const I::TypeSymbol&>(*b.symbol));
        for (auto& p : b.parameters) c.parameters.push_back({p.name, p.type, p.fallback, p.mode});
        if (b.exported) exports[b.name].push_back(&c);
    }
}

const I::Module& Translation::checkSemantics(const I::Module& module) {
    auto& view = run.semantic;
    std::set<Run*> visited;
    std::function<void(Run&)> registerUnit = [&](Run& unit) {
        if (!unit.root || !visited.insert(&unit).second) return;
        view.index(unit.root);
        view.files[unit.root] = unit.module->name;
        for (auto& [_, dep] : unit.fileImports.units) {
            if (dep->root) view.imports[unit.root].push_back(dep->root);
            registerUnit(*dep);
        }
        for (auto& [symbol, fn] : unit.sources) {
            view.declarations[symbol] = fn.node();
            view.types[fn.node()] = &symbol->signature.result;
        }
    };
    registerUnit(run);
    std::map<std::pair<std::string, std::string>, A::NodeRef> records;
    for (auto& [n, _] : view.ids) {
        if (n->schema().kind != A::StructDecl::kindName()) continue;
        auto root = view.enclosing(n, "root");
        records.emplace(std::pair{view.files[root], A::StructDecl(n).name().name()}, n);
    }
    for (auto& [site, ty] : view.types) {
        auto record = dynamic_cast<const I::StructType*>(ty);
        if (!record || !record->symbol.owner) continue;
        auto found = records.find({record->symbol.owner->name, record->symbol.name});
        if (found != records.end()) view.typeDecl[site] = found->second;
    }
    for (auto& [node, value] : view.values) {
        if (auto call = dynamic_cast<const I::DirectCallExpr*>(value); call && view.declarations.contains(&call->function)) {
            auto target = view.declarations.at(&call->function);
            view.binding[node] = target;
            if (node->schema().kind == A::CallExpr::kindName())
                view.binding[A::CallExpr(node).callee().node()] = target;
        }
    }
    using Id = SemanticContext::Id;
    const auto& integer = builder.types.integer(32);
    std::map<const I::IRNode*, std::pair<SemanticBuilder, Id>> edits;
    const auto& text = builder.types.primitive(I::TypeKind::String);
    const auto& boolean = builder.types.primitive(I::TypeKind::Bool);
    for (const auto& [key, units] : run.checks) {
        const auto& [rewrite, package, predicate] = key;
        const Callable* rule = nullptr;
        for (const auto& id : units) {
            const auto& functions = run.fileImports.units.at(id)->callables;
            auto found = functions.find(predicate);
            if (found == functions.end()) continue;
            for (auto& candidate : found->second) {
                if (candidate.record) continue;
                if (rule) throw std::invalid_argument("ambiguous semantic predicate " + predicate);
                rule = &candidate;
            }
        }
        if (!rule) throw std::invalid_argument("missing semantic predicate " + predicate);
        auto fn = rule->function;
        bool contextual = fn && fn->signature.parameters == I::Types{&integer};
        if (contextual && !rule->comptime)
            throw std::invalid_argument("Contextual semantic rule requires @comptime: " + predicate);
        if (!rule->exported || !fn || (rewrite && !contextual) ||
            (!contextual && fn->signature.parameters != I::Types{&text, &text}) ||
            &fn->signature.result != (rewrite ? static_cast<const I::Type*>(&integer) : &boolean))
            throw std::invalid_argument("expected public " + predicate +
                (rewrite ? "(Int) -> Int" : "(String, String) -> Bool or (Int) -> Bool"));

        std::function<void(A::NodeRef)> inspect = [&](A::NodeRef node) {
            const auto& schema = node->schema();
            auto kind = view.kind(node);
            auto type = view.type(node);
            auto id = view.index(node);
            SemanticBuilder plan{id, type, {}, 0, 0, {}};
            if (rewrite && kind == "BinaryExpr" && view.values.contains(node) &&
                dynamic_cast<const I::BinaryExpr*>(view.values.at(node))) {
                auto binary = A::BinaryExpr(node);
                plan.left = view.index(binary.left().node());
                plan.right = view.index(binary.right().node());
            }
            SemanticQuery query = [&](const std::string& method, const std::vector<CT::Value>& args) -> CT::Value {
                if (method != "semanticBuild") return view.query(method, args);
                if (!rewrite) throw LocatedError(node->source, "Read-only semantic check");
                return plan.build(args);
            };
            I::Values args;
            if (contextual) args.push_back(&builder.integer(integer, id));
            else for (auto& str : {kind, type})
                args.push_back(&context.create<I::StringConstant>(source(A::Syntax(node)), text, str));
            located(A::Syntax(node), [&] {
                auto result = evaluateValue(builder.call(*fn, args),
                    [&](const I::FunctionSymbol& f) -> const I::FunctionDecl& { return resolveBody(f, true); },
                    run.steps, run.depth, false, contextual ? &query : nullptr);
                if (!rewrite) {
                    if (!std::get<bool>(result)) throw LocatedError(node->source, predicate + " rejected " + kind);
                    return;
                }
                auto out = std::get<Id>(result);
                if (out == id) return;
                if (!plan.uses(out) && kind != "IntLiteral" && kind != "BoolLiteral")
                    throw std::invalid_argument("Dropped semantic IR input");
                if (!view.values.contains(node)) throw std::invalid_argument("Expected semantic IR value");
                if (!edits.try_emplace(view.values.at(node), std::move(plan), out).second)
                    throw std::invalid_argument("Conflicting semantic rewrites");
            });
            for (auto& field : schema.fields)
                if (field.type == A::Type::Child)
                    for (auto& v : node->get(field.name)) inspect(v.asChild());
        };
        for (auto& body : run.checkedBodies) inspect(body);
    }
    if (edits.empty()) return module;
    auto& changed = I::rewriteWithOriginal(context, module, [&](const I::IRNode& old, const I::IRNode& next) -> const I::IRNode& {
        auto it = edits.find(&old);
        if (it == edits.end()) return next;
        auto& result = it->second.first.emit(context, dynamic_cast<const I::ValueExpr&>(next), it->second.second);
        edits.erase(it);
        return result;
    });
    if (!edits.empty()) throw std::invalid_argument("Semantic rewrite target absent from runtime IR");
    return dynamic_cast<const I::Module&>(changed);
}

IRTranslate::Modules IRTranslate::translateUnits(I::IRContext& ctx, const Units& entries,
                                               const Loader& load, const Resolver& resolve,
                                               bool allowScript, const SemanticProviders& providers,
                                               const UnitIO* io) const {
    Modules modules;
    std::map<std::string, Translation::Run> scopes;
    std::vector<Insertion> insertions;
    std::vector<std::string> stack;
    std::function<void(const std::string&)> visit = [&](const std::string& name) {
        const int state = io && io->visit ? io->visit(name, false)
                        : modules.contains(name) ? 1 : scopes.contains(name) ? -1 : 0;
        if (state == 1) {
            if (!modules.contains(name)) throw std::logic_error("Unfinished import: " + name);
            return;
        }
        if (state == -1) {
            std::string chain;
            for (const auto& item : stack) chain += item + " -> ";
            throw std::invalid_argument("Import cycle: " + chain + name);
        }
        if (state != 0 || scopes.contains(name)) throw std::logic_error("Invalid import state: " + name);
        stack.push_back(name);
        auto root = A::Syntax(load(name));
        const auto& symbol = ctx.create<I::ModuleSymbol>({}, name);
        auto& run = scopes.try_emplace(name, *this, ctx, &symbol).first->second;
        run.insertions = &insertions;
        auto directory = [](const std::string& file) { return file.substr(0, file.rfind('/') + 1); };
        run.namespaces.load = [&, name, directory](NamespaceIndex& index, const std::string& path) {
            for (const auto& unit : resolve(name, path)) {
                visit(unit);
                index.import(scopes.at(unit).namespaces, path, directory(name) == directory(unit));
            }
        };
        // Keep resolution available to nested blocks and imported macro bodies.
        run.addImport = [&, name, directory](Translation::Imports& scope, const std::string& path) {
            if (scope.qualifiers.contains(path)) return;
            auto& targets = scope.qualifiers[path];
            for (const auto& unit : resolve(name, path)) {
                if (auto it = providers.find(unit); &scope == &run.fileImports && it != providers.end() &&
                    directory(name) != directory(unit)) {
                    if (it->second.ownership) {
                        if (!run.ownershipProvider.empty() && run.ownershipProvider != path)
                            throw std::invalid_argument("Conflicting ownership providers");
                        run.ownershipProvider = path;
                    }
                    for (auto& generator : it->second.generators)
                        run.moduleGenerators.emplace(path, generator);
                    for (const auto& [rewrite, predicate] : it->second.checks)
                        run.checks[{rewrite, directory(unit), predicate}].insert(unit);
                }
                visit(unit);
                targets.insert(unit);
                scope.units.emplace(unit, &scopes.at(unit));
                if (directory(name) == directory(unit)) scope.peers.insert(&scopes.at(unit));
                if (&scope == &run.fileImports) {
                    run.namespaces.import(scopes.at(unit).namespaces, path, directory(name) == directory(unit));
                }
                run.lifecycle.importBindings(scopes.at(unit).lifecycle);
            }
            if (targets.empty()) throw std::invalid_argument("Empty import: " + path);
        };
        // Resolve original imports before expansion, including the exports
        // restored from binary packages. Expansion may add further imports.
        if (io && io->expand && root.is<A::Program>()) {
            for (auto item : root.as<A::Program>().statements())
                if (item.is<A::ImportDecl>()) run.addImport(run.fileImports, item.as<A::ImportDecl>().path());
            UnitIO::Providers functions, types;
            for (auto& [id, dep] : run.fileImports.units) {
                for (auto& [key, _] : dep->exports)
                    if (run.fileImports.accessible(*dep, key)) functions[key].insert(id);
                for (auto& [key, _] : dep->namedTypes)
                    if (run.fileImports.accessible(*dep, key)) types[key].insert(id);
            }
            // Expansion precedes declaration lowering. Evaluate only on demand,
            // in a separate scope with the same type context and resolved imports.
            // Its provisional declarations must never become module exports.
            std::unique_ptr<Translation::Run> early;
            auto environment = [&]() -> Translation::Run& {
                if (early) return *early;
                early = std::make_unique<Translation::Run>(*this, ctx, &symbol);
                early->fileImports = run.fileImports;
                early->templateValues = run.templateValues = std::make_shared<I::Values>();
                Translation t(*early);
                std::vector<A::FunctionDecl> helpers;
                auto scalar = [&](A::TypeExpr type) {
                    return type.is<A::NamedType>() &&
                        I::builtinType(t.builder.types, type.as<A::NamedType>().name());
                };
                for (auto item : root.as<A::Program>().statements()) {
                    if (item.is<A::EnumDecl>()) {
                        early->namespaces.scopes.try_emplace(item.node());
                        t.declareType(item.as<A::EnumDecl>());
                    }
                    if (item.is<A::ConstDecl>()) {
                        auto d = item.as<A::ConstDecl>();
                        early->pending.emplace(d.name().name(), d);
                    }
                    if (!item.is<A::FunctionDecl>()) continue;
                    auto fn = item.as<A::FunctionDecl>();
                    if (!fn.body()) continue;
                    auto id = fn.name().name();
                    if (metaType(fn.result(), false)) early->generators.emplace(id, fn);
                    else if (std::ranges::any_of(fn.modifiers(), [](auto m) { return m.name() == "comptime"; }) &&
                             scalar(fn.result()) && std::ranges::all_of(fn.parameters(), [&](auto p) {
                                 return scalar(p.type()) && p.modifiers().empty();
                             })) {
                        ++early->counts[id];
                        early->namespaces.scopes.try_emplace(fn.node());
                        helpers.push_back(fn);
                    }
                }
                // These types are local to the evaluator. A source declaration
                // can supply its own discriminants without exporting builtins.
                auto configEnum = [&](const std::string& id, std::vector<std::string> names) {
                    if (early->namedTypes.contains(id) || types.contains(id)) return;
                    const auto& type = ctx.create<I::TypeSymbol>({}, id, &symbol);
                    std::vector<uint64_t> values;
                    for (size_t i = 0; i < names.size(); ++i) values.push_back(i);
                    early->namedTypes.emplace(id, &ctx.create<I::EnumType>({}, type, std::move(names),
                        t.builder.types.integer(32), std::move(values)));
                };
                configEnum("Platform", {"Windows", "MacOS", "Linux"});
                configEnum("Arch", {"X86_64", "ARM64", "X86", "ARM", "RV32", "RV64"});
                configEnum("Endian", {"Little", "Big"});
                configEnum("ABI", {"SysV", "MSVC", "Darwin", "GNU", "Musl", "EABI"});
                configEnum("BuildMode", {"Debug", "Release"});
                for (auto fn : helpers) t.prescan(fn);
                return *early;
            };
            TemplateEvaluation evaluation;
            evaluation.activate = [&](A::Program selected) {
                // Rebuild the provisional environment with the selected
                // signatures before evaluating any template arguments.
                early.reset();
                root = selected;
                for (auto item : selected.statements())
                    if (item.is<A::ImportDecl>()) run.addImport(run.fileImports, item.as<A::ImportDecl>().path());
            };
            evaluation.elements = [&](const A::Registry& registry, A::Expr expr) {
                Translation t(environment());
                t.interpreting = true;
                const auto& value = t.fold(t.expression(expr));
                auto array = dynamic_cast<const I::ArrayExpr*>(&value);
                if (!array) throw std::invalid_argument("Expected a compile-time array");
                auto list = constantSyntax(registry, expr, *array).as<A::ListNode>();
                std::vector<A::Expr> items;
                for (auto item : list.items()) items.emplace_back(item.node());
                return items;
            };
            evaluation.condition = [&](A::Expr expr) {
                Translation t(environment());
                t.interpreting = true;
                auto result = dynamic_cast<const I::BoolConstant*>(&t.fold(t.expression(expr)));
                if (!result) throw std::invalid_argument("Expected a compile-time Bool");
                return result->value;
            };
            // Register ordinary signatures only when requested as values. Their
            // bodies need not be executable by the compile-time evaluator.
            std::set<std::string> scanned;
            auto scanFunction = [&](A::Expr expr) {
                if (!expr.is<A::Identifier>()) return;
                auto id = expr.as<A::Identifier>().name();
                if (!scanned.insert(id).second) return;
                auto& env = environment();
                std::vector<A::FunctionDecl> candidates;
                for (auto item : root.as<A::Program>().statements()) {
                    if (!item.is<A::FunctionDecl>()) continue;
                    auto fn = item.as<A::FunctionDecl>();
                    if (fn.name().name() != id || env.namespaces.scopes.contains(fn.node())) continue;
                    env.namespaces.scopes.try_emplace(fn.node());
                    ++env.counts[id];
                    candidates.push_back(fn);
                }
                for (auto fn : candidates) Translation(env).prescan(fn);
            };
            evaluation.infer = [&](const A::Registry& registry, const std::vector<A::Syntax>& params,
                                   size_t missing, const std::function<A::Expr(size_t)>& argument) {
                Translation t(environment());
                t.interpreting = true;
                return inferTemplatePrefix(registry, params, missing, t.builder.types,
                    [&](size_t i) -> const I::Type& { return t.placeholder(i); },
                    [&](size_t i) -> const I::Type& {
                        auto expr = argument(i);
                        scanFunction(expr);
                        if (expr.is<A::MemberExpr>() && !t.referenceName(expr).empty()) {
                            auto choices = t.lookupCallee(expr);
                            if (choices.size() == 1 && choices.front()->function)
                                return choices.front()->function->signature;
                        }
                        return t.expression(expr).type;
                    });
            };
            // Resolve only records reachable from an argument annotation.
            // Other records may depend on templates yet to be expanded.
            auto prepareRecord = [&](auto& self, Translation& t, A::TypeExpr syntax) -> void {
                if (!syntax.is<A::NamedType>()) return;
                auto id = syntax.as<A::NamedType>().name();
                auto& env = environment();
                if (env.namedTypes.contains(id) || I::builtinType(t.builder.types, id)) return;
                for (auto item : root.as<A::Program>().statements()) {
                    if (!item.is<A::StructDecl>()) continue;
                    auto record = item.as<A::StructDecl>();
                    if (record.name().name() != id || !record.body()) continue;
                    env.namespaces.scopes.try_emplace(item.node());
                    t.declareType(record);
                    for (auto field : record.body().value().statements()) {
                        if (!field.is<A::VarDecl>()) continue;
                        auto type = field.as<A::VarDecl>().type();
                        if (type) self(self, t, type.value());
                    }
                    t.prescan(record);
                    return;
                }
            };
            evaluation.value = [&](const A::Registry& registry, A::Expr expr, A::TypeExpr annotation, TypeSystem::InstanceKey& key) {
                Translation t(environment());
                t.interpreting = true;
                prepareRecord(prepareRecord, t, annotation);
                const auto& target = t.type(annotation);
                if (target.kind == I::TypeKind::Function) scanFunction(expr);
                const auto& input = t.checkedExpression(expr, target);
                if (&input.type != &target)
                    throw std::invalid_argument("Expected " + (annotation.is<A::NamedType>()
                                                ? annotation.as<A::NamedType>().name() : I::typeName(target)) +
                                                ", got " + I::typeName(input.type));
                if (expr.is<A::LambdaExpr>() && target.kind == I::TypeKind::Function) {
                    // bindValues has frozen constant captures and rejected
                    // references to runtime locals. Recreate the lambda with
                    // its checked signature in the final module.
                    key.arguments.emplace_back(std::vector<TypeSystem::InstanceKey::Scalar>{
                        std::string("lambda"), target.id, A::print(*expr.node())});
                    return A::Expr(A::TypedConstant(registry, annotation, expr));
                }
                if (auto ref = dynamic_cast<const I::FunctionRefExpr*>(&input)) {
                    if (!expr.is<A::Identifier>() && !expr.is<A::MemberExpr>())
                        throw std::invalid_argument("Expected a named function");
                    key.arguments.emplace_back(std::vector<TypeSystem::InstanceKey::Scalar>{
                        std::string("function"), ref->function.id, target.id});
                    // Preserve the defining import and signature in portable
                    // syntax. The early IR symbol cannot survive ELP replay.
                    if (expr.is<A::Identifier>() && ref->function.owner && ref->function.owner != &symbol) {
                        for (const auto& [path, ids] : run.fileImports.qualifiers) {
                            if (!ids.contains(ref->function.owner->name)) continue;
                            A::Expr package = A::Identifier(registry, path.substr(0, path.find('.')));
                            for (auto dot = path.find('.'); dot != std::string::npos;) {
                                auto begin = dot + 1;
                                dot = path.find('.', begin);
                                package = A::MemberExpr(registry, package, A::Identifier(registry, path.substr(begin, dot - begin)));
                            }
                            expr = A::MemberExpr(registry, package, expr.as<A::Identifier>());
                            break;
                        }
                    }
                    return A::Expr(A::TypedConstant(registry, annotation, expr));
                }
                const auto& value = t.fold(input);
                if (!dynamic_cast<const I::ConstantExpr*>(&value) && !dynamic_cast<const I::ArrayExpr*>(&value)
                    && !dynamic_cast<const I::ConstructExpr*>(&value))
                    throw std::invalid_argument("Expected a compile-time template constant");
                if (target.kind == I::TypeKind::Enum || target.kind == I::TypeKind::Struct) {
                    key.bind(target);
                    std::vector<TypeSystem::InstanceKey::Scalar> fields;
                    Translation::Run::appendKey(fields, value);
                    key.arguments.emplace_back(std::move(fields));
                    // Rebind nominal types in the receiving module rather than
                    // leaking a provisional type from the evaluator.
                    return constantSyntax(registry, expr, value);
                }
                std::vector<TypeSystem::InstanceKey::Scalar> leaves;
                Translation::Run::appendKey(leaves, value);
                key.arguments.emplace_back(std::move(leaves));
                // Published syntax may be replayed in another IR context.
                // Only that path needs a portable, explicitly typed literal.
                if (io->publishing(name))
                    return A::Expr(A::TypedConstant(registry, annotation, constantSyntax(registry, expr, value)));
                auto& bindings = *run.templateValues;
                bindings.push_back(&value);
                return A::Expr(A::BoundConstant(registry, bindings.size() - 1));
            };
            evaluation.type = [&](A::TypeExpr syntax) -> const I::Type* {
                Translation t(environment());
                if (syntax.is<A::NamedType>()) {
                    auto id = syntax.as<A::NamedType>().name();
                    if (auto type = t.namedType(id)) return type;
                    if (!types.contains(id) && id.find('.') == std::string::npos) return nullptr;
                } else if (syntax.is<A::ApplyType>()) {
                    auto path = syntax.as<A::ApplyType>().name();
                    auto dot = path.rfind('.');
                    if (!t.generator(path.substr(dot + 1), dot == std::string::npos ? "" : path.substr(0, dot),
                                     Translation::GeneratorKind::Type)) return nullptr;
                } else return nullptr;
                // Local records and generated layouts may not exist until the
                // resulting declarations are lowered. Defer those to that pass.
                try { return &t.type(syntax); }
                catch (const std::invalid_argument&) { return nullptr; }
            };
            root = A::Syntax(io->expand(name, root.node(), functions, types, evaluation));
        }
        run.root = root.node();
        std::vector<A::Decl> declarations;
        bool script = false;
        if (root.is<A::Module>()) declarations = root.as<A::Module>().declarations();
        else {
            auto items = root.as<A::Program>().statements();
            // A standalone script can also import modules. Imported files always
            // retain module semantics, even if reached through a local import.
            bool hasFunctionOrRecord = false, hasImport = false, hasStatement = false;
            for (auto item : items) {
                if (item.is<A::NamespaceDecl>() || item.is<A::VisibleDecl>() || item.is<A::ExpansionDecl>() || item.is<A::GenericStructDecl>() || item.is<A::RecordSpecialization>() ||
                    item.is<A::FunctionDecl>() || item.is<A::UnionDecl>() || item.is<A::StructDecl>() || item.is<A::EnumDecl>()) hasFunctionOrRecord = true;
                else if (item.is<A::ImportDecl>()) hasImport = true;
                else if (!item.is<A::MacroDecl>() && !item.is<A::VarDecl>()) hasStatement = true;
            }
            script = allowScript && entries.size() == 1 && name == entries.front() &&
                     !hasFunctionOrRecord && (!hasImport || hasStatement);
            for (auto stmt : items)
                if (!script || stmt.is<A::ImportDecl>()) declarations.emplace_back(stmt.node());
        }

        for (auto d : declarations)
            if (d.is<A::ImportDecl>()) run.addImport(run.fileImports, d.as<A::ImportDecl>().path());
        try {
            auto bytes = io ? io->loadIR(name) : std::string_view{};
            const I::Module* restored = nullptr;
            if (!bytes.empty()) {
                for (auto& path : I::Binary::imports(bytes)) run.addImport(run.fileImports, path);
                auto image = I::Binary::decode(bytes, ctx, symbol, run.links(modules));
                run.install(image);
                restored = image.runtime;
            }
            // An archive already includes its generated declarations.
            if (restored || (io && io->archived && io->archived(name)))
                run.moduleGenerators.clear();
            Translation t(run);
            auto result = restored;
            if (!restored || !declarations.empty()) {
                result = script ? &t.script(root.as<A::Program>()) : &t.lowerModule(declarations);
                if (restored) {
                    auto members = restored->members;
                    members.insert(members.end(), result->members.begin(), result->members.end());
                    result = &ctx.create<I::Module>({}, symbol, std::move(members));
                }
            }
            modules.emplace(name, result);
            // A checked client may still replace values after late specializations.
            if (io && io->publishing(name) && run.checks.empty())
                run.publish(name, *result, run.expanded, modules, *io);
        } catch (LocatedError& error) {
            if (!error.unit.empty()) throw;
            if (error.sourceUnit.empty() || error.sourceUnit == name) {
                auto it = run.expansionSites.find(error.range.begin);
                if (it != run.expansionSites.end()) it->second->describe(error);
            }
            throw LocatedError(name, error);
        } catch (const std::invalid_argument& error) {
            throw std::invalid_argument(name + ": " + error.what());
        }
        if (io && io->visit) io->visit(name, true);
        stack.pop_back();
    };
    for (const auto& entry : entries) visit(entry);
    // An importer may request another variant after its dependency was lowered.
    for (auto& [name, unit] : scopes) {
        Translation(unit).checkStages();
        if (unit.generated.empty()) continue;
        auto members = modules.at(name)->members;
        unit.appendGenerated(members);
        modules.at(name) = &ctx.create<I::Module>({}, *unit.module, std::move(members));
    }
    for (auto& [name, module] : modules) {
        auto& unit = scopes.at(name);
        auto analyze = [&](const PassManager& pipeline) {
            try {
                module = &pipeline.run(ctx, *module);
            } catch (LocatedError& error) {
                // Nested insertions finish first. Resolve only on failure.
                for (const auto& trace : insertions)
                    if (trace.begin <= error.nodeId && error.nodeId < trace.end) trace.describe(error);
                throw LocatedError(name, error);
            }
        };
        if (!unit.fileImports.qualifiers.contains("dataflow")) {
            analyze(passes);
            continue;
        }
        Translation t(unit);
        auto& provider = t.visible.imported("checkAccess", &Translation::Run::exports, "dataflow rule", "dataflow");
        const auto& rules = provider.exports.at("checkAccess");
        if (rules.size() != 1 || !rules.front()->function)
            throw std::invalid_argument("Expected one dataflow.checkAccess function");
        const auto& fn = *rules.front()->function;
        const auto& integer = t.builder.types.integer(32);
        const auto& boolean = t.builder.types.primitive(I::TypeKind::Bool);
        const auto& text = t.builder.types.primitive(I::TypeKind::String);
        const I::Types inputs{&text, &integer, &boolean, &boolean, &integer, &integer};
        if (fn.signature.parameters != inputs || &fn.signature.result != &boolean)
            throw std::invalid_argument("Expected dataflow.checkAccess(string, Int, Bool, Bool, Int, Int) -> Bool");
        auto pipeline = passes;
        pipeline.addCheck("dataflow.checkAccess", [&](ModuleAnalyses& analyses) {
            forEachAccess(analyses, [&](const VariableGraph::Point& p, bool assigned, bool live,
                                        size_t definitions, size_t uses) {
                auto& at = p.node->origin;
                auto& call = t.builder.call(fn, {
                    &ctx.create<I::StringConstant>(at, text, p.binding->name),
                    &t.builder.integer(integer, static_cast<int>(p.kind)),
                    &ctx.create<I::BoolConstant>(at, boolean, assigned),
                    &ctx.create<I::BoolConstant>(at, boolean, live),
                    &t.builder.integer(integer, definitions), &t.builder.integer(integer, uses)});
                auto result = dynamic_cast<const I::BoolConstant*>(&t.fold(call));
                if (!result) throw std::invalid_argument("dataflow.checkAccess must return Bool");
                if (!result->value) throw LocatedError(*p.node, "rejected access to " + p.binding->name);
            });
        });
        if (auto it = provider.exports.find("checkValue"); it != provider.exports.end()) {
            const I::Types expected{&text, &integer, &boolean, &integer, &integer, &boolean};
            auto policy = it->second.size() == 1 ? it->second.front()->function : nullptr;
            if (!policy || policy->signature.parameters != expected || &policy->signature.result != &boolean)
                throw std::invalid_argument("Expected dataflow.checkValue(string, Int, Bool, Int, Int, Bool) -> Bool");
            pipeline.addCheck("dataflow.checkValue", [&, policy](ModuleAnalyses& analyses) {
                forEachValue(analyses, [&](const VariableGraph::Point& p, std::optional<Interval> range, bool escapes) {
                    const auto& at = p.node->origin;
                    auto& call = t.builder.call(*policy, {
                        &ctx.create<I::StringConstant>(at, text, p.binding->name),
                        &t.builder.integer(integer, static_cast<int>(p.kind)),
                        &ctx.create<I::BoolConstant>(at, boolean, range.has_value()),
                        &t.builder.integer(integer, range ? range->low : 0),
                        &t.builder.integer(integer, range ? range->high : 0),
                        &ctx.create<I::BoolConstant>(at, boolean, escapes)});
                    auto& result = dynamic_cast<const I::BoolConstant&>(t.fold(call));
                    if (!result.value) throw LocatedError(*p.node, "rejected value of " + p.binding->name);
                });
            });
        }
        analyze(pipeline);
    }
    // As in the bootstrap driver, finish core analysis before invoking policies.
    for (auto& [name, unit] : scopes) {
        if (unit.checks.empty()) continue;
        try {
            modules.at(name) = &Translation(unit).checkSemantics(*modules.at(name));
            if (io && io->publishing(name))
                unit.publish(name, *modules.at(name), unit.expanded, modules, *io);
        } catch (const LocatedError& error) {
            throw LocatedError(name, error);
        } catch (const std::invalid_argument& error) {
            throw std::invalid_argument(name + ": " + error.what());
        }
    }
    return modules;
}

const I::Module& IRTranslate::translateMain(I::IRContext& ctx, A::Program program) const {
    const auto& owner = ctx.create<I::ModuleSymbol>({}, "Elite");
    Translation::Run run(*this, ctx, &owner);
    return passes.run(ctx, Translation(run).script(program));
}

const I::Module& Translation::script(A::Program program) {
    auto& t = *this;
    auto& ctx = context;
    const auto& owner = *run.module;
    const auto& integer = t.builder.types.integer(32);
    const auto& sig = t.builder.types.function({}, integer, I::Convention::C);
    const auto& main = ctx.create<I::FunctionSymbol>({}, "main", sig, &owner);
    t.localOwner = t.function = &main;
    auto items = run.namespaces.bindLocals(context, program.statements());
    for (auto s : items)
        if (s.is<A::MacroDecl>()) t.prescan(s.as<A::MacroDecl>());
    std::vector<A::Stmt> itemsToLower;
    for (auto s : items)
        if (!s.is<A::MacroDecl>()) itemsToLower.push_back(s);
    const auto& body = t.block(itemsToLower);
    t.checkOwnership(body);
    auto code = body.statements;
    code.push_back(&ctx.create<I::ReturnStmt>({}, main, &t.builder.integer(integer, 0), body.onFallthrough));
    const auto& block = ctx.create<I::BlockStmt>({}, std::move(code));
    const auto& fn = ctx.create<I::FunctionDecl>({}, main, I::Parameters{}, &block);
    return ctx.create<I::Module>({}, owner, I::Declarations{&fn});
}

const I::BlockStmt& IRTranslate::translate(I::IRContext& ctx, A::Program program) const {
    Translation::Run run(*this, ctx);
    Translation t(run);
    std::vector<A::Stmt> code;
    for (auto s : run.namespaces.bindLocals(ctx, program.statements())) {
        if (s.is<A::MacroDecl>()) t.prescan(s.as<A::MacroDecl>());
        else code.push_back(s);
    }
    const auto& block = t.block(code);
    I::verify(block);
    checkDefiniteAssignment(block);
    return block;
}

const I::ValueExpr& IRTranslate::translate(I::IRContext& ctx, A::Expr e) const {
    Translation::Run run(*this, ctx);
    const auto& value = Translation(run).expression(e);
    I::verify(value);
    return value;
}

template<class RuleMap, class Node>
static decltype(auto) dispatch(Translation& t, const RuleMap& rules, Node node) {
    SourceScope scope(t.builder, node);
    return located(node, [&]() -> decltype(auto) {
        auto it = rules.find(node.kind());
        if (it == rules.end()) throw std::invalid_argument("Missing translation rule: " + node.kind());
        const auto& result = it->second(t, node);
        t.context.check(result);
        return result;
    });
}

const I::ValueExpr& Translation::expression(A::Expr e) {
    const auto& result = located(e, [&]() -> const I::ValueExpr& {
        if (auto value = reflect(e)) {
            if (auto constant = runtimeConstant(*value)) return *constant;
            throw std::invalid_argument("Reflection result requires a compile-time context");
        }
        return dispatch(*this, run.pass.expressions, e);
    });
    run.note(e, result);
    return result;
}

const I::Stmt& Translation::statement(A::Stmt s) {
    const auto& result = dispatch(*this, run.pass.statements, s);
    if (!run.checks.empty()) {
        if (auto local = dynamic_cast<const I::VariableDeclStmt*>(&result)) {
            run.semantic.types[s.node()] = &local->variable.type;
            run.semantic.declarations[&local->variable] = s.node();
        }
    }
    return result;
}

// The defining module supplies operations. Imported copies of a rule retain
// the original type and function identities, including through a diamond.
bool Translation::managed(const I::Type& type, std::optional<Event> event) const {
    if (run.lifecycle.empty()) return false;
    if (event ? !run.lifecycle.handlers(type, *event).empty() : run.lifecycle.contains(type)) return true;
    if (auto array = dynamic_cast<const I::ArrayType*>(&type)) return managed(array->element, event);
    if (auto record = dynamic_cast<const I::StructType*>(&type))
        for (auto field : context.definition(record->symbol).fields)
            if (managed(field->type, event)) return true;
    return false;
}

namespace {
bool endsWith(std::string_view name, std::string_view suffix) {
    return name.size() >= suffix.size() && name.substr(name.size() - suffix.size()) == suffix;
}

const I::FieldSymbol* fieldEnding(const I::StructDecl& layout, std::string_view suffix) {
    for (auto field : layout.fields)
        if (endsWith(field->name, suffix)) return field;
    return nullptr;
}
}

const I::Stmt& Translation::lifetime(const I::PlaceExpr& place, Event event) {
    auto origin = builder.source();
    if (auto array = dynamic_cast<const I::ArrayType*>(&place.type)) {
        // Iterate instead of expanding a potentially large array into IR.
        if (array->length > INT64_MAX) throw std::invalid_argument("Managed array too large");
        const auto& type = builder.types.integer(64);
        const auto& index = context.create<I::LocalSymbol>(origin, "index", type, true, localOwner);
        const auto& i = builder.local(index);
        const auto& init = context.create<I::VariableDeclStmt>(origin, index, &builder.integer(type, 0));
        const auto& cond = context.create<I::CompareExpr>(origin, builder.types.primitive(I::TypeKind::Bool),
            I::CompareOp::Less, builder.load(i), builder.integer(type, array->length));
        const auto& step = context.create<I::PostfixExpr>(origin, i, I::BinaryOp::Add);
        const I::ValueExpr* offset = &builder.load(i);
        if (event == Event::Exit) offset = &builder.binary(I::BinaryOp::Subtract,
            builder.integer(type, static_cast<int64_t>(array->length) - 1), *offset);
        const auto& body = lifetime(builder.index(place, *offset), event);
        const auto& label = context.create<I::LabelSymbol>(origin, "lifetime", localOwner);
        return context.create<I::ForStmt>(origin, label, init, cond, step, body);
    }
    const auto& record = dynamic_cast<const I::StructType&>(place.type);
    const auto& handlers = run.lifecycle.handlers(place.type, event);
    // A copy constructor owns the entire result, including its fields. The
    // destination still holds borrowed bits, even for a const subobject.
    if (event == Event::Copied && !handlers.empty()) {
        auto* fn = handlers.begin()->second;
        if (fn->signature.result.kind != I::TypeKind::Void) {
            auto& copy = builder.call(*fn, {&builder.load(place)});
            return context.create<I::ExprStmt>(origin, builder.assign(place, copy));
        }
    }
    const auto& layout = context.definition(record.symbol);
    I::Statements actions;
    auto appendHandlers = [&] {
        for (auto& [priority, fn] : run.lifecycle.handlers(place.type, event)) {
            const auto& load = builder.load(place);
            // Compiler-generated guarded drops are not user reads of moved storage.
            if (event == Event::Exit && !run.ownershipProvider.empty()) run.ownership.implicitDrops.insert(&load);
            const auto& call = builder.call(*fn, {&load});
            actions.push_back(&context.create<I::ExprStmt>(origin, call));
        }
    };
    // Overlapping union fields are inactive unless a tagged owner selects one.
    if (layout.isUnion) {
        if (managed(place.type, event) && run.lifecycle.handlers(place.type, event).empty())
            throw std::invalid_argument("Managed union requires a tagged owner: " + record.symbol.name);
        appendHandlers();
        if (actions.size() == 1) return *actions.front();
        return context.create<I::BlockStmt>(origin, std::move(actions));
    }
    // Reverse the field order on exit, never the declared handler priorities.
    auto fields = layout.fields;
    if (event == Event::Exit) std::reverse(fields.begin(), fields.end());
    const I::FieldSymbol* tag = fieldEnding(layout, "$present");
    bool resultTag = false;
    if (!tag) {
        tag = fieldEnding(layout, "$ok");
        resultTag = tag != nullptr;
    }
    const auto* payload = fieldEnding(layout, "$payload");
    const bool tagged = tag && payload && dynamic_cast<const I::StructType*>(&payload->type) &&
        context.definition(static_cast<const I::StructType&>(payload->type).symbol).isUnion;
    auto appendFields = [&] {
        for (auto field : fields) {
            if (tagged && field == payload) continue;
            if (managed(field->type, event))
                actions.push_back(&lifetime(builder.field(place, field->name), event));
        }
    };
    auto appendPayload = [&] {
        if (!tagged || !managed(payload->type, event)) return;
        const auto& data = builder.field(place, payload->name);
        const auto& storage = context.definition(static_cast<const I::StructType&>(payload->type).symbol);
        auto payloadAction = [&](std::string_view suffix) -> const I::Stmt* {
            auto field = fieldEnding(storage, suffix);
            if (!field || !managed(field->type, event)) return nullptr;
            return &lifetime(builder.field(data, field->name), event);
        };
        const auto& cond = builder.load(builder.field(place, tag->name));
        if (resultTag) {
            auto yes = payloadAction("$value");
            auto no = payloadAction("$error");
            if (yes && no) actions.push_back(&context.create<I::IfStmt>(origin, cond, *yes, no));
            else if (yes) actions.push_back(&context.create<I::IfStmt>(origin, cond, *yes));
            else if (no) {
                const auto& missing = context.create<I::UnaryExpr>(
                    origin, builder.types.primitive(I::TypeKind::Bool), I::UnaryOp::Not, cond);
                actions.push_back(&context.create<I::IfStmt>(origin, missing, *no));
            }
            return;
        }
        if (auto yes = payloadAction("$some"))
            actions.push_back(&context.create<I::IfStmt>(origin, cond, *yes));
    };
    if (event != Event::Exit) {
        if (event == Event::Copied && !tagged && std::any_of(fields.begin(), fields.end(), [&](auto field) {
                return !field->writable && managed(field->type, event);
            })) {
            I::Values values;
            for (auto field : fields)
                values.push_back(&own(builder.load(builder.field(place, field->name))));
            auto& init = builder.construct(record, std::move(values));
            actions.push_back(&context.create<I::ExprStmt>(origin, builder.assign(place, init)));
        } else appendFields();
        appendPayload();
    }
    appendHandlers();
    if (event == Event::Exit) {
        appendPayload();
        appendFields();
    }
    if (actions.size() == 1) return *actions.front();
    return context.create<I::BlockStmt>(origin, std::move(actions));
}

// A checked move transfers the exit action to the destination. A per-binding
// flag keeps previously emitted returns, loop exits and reinitialization correct.
const I::LocalSymbol* Translation::liveFlag(const I::LocalSymbol& variable) const {
    for (auto scope = this; scope; scope = scope->parent)
        if (auto it = scope->liveFlags.find(&variable); it != scope->liveFlags.end()) return it->second;
    return nullptr;
}

const I::Stmt& Translation::releaseOwner(const I::PlaceExpr& place) {
    const auto& action = lifetime(place, Event::Exit);
    if (auto local = dynamic_cast<const I::LocalRefExpr*>(&place))
        if (auto flag = liveFlag(local->variable))
            return context.create<I::IfStmt>(place.origin, builder.load(builder.local(*flag)), action);
    return action;
}

const I::Stmt& Translation::registerOwner(const I::VariableDeclStmt& decl) {
    auto& local = decl.variable;
    const I::CleanupStmt* action = nullptr;
    if (managed(local.type, Event::Exit)) {
        if (!run.ownershipProvider.empty()) {
            auto& boolean = builder.types.primitive(I::TypeKind::Bool);
            liveFlags.emplace(&local, &context.create<I::LocalSymbol>(decl.origin, "$live." + local.name,
                                                                      boolean, true, localOwner));
        }
        action = &cleanup(releaseOwner(builder.local(local)));
        registered.push_back(action);
    }
    owners.emplace(&local, action);
    return decl;
}

void Translation::appendLocal(I::Statements& stmts, const I::Stmt& stmt) {
    if (auto decl = dynamic_cast<const I::VariableDeclStmt*>(&stmt)) {
        if (auto flag = liveFlag(decl->variable)) {
            auto& initial = context.create<I::BoolConstant>(stmt.origin, flag->type, true);
            stmts.push_back(&context.create<I::VariableDeclStmt>(stmt.origin, *flag, &initial));
        }
    }
    stmts.push_back(&stmt);
}

// Fixed arrays and fields share their enclosing storage. Heap elements
// and dereferences refer to separately managed storage.
static const I::PlaceExpr& storageRoot(const I::PlaceExpr& place) {
    if (auto field = dynamic_cast<const I::FieldRefExpr*>(&place)) return storageRoot(field->object);
    if (auto item = dynamic_cast<const I::IndexExpr*>(&place);
        item && (item->object.type.kind == I::TypeKind::Array || item->object.type.kind == I::TypeKind::Slice)) return storageRoot(item->object);
    return place;
}

template<class Update>
const I::ValueExpr& Translation::updatePlace(const I::PlaceExpr& target, Update update) {
    if (managed(target.type)) {
        auto root = dynamic_cast<const I::LocalRefExpr*>(&storageRoot(target));
        auto scope = this;
        while (scope && (!root || !scope->owners.contains(&root->variable))) scope = scope->parent;
        if (!scope) throw std::invalid_argument("Managed reassignment requires owned local storage");
        if (!target.writable) throw std::invalid_argument("Invalid assignment");
    }
    if (dynamic_cast<const I::LocalRefExpr*>(&target) || dynamic_cast<const I::ParameterRefExpr*>(&target))
        return update(target);

    // Capture the destination before the RHS. Drop and store must use exactly
    // the same element even if computing its index has visible side effects.
    auto& address = builder.addressOf(target);
    auto& temp = context.create<I::LocalSymbol>(target.origin, "$slot", address.type, false, localOwner);
    auto& slot = context.create<I::DereferenceExpr>(target.origin, target.type, target.writable,
                                                    builder.load(builder.local(temp)));
    return builder.let(temp, address, update(slot));
}

const I::ValueExpr& Translation::replace(const I::PlaceExpr& target, const I::ValueExpr& rhs, bool move) {
    if (!managed(target.type)) return builder.assign(target, rhs);
    if (!function && localOwner) throw std::invalid_argument("Cannot defer managed reassignment");
    auto local = dynamic_cast<const I::LocalRefExpr*>(&target);
    if (&rhs.type != &target.type) throw std::invalid_argument("Invalid assignment");
    // Evaluate and retain the incoming value before releasing the old one.
    const auto& tmp = context.create<I::LocalSymbol>(target.origin, "replacement", target.type, false, localOwner);
    I::Statements actions;
    if (managed(target.type, Event::Exit)) actions.push_back(&releaseOwner(target));
    if (auto flag = local ? liveFlag(local->variable) : nullptr) {
        auto& yes = context.create<I::BoolConstant>(target.origin, flag->type, true);
        actions.push_back(&context.create<I::ExprStmt>(target.origin, builder.assign(builder.local(*flag), yes)));
    }
    auto& body = context.create<I::BlockStmt>(target.origin, std::move(actions));
    // A managed replacement transfers ownership to the destination.
    auto& store = context.create<I::AssignExpr>(target.origin, builder.types.primitive(I::TypeKind::Void),
                                                 target, builder.load(builder.local(tmp)));
    return builder.let(tmp, move ? rhs : own(rhs), context.create<I::BlockExpr>(target.origin, body, store));
}

const I::CleanupStmt& Translation::cleanup(const I::Stmt& action) {
    if (!region) region = &context.create<I::LabelSymbol>(action.origin, "cleanup", localOwner);
    return context.create<I::CleanupStmt>(action.origin, *region, action);
}

// Calls and constructors yield owned values. A load borrows storage. Retain
// only when that borrow crosses into another owning binding or return value.
const I::ValueExpr& Translation::own(const I::ValueExpr& value) {
    if (value.type.kind == I::TypeKind::Slice)
        throw std::invalid_argument("Cannot store a borrowed slice in an owning value");
    if (!dynamic_cast<const I::LoadExpr*>(&value)) return value;
    return notifyBinding(value, Event::Copied);
}

const I::ValueExpr& Translation::notifyBinding(const I::ValueExpr& value, Event event) {
    if (!managed(value.type, event)) return value;
    auto origin = value.origin;
    const auto& tmp = context.create<I::LocalSymbol>(origin, "binding", value.type, event == Event::Copied, localOwner);
    const auto& place = builder.local(tmp);
    const auto& action = lifetime(place, event);
    const auto& body = context.create<I::BlockStmt>(origin, I::Statements{&action});
    const auto& copy = context.create<I::BlockExpr>(origin, body, builder.load(place));
    return builder.let(tmp, value, copy);
}

I::Cleanups Translation::cleanups(bool loopExit) const {
    I::Cleanups actions;
    for (auto scope = this; scope; scope = scope->parent) {
        if (loopExit && scope->loop != loop) break;
        actions.insert(actions.end(), scope->registered.rbegin(), scope->registered.rend());
    }
    return actions;
}

const I::Stmt& Translation::branch(A::Stmt item) {
    Translation scope(run, this);
    if (item.is<A::DeferStmt>()) return scope.block({item});
    const auto& stmt = scope.statement(item);
    if (scope.registered.empty()) return stmt;
    I::Statements statements;
    scope.appendLocal(statements, stmt);
    return context.create<I::BlockStmt>(source(item), std::move(statements), scope.registered);
}

const I::BlockStmt& Translation::block(const std::vector<A::Stmt>& items, I::Statements stmts) {
    for (size_t index = 0; index < items.size(); ++index) {
        auto item = items[index];
        if (item.is<A::ImportDecl>()) {
            located(item, [&] {
                if (!run.addImport) throw std::invalid_argument("Missing package loader");
                run.addImport(visible, item.as<A::ImportDecl>().path());
            });
            continue;
        }
        if (item.is<A::ConstDecl>()) {
            auto decl = item.as<A::ConstDecl>();
            auto name = decl.name().name();
            located(item, [&] {
                auto value = metaConstant(decl);
                if (symbols.contains(name) || !symbols.emplace(name, value ? *value : Meta{&foldConstant(decl)}).second)
                    throw std::invalid_argument("Duplicate constant: " + name);
            });
            continue;
        }
        if (item.is<A::VarDecl>() && located(item, [&] { return bindConstant(item.as<A::VarDecl>()); }))
            continue;
        auto previous = currentStatements;
        currentStatements = std::span<const A::Stmt>(items).subspan(index);
        const auto& lowered = statement(item);
        currentStatements = previous;
        appendLocal(stmts, lowered);
        // Snapshot only after registration. Earlier exits must not run this action.
        if (auto cleanup = dynamic_cast<const I::CleanupStmt*>(&lowered))
            registered.push_back(cleanup);
    }
    I::Cleanups normal(registered.rbegin(), registered.rend());
    return context.create<I::BlockStmt>(builder.source(), std::move(stmts), std::move(normal));
}

static std::pair<std::string, std::string> qualifiedName(A::MemberExpr member) {
    auto path = member.object();
    std::string suffix;
    while (path.is<A::MemberExpr>()) {
        auto part = path.as<A::MemberExpr>();
        suffix = "." + part.member().name() + suffix;
        path = part.object();
    }
    return {identifier(path) + suffix, member.member().name()};
}

const I::Type& Translation::reflectionTarget(A::Expr expr) {
    if (expr.is<A::CallExpr>()) {
        auto call = expr.as<A::CallExpr>();
        std::string family;
        if (auto unit = recordFamily(call.callee(), family)) {
            I::Types args;
            for (auto arg : call.arguments()) args.push_back(&reflectionTarget(arg));
            return *instantiateRecord(*unit, family, args, expr).record;
        }
    }
    if (auto value = evaluate(expr)) {
        if (auto type = std::get_if<const I::Type*>(&*value)) return **type;
        throw std::invalid_argument("Expected a compile-time Type");
    }
    if (expr.is<A::MemberExpr>()) {
        auto [package, name] = qualifiedName(expr.as<A::MemberExpr>());
        return *visible.imported(name, &Run::namedTypes, "type", package).namedTypes.at(name);
    }
    if (expr.is<A::Identifier>()) {
        auto name = identifier(expr);
        if (lookup(name) || run.globals.contains(name) || run.pending.contains(name))
            throw std::invalid_argument("Expected a type, use typeOf(" + name + ") for a value");
        return *visible.imported(name, &Run::namedTypes, "type").namedTypes.at(name);
    }
    throw std::invalid_argument("Expected a compile-time Type");
}

Translation::Candidates Translation::candidates(const std::string& name, const std::string& package) const {
    Candidates result;
    if (package.empty()) {
        if (auto it = run.callables.find(name); it != run.callables.end())
            for (auto& fn : it->second) result.push_back(&fn);
    } else if (!visible.qualifiers.contains(package)) {
        throw std::invalid_argument("Unknown package: " + package);
    }
    for (auto& [path, dep] : visible.units) {
        if (!package.empty() && !visible.qualifiers.at(package).contains(path)) continue;
        if (!visible.accessible(*dep, name)) continue;
        if (auto it = dep->exports.find(name); it != dep->exports.end())
            result.insert(result.end(), it->second.begin(), it->second.end());
    }
    return result;
}

Translation::Candidates Translation::lookupCallee(A::Expr callee) {
    auto [package, name] = callee.is<A::MemberExpr>() ? qualifiedName(callee.as<A::MemberExpr>())
                                                    : std::pair{std::string{}, identifier(callee)};
    if (package.empty()) {
        if (auto binding = lookup(name)) {
            if (auto arg = std::get_if<Argument>(binding))
                return arg->caller.lookupCallee(arg->syntax);
            throw std::invalid_argument("Not callable: " + name);
        }
    }
    auto result = candidates(name, package);
    if (result.empty())
        throw std::invalid_argument("Unknown function: " + (package.empty() ? "" : package + ".") + name);
    return result;
}

static A::Expr unsignedOperand(A::Expr expr) {
    if (expr.is<A::UnaryExpr>()) {
        auto unary = expr.as<A::UnaryExpr>();
        if (unary.op() == "-" || unary.op() == "+") return unary.operand();
    }
    return expr;
}

static bool numericLiteral(A::Expr expr) {
    auto atom = unsignedOperand(expr);
    return atom.is<A::IntLiteral>() || atom.is<A::WideIntLiteral>() || atom.is<A::FloatLiteral>();
}

static std::string borrowMode(A::Expr expr) {
    if (!expr.is<A::UnaryExpr>()) return {};
    auto op = expr.as<A::UnaryExpr>().op();
    return op == "ref" || op == "mut ref" ? op : "";
}

static bool readonlyConversion(const I::Type& source, const I::Type& target) {
    auto from = dynamic_cast<const I::PointerType*>(&source);
    auto to = dynamic_cast<const I::PointerType*>(&target);
    return to && from && !to->writable && from->writable && &to->element == &from->element;
}

// Lower effectful arguments once. Context-dependent literals and lambdas
// receive their expected type only after choosing a signature.
const Translation::Callable& Translation::resolve(const std::string& name, const Candidates& choices,
                                                  const std::vector<A::Expr>& args, I::Values& values) {
    values.resize(args.size());
    std::vector<std::string> keywords;
    std::vector<A::Expr> operands;
    bool named = false;
    for (auto arg : args) {
        std::string keyword;
        if (arg.is<A::NamedArg>()) {
            named = true;
            keyword = arg.as<A::NamedArg>().name();
            arg = arg.as<A::NamedArg>().value();
        } else if (named) throw std::invalid_argument("Positional argument after named argument");
        auto i = operands.size();
        keywords.push_back(keyword);
        operands.push_back(arg);
        if (!values[i] && !arg.is<A::LambdaExpr>() && !arg.is<A::NullLiteral>() &&
            !arg.is<A::ListNode>() && !numericLiteral(arg))
            values[i] = borrowMode(arg).empty() ? &expression(arg) : &borrow(arg);
    }

    const Callable *best = nullptr, *tie = nullptr;
    std::tuple<bool, size_t, size_t> rank;
    for (auto fn : choices) {
        auto& params = fn->parameters;
        if (args.size() > params.size()) continue;
        std::vector<bool> used(params.size());
        size_t conversions = 0;
        bool matches = true;
        for (size_t i = 0; i < args.size(); ++i) {
            auto j = i;
            if (!keywords[i].empty())
                j = std::ranges::find(params, keywords[i], &Callable::Parameter::name) - params.begin();
            if (j == params.size() || used[j]) { matches = false; break; }
            used[j] = true;
            auto type = params[j].type;
            auto arg = operands[i];
            if (!params[j].mode.empty() && run.ownershipProvider.empty()) {
                type = &static_cast<const I::PointerType&>(*type).element;
                ++conversions;
            }
            if (values[i]) {
                matches = &values[i]->type == type;
                if (!matches && readonlyConversion(values[i]->type, *type) && params[j].mode.empty()) {
                    matches = true;
                    ++conversions;
                }
            }
            else if (arg.is<A::LambdaExpr>()) matches = type->kind == I::TypeKind::Function;
            else if (arg.is<A::NullLiteral>()) matches = type->kind == I::TypeKind::Pointer || cPointer(*type);
            else if (arg.is<A::ListNode>()) matches = type->kind == I::TypeKind::Array;
            else {
                bool floating = unsignedOperand(arg).is<A::FloatLiteral>();
                matches = type->kind == (floating ? I::TypeKind::Float : I::TypeKind::Integer);
                if (matches) {
                    // Only literals are probed here, never calls or other effectful expressions.
                    try { expected(arg, *type); }
                    catch (const std::invalid_argument&) { matches = false; }
                    conversions += floating ? type != &builder.types.floating() : type != &builder.types.integer(32);
                }
            }
            if (!matches) break;
        }
        for (size_t i = 0; matches && i < params.size(); ++i)
            if (!used[i] && !params[i].fallback) matches = false;
        if (!matches) continue;
        auto score = std::tuple{fn->module != run.module, conversions, params.size() - args.size()};
        if (!best || score < rank) {
            rank = score;
            best = fn;
            tie = nullptr;
        } else if (score == rank) tie = fn;
    }
    if (!best || tie) {
        if (tie && tie->module != best->module)
            throw std::invalid_argument("Ambiguous function: " + name + " in " + best->module->name + " and " + tie->module->name);
        std::vector<Actual> actual;
        for (size_t i = 0; i < operands.size(); ++i)
            actual.push_back({keywords[i], operands[i], literalType(operands[i]), values[i] ? &values[i]->type : nullptr});
        overloadError(name, tie ? Candidates{best, tie} : choices, actual, tie);
    }
    return *best;
}

const I::ValueExpr& Translation::bindArguments(I::Values values, const std::vector<size_t>& order,
    const Callable* direct, const std::function<const I::ValueExpr&(I::Values)>& invoke) {
    auto temporary = [&](const I::ValueExpr* v) {
        return !(direct && direct->record) && !dynamic_cast<const I::LoadExpr*>(v) && managed(v->type, Event::Exit);
    };
    if (std::is_sorted(order.begin(), order.end()) && !std::ranges::any_of(values, temporary))
        return invoke(std::move(values));
    auto original = values;
    std::vector<const I::LocalSymbol*> temps;
    I::Cleanups drops;
    for (auto i : order) {
        const auto& temp = context.create<I::LocalSymbol>(values[i]->origin,
                                                          direct && i < direct->parameters.size() ? direct->parameters[i].name : "argument",
                                                          values[i]->type, false, localOwner);
        temps.push_back(&temp);
        const auto& place = builder.local(temp);
        if (temporary(values[i])) drops.push_back(&cleanup(lifetime(place, Event::Exit)));
        values[i] = &builder.load(place);
    }
    const I::ValueExpr* result = &invoke(std::move(values));
    if (!drops.empty()) {
        std::reverse(drops.begin(), drops.end());
        const auto& block = context.create<I::BlockStmt>(builder.source(), I::Statements{}, std::move(drops));
        result = &context.create<I::BlockExpr>(builder.source(), block, *result);
    }
    for (std::size_t i = order.size(); i-- > 0;)
        result = &builder.let(*temps[i], *original[order[i]], *result);
    return *result;
}

bool Translation::isDescriptor(A::Expr expr) const {
    if (!descriptor || !expr.is<A::Identifier>()) return false;
    auto binding = lookup(identifier(expr));
    auto symbol = binding ? std::get_if<const I::VariableSymbol*>(binding) : nullptr;
    return symbol && *symbol == descriptor;
}

const I::Type& Translation::typeArgument(A::Expr expr) {
    if (isDescriptor(expr)) return refinement ? *refinement : *parameter;
    const auto& actual = reflectionTarget(expr);
    checkRuntimeType(actual);
    return actual;
}

void Translation::checkRuntimeType(const I::Type& actual) {
    // Erased copies currently have no custom copy/drop protocol.
    auto plain = [&](auto& self, const I::Type& t) -> bool {
        if (managed(t)) return false;
        switch (t.kind) {
        case I::TypeKind::Bool: case I::TypeKind::Integer: case I::TypeKind::Float:
        case I::TypeKind::String: case I::TypeKind::Enum: return true;
        case I::TypeKind::Struct:
            for (auto field : context.definition(static_cast<const I::StructType&>(t).symbol).fields)
                if (!self(self, field->type)) return false;
            return true;
        case I::TypeKind::Array: return self(self, static_cast<const I::ArrayType&>(t).element);
        default: return false;
        }
    };
    if (!plain(plain, actual)) throw std::invalid_argument("Runtime type requires a plain copyable value");
}

const I::ValueExpr& Translation::genericCall(const I::FunctionSymbol& fn, const std::vector<A::Expr>& args) {
    if (args.empty()) throw std::invalid_argument("Missing runtime type argument");
    const auto& sig = fn.signature;
    const auto& actual = typeArgument(args.front());
    const I::ValueExpr& tag = isDescriptor(args.front()) ? expression(args.front()) :
        context.create<I::TypeValueExpr>(source(args.front()), *sig.parameters.front(), actual);
    if (args.size() == 1 && sig.parameters.size() > 1) {
        if (sig.result.kind != I::TypeKind::Parameter ||
            !std::all_of(sig.parameters.begin() + 1, sig.parameters.end(),
                         [&](auto p) { return p == &sig.result; }))
            throw std::invalid_argument("Partial binding requires homogeneous T arguments and result");
        const auto& bound = builder.types.function(I::Types(sig.parameters.size() - 1, &actual),
                                                    actual, aggregate(&actual) ? I::Convention::Elite : I::Convention::C);
        return context.create<I::BoundGenericExpr>(builder.source(), bound, fn, tag);
    }
    if (args.size() != sig.parameters.size()) throw std::invalid_argument("Wrong generic argument count");
    I::Values values;
    for (size_t i = 1; i < args.size(); ++i) {
        auto formal = sig.parameters[i];
        const auto& target = formal->kind == I::TypeKind::Parameter ? actual : *formal;
        values.push_back(&checkedExpression(args[i], target));
    }
    return context.create<I::GenericCallExpr>(builder.source(), actual, fn, tag, std::move(values));
}

const I::ValueExpr& Translation::call(A::CallExpr syntax) {
    auto callee = syntax.callee();
    if (callee.is<A::MemberExpr>()) {
        auto member = callee.as<A::MemberExpr>();
        if (member.member().name() == "get" && member.object().is<A::Identifier>()) {
            auto value = constant(identifier(member.object()));
            if (auto field = value ? std::get_if<Field>(value) : nullptr) {
                auto args = syntax.arguments();
                if (args.size() != 1 || !field->record)
                    throw std::invalid_argument("Field.get expects a reflected field and one record");
                auto& base = projectionBase(args.front());
                if (&base.type != field->record)
                    throw std::invalid_argument("Field.get receiver does not match reflected record");
                return builder.load(builder.field(base, field->name));
            }
        }
    }
    std::string family;
    if (callee.is<A::CallExpr>()) {
        auto inner = callee.as<A::CallExpr>();
        if (auto unit = recordFamily(inner.callee(), family)) {
            I::Types args;
            for (auto arg : inner.arguments()) args.push_back(&reflectionTarget(arg));
            return apply(instantiateRecord(*unit, family, args, inner), syntax.arguments());
        }
    }
    if (auto unit = recordFamily(callee, family)) {
        I::Values prepared;
        auto& ctor = recordConstructor(*unit, family, syntax, prepared);
        return apply(ctor, syntax.arguments(), prepared);
    }
    auto convert = [&](const Meta& target, A::Expr operand) -> const I::ValueExpr& {
        auto type = std::get_if<const I::Type*>(&target);
        if (!type) throw std::invalid_argument("Expected Type as conversion target");
        if (operand.is<A::IntLiteral>() || operand.is<A::WideIntLiteral>() || operand.is<A::FloatLiteral>() ||
            operand.is<A::UnaryExpr>()) {
            const auto& value = expected(operand, **type);
            if (&value.type == *type && (value.type.kind == I::TypeKind::Integer || value.type.kind == I::TypeKind::Float))
                return value;
            return builder.numericCast(value, **type);
        }
        return builder.numericCast(expression(operand), **type);
    };
    // Resolve a computed callee once, including type and function generators.
    const I::ValueExpr* generated = nullptr;
    if (auto value = evaluate(callee); value &&
        !(callee.is<A::Identifier>() && run.namedTypes.contains(identifier(callee)))) {
        if (auto rule = std::get_if<ConstraintValue>(&*value)) {
            auto args = syntax.arguments();
            if (args.size() != 1) throw std::invalid_argument("Constraint expects one Type");
            // Resolve the operand in the combinator, the rule in its original generic.
            bool ok = rule->matches(reflectionTarget(args.front()));
            return context.create<I::BoolConstant>(source(syntax), builder.types.primitive(I::TypeKind::Bool), ok);
        }
        if (auto fn = std::get_if<const I::FunctionSymbol*>(&*value)) {
            generated = &context.create<I::FunctionRefExpr>(source(callee), **fn);
        } else {
            auto args = syntax.arguments();
            if (auto t = std::get_if<const I::Type*>(&*value)) {
                auto record = dynamic_cast<const I::StructType*>(*t);
                // A type generator may have built the layout in a dependency.
                if (record && record->symbol.owner != run.module)
                    for (auto& [_, unit] : visible.units)
                        if (auto it = unit->constructors.find(record); it != unit->constructors.end())
                            return apply(it->second, {args.begin(), args.end()});
                if (auto it = run.constructors.find(record); it != run.constructors.end())
                    return apply(it->second, {args.begin(), args.end()});
            }
            if (args.size() != 1) throw std::invalid_argument("Type conversion expects one argument");
            return convert(*value, args.front());
        }
    }
    bool indirect = !callee.is<A::Identifier>() && !callee.is<A::MemberExpr>();
    if (callee.is<A::Identifier>()) {
        auto name = identifier(callee);
        indirect = lookup(name) || run.globals.contains(name) || run.pending.contains(name);
        if (name == "replace" && !run.ownershipProvider.empty() && !shadowsBuiltin(name)) {
            auto args = syntax.arguments();
            if (args.size() != 2 || args[0].is<A::NamedArg>() || args[1].is<A::NamedArg>())
                throw std::invalid_argument("replace expects a destination and a replacement value");
            if (!function && localOwner) throw std::invalid_argument("Cannot defer managed replacement");
            auto& target = place(args[0]);
            if (!managed(target.type))
                throw std::invalid_argument("replace requires a managed destination");
            return updatePlace(target, [&](const I::PlaceExpr& slot) -> const I::ValueExpr& {
                // Keep the owner fully initialized. Acquire the incoming value
                // before moving out the old one, even when it aliases the slot.
                auto& incoming = checkedExpression(args[1], slot.type);
                if (&incoming.type != &slot.type) throw std::invalid_argument("Replacement type mismatch");
                auto at = source(syntax);
                auto& next = context.create<I::LocalSymbol>(at, "$next", slot.type, false, localOwner);
                auto& old = context.create<I::LocalSymbol>(at, "$old", slot.type, false, localOwner);
                auto& take = notifyBinding(builder.load(slot), Event::Moved);
                auto& store = builder.assign(slot, builder.load(builder.local(next)));
                auto& stmt = context.create<I::ExprStmt>(at, store);
                auto& body = context.create<I::BlockStmt>(at, I::Statements{&stmt});
                auto& result = context.create<I::BlockExpr>(at, body, builder.load(builder.local(old)));
                return builder.let(next, own(incoming), builder.let(old, take, result));
            });
        }
        if ((name == "view" || name == "stringFromBytes") && !shadowsBuiltin(name)) {
            auto args = syntax.arguments();
            if (args.size() != 1) throw std::invalid_argument("Expected one argument to " + name);
            auto& value = expression(args.front());
            auto& text = builder.types.primitive(I::TypeKind::String);
            auto& bytes = builder.types.slice(builder.types.integer(8, false), false);
            bool borrow = name == "view";
            if (borrow ? &value.type != &text : &value.type != &bytes)
                throw std::invalid_argument(borrow ? "Expected String for view" : "Expected read-only Slice(UInt8)");
            const I::Type& result = borrow ? static_cast<const I::Type&>(bytes) : text;
            return context.create<I::SliceExpr>(source(syntax), result, value, nullptr, nullptr);
        }
        if (name == "len" && !shadowsBuiltin(name)) {
            auto args = syntax.arguments();
            if (args.size() != 1) throw std::invalid_argument("Expected one argument to len");
            const auto& object = expression(args.front());
            auto kind = object.type.kind;
            if (kind != I::TypeKind::String && kind != I::TypeKind::Array && kind != I::TypeKind::HeapArray &&
                kind != I::TypeKind::Slice)
                throw std::invalid_argument("Expected string or array in len");
            return context.create<I::UnaryExpr>(source(syntax), builder.types.integer(32),
                                                I::UnaryOp::Length, object);
        }
        if ((name == "cast" || name == "eval") && !shadowsBuiltin(name)) {
            auto args = syntax.arguments();
            if (name == "eval") {
                if (args.size() != 1 || args.front().is<A::NamedArg>())
                    throw std::invalid_argument("Expected eval(expression)");
                auto previous = std::exchange(interpreting, true);
                const auto& input = expression(args.front());
                interpreting = previous;
                // Only an explicit evaluator import opts this scope into the bootstrap path.
                auto kind = input.type.kind;
                bool aggregate = kind == I::TypeKind::Array || kind == I::TypeKind::Struct;
                if (aggregate || kind == I::TypeKind::Bool || kind == I::TypeKind::Integer ||
                    kind == I::TypeKind::Float || kind == I::TypeKind::String) {
                    for (auto path : {"library.compiler.evaluator", "compiler.evaluator"}) {
                        if (!visible.qualifiers.contains(path)) continue;
                        if (aggregate && managed(input.type))
                            throw std::invalid_argument("Compile-time result requires runtime lifecycle handlers");
                        auto owner = generator("evaluateBoundIR", path, GeneratorKind::Metadata);
                        if (!owner) throw std::invalid_argument("Missing evaluateBoundIR in evaluator module");
                        CT::Node bound{&input, [source = &run, imports = visible](const I::FunctionSymbol& fn)
                            -> const I::FunctionDecl& {
                            Translation compiler(*source);
                            compiler.visible = imports;
                            return compiler.resolveBody(fn, true);
                        }};
                        auto result = invokeGenerator(*owner, "evaluateBoundIR", {bound}, syntax.node()->source);
                        auto node = std::get_if<CT::Node>(&result);
                        auto value = node ? dynamic_cast<const I::ValueExpr*>(node->value) : nullptr;
                        // A generator can return arbitrary IR. Check every leaf before exposing
                        // the result to runtime code, without executing any residual expression.
                        auto closed = [&](auto& check, const I::ValueExpr& item, const I::Type& type) -> bool {
                            chargeIR();
                            if (&item.type != &type) return false;
                            if (auto array = dynamic_cast<const I::ArrayType*>(&type)) {
                                auto expr = dynamic_cast<const I::ArrayExpr*>(&item);
                                if (!expr || expr->elements.size() != array->length) return false;
                                for (auto element : expr->elements)
                                    if (!check(check, *element, array->element)) return false;
                                return true;
                            }
                            if (auto record = dynamic_cast<const I::StructType*>(&type)) {
                                auto expr = dynamic_cast<const I::ConstructExpr*>(&item);
                                const auto& layout = context.definition(record->symbol);
                                if (!expr || layout.isUnion || expr->elements.size() != layout.fields.size())
                                    return false;
                                for (size_t i = 0; i < layout.fields.size(); ++i)
                                    if (!check(check, *expr->elements[i], layout.fields[i]->type)) return false;
                                return true;
                            }
                            return dynamic_cast<const I::ConstantExpr*>(&item) != nullptr;
                        };
                        if (!value || !closed(closed, *value, input.type))
                            throw std::invalid_argument("Expected an eval constant of the original type");
                        return *value;
                    }
                }
                return fold(input);
            }
            if (args.size() != 2) throw std::invalid_argument("Expected cast(Type, value)");
            auto type = evaluate(args.front());
            if (!type) throw std::invalid_argument("Expected compile-time Type as first argument to cast");
            return convert(*type, args.back());
        }
    }
    // Bind in source order if signature order differs or a borrowed argument
    // needs temporary storage. The result is evaluated before any drops.
    auto invoke = [&](const I::ValueExpr& target) -> const I::ValueExpr& {
        auto signature = dynamic_cast<const I::FunctionType*>(&target.type);
        if (!signature) throw std::invalid_argument("Not callable");
        auto actual = syntax.arguments();
        if (actual.size() != signature->parameters.size()) throw std::invalid_argument("Wrong argument count");
        I::Values args;
        for (size_t i = 0; i < actual.size(); ++i)
            args.push_back(&checkedExpression(actual[i], *signature->parameters[i]));
        // Include the callee so side effects precede argument evaluation.
        args.insert(args.begin(), &target);
        std::vector<size_t> order;
        for (size_t i = 0; i < args.size(); ++i) order.push_back(i);
        return bindArguments(std::move(args), order, nullptr, [&](I::Values bound) -> const I::ValueExpr& {
            const auto& fn = *bound.front();
            bound.erase(bound.begin());
            return context.create<I::IndirectCallExpr>(source(syntax), fn, std::move(bound));
        });
    };
    if (indirect) return invoke(generated ? *generated : expression(callee));
    if (callee.is<A::MemberExpr>()) {
        auto member = callee.as<A::MemberExpr>();
        auto object = member.object();
        auto root = object;
        while (root.is<A::MemberExpr>()) root = root.as<A::MemberExpr>().object();
        // Leave package-qualified functions and ordinary receiver sugar alone.
        bool local = !root.is<A::Identifier>() ||
            (!visible.qualifiers.contains(identifier(root)) && lookup(identifier(root)) && !constant(identifier(root)));
        if (local) {
            auto& value = expression(object);
            auto record = dynamic_cast<const I::StructType*>(&value.type);
            if (record) {
                auto& fields = context.definition(record->symbol).fields;
                if (!fields.empty() && fields.front()->name == "$owner") {
                    auto method = member.member().name();
                    auto key = "$method$" + method;
                    bool slot = std::ranges::any_of(fields, [&](auto f) { return f->name == key; });
                    bool exact = std::ranges::any_of(fields, [](auto f) { return f->name == "$instance"; });
                    if (!slot && !exact)
                        throw std::invalid_argument("Unknown method: " + record->symbol.name + "." + method);
                    // A temporary receiver must stay alive through the call.
                    return bindArguments({&value}, {0}, nullptr, [&](I::Values args) -> const I::ValueExpr& {
                        auto& load = dynamic_cast<const I::LoadExpr&>(*args.front());
                        if (slot) return invoke(builder.load(builder.field(load.place, key)));
                        auto* impl = exactMethod(*record, method);
                        if (!impl)
                            throw std::invalid_argument("Unknown method: " + record->symbol.name + "." + method);
                        auto actual = syntax.arguments();
                        auto& signature = impl->signature;
                        if (actual.size() + 1 != signature.parameters.size())
                            throw std::invalid_argument("Wrong argument count");
                        I::Values bound{&builder.load(builder.field(load.place, "$instance"))};
                        std::vector<size_t> order{0};
                        for (size_t i = 0; i < actual.size(); ++i) {
                            bound.push_back(&checkedExpression(actual[i], *signature.parameters[i + 1]));
                            order.push_back(i + 1);
                        }
                        return bindArguments(std::move(bound), order, nullptr, [&](I::Values ready) -> const I::ValueExpr& {
                            return builder.call(*impl, std::move(ready));
                        });
                    });
                }
            }
        }
    }
    if (auto value = evaluate(syntax)) {
        if (auto fn = std::get_if<const I::FunctionSymbol*>(&*value))
            return context.create<I::FunctionRefExpr>(source(syntax), **fn);
        if (auto constant = runtimeConstant(*value)) return *constant;
        throw std::invalid_argument("Compile-time result in runtime position: " +
            (callee.is<A::Identifier>() ? identifier(callee) : callee.as<A::MemberExpr>().member().name()));
    }
    std::optional<A::Expr> receiver;
    if (callee.is<A::MemberExpr>()) {
        auto member = callee.as<A::MemberExpr>();
        auto object = member.object();
        auto root = object;
        while (root.is<A::MemberExpr>()) root = root.as<A::MemberExpr>().object();
        if (!root.is<A::Identifier>() || (!visible.qualifiers.contains(identifier(root)) &&
            lookup(identifier(root)) && !constant(identifier(root)))) {
            receiver = object;
            callee = member.member();
        }
    }
    auto choices = lookupCallee(callee);
    auto args = syntax.arguments();
    if (choices.size() == 1 && choices.front()->parameter) {
        auto& target = *choices.front();
        bool explicitType = !receiver && args.size() == target.parameters.size();
        // id(Int) is a bound function, id(42) an inferred call.
        if (!receiver && args.size() == 1)
            explicitType |= isDescriptor(args.front()) || target.parameters.size() != 2 || denotesType(args.front());
        if (explicitType) return genericCall(*target.function, args);
        auto projected = runtimePattern(target);
        if (interpreting && target.definingUnit->sources.contains(target.function)) {
            projected.generic = target.definingUnit->sources.at(target.function);
            projected.parameter = nullptr;
        }
        return resolveOverload({&projected}, args, receiver,
            syntax.node() == resultHint.node ? resultHint.type : nullptr, target.function->name);
    }
    if (!receiver && choices.size() == 1 && choices.front()->generic) {
        auto& candidate = *choices.front();
        auto count = candidate.variables.size();
        if (args.size() == count + candidate.parameters.size()) {
            I::Types bindings;
            for (size_t i = 0; i < count; ++i) {
                auto& t = reflectionTarget(args[i]);
                auto bound = solveBounds({&t}, candidate.variables[i].second, false, candidate.definingUnit);
                if (!bound) throw std::invalid_argument("Unsatisfied constraint for " + candidate.variables[i].first);
                bindings.push_back(bound);
            }
            auto concrete = candidate;
            concrete.function = &specialize(candidate, bindings);
            concrete.generic.reset();
            for (size_t i = 0; i < concrete.parameters.size(); ++i)
                concrete.parameters[i].type = concrete.function->signature.parameters[i];
            return apply(concrete, {args.begin() + count, args.end()});
        }
    }
    bool generic = std::ranges::any_of(choices, [](auto c) { return c->generic.has_value(); });
    if (generic || (inference() && choices.size() > 1 && std::ranges::none_of(choices, [](auto c) {
            return std::ranges::any_of(c->parameters, [](auto& p) { return !p.mode.empty(); });
        }))) {
        auto name = callee.is<A::MemberExpr>() ? callee.as<A::MemberExpr>().member().name() : identifier(callee);
        auto hint = syntax.node() == resultHint.node ? resultHint.type : nullptr;
        return resolveOverload(choices, args, receiver, hint, name);
    }
    if (choices.size() == 1) return apply(*choices.front(), args, {}, receiver);
    auto name = callee.is<A::MemberExpr>() ? callee.as<A::MemberExpr>().member().name() : identifier(callee);
    if (receiver) args.insert(args.begin(), *receiver);
    I::Values prepared;
    auto& target = resolve(name, choices, args, prepared);
    return apply(target, args, prepared);
}

const I::ValueExpr& Translation::borrow(A::Expr expr) {
    auto mode = borrowMode(expr);
    const auto& place = this->place(expr.as<A::UnaryExpr>().operand());
    if (mode == "mut ref" && !place.writable)
        throw std::invalid_argument("Cannot mutably borrow read-only storage");
    return context.create<I::BorrowExpr>(source(expr), builder.types.pointer(place.type, mode == "mut ref"), place);
}

void Translation::checkStages() const {
    for (auto symbol : run.interpreterOnly)
        if (symbol->name == "main" || run.residualUses.contains(symbol) || !run.interpreted.contains(symbol))
            throw std::invalid_argument(symbol->name + ": compile-time evaluation cannot access runtime storage");
    for (auto& [symbol, demand] : run.demands) {
        if (!run.sources.contains(symbol)) continue;
        if (symbol->name != "main" && !run.residualUses.contains(symbol) &&
            (!demand.variants.empty() || run.interpreted.contains(symbol) ||
             !run.declarations.at(run.sources.at(symbol).node())->staticParameters.empty()))
            continue;
        auto fn = run.sources.at(symbol);
        auto param = fn.parameters().at(demand.index);
        throw LocatedError(param.node()->source, symbol->name + ": compile-time argument required for " +
                           param.name().name() + ": cannot access runtime storage");
    }
}

const I::FunctionSymbol& Translation::specialize(const I::FunctionSymbol& original, I::Values& values,
                                                 std::vector<size_t>& order) {
    auto* owner = &run;
    if (original.owner != run.module) {
        for (auto& [path, unit] : visible.units)
            if (unit->module == original.owner) owner = unit;
    }
    auto sourceFn = owner->sources.find(&original);
    if (sourceFn == owner->sources.end()) return original;

    // A recursive edge can use an ordinary runtime function. A staged
    // function cannot leave an unresolved edge to its generic signature.
    if (auto it = owner->definitions.find(&original); it != owner->definitions.end()) {
        if (!it->second) owner->residualUses.insert(&original);
        return original;
    }
    Translation compiler(*owner);
    auto fn = sourceFn->second;
    if (compiler.define(fn, original)) return original;
    if (owner->interpreterOnly.contains(&original)) throw RequiredLocal();

    Known known;
    auto* symbol = &original;
    while (owner->demands.contains(symbol)) {
        auto& demand = owner->demands.at(symbol);
        const auto& value = fold(*values.at(demand.index), true);
        known.emplace(demand.index, &value);
        // Each demand fixes the argument type, including field order and array shape.
        std::vector<ScalarKey> parts;
        Run::appendKey(parts, value);
        auto [it, fresh] = demand.variants.try_emplace(std::move(parts), nullptr);
        if (fresh) {
            Run::Expansion guard(*owner);
            I::Types residual;
            for (size_t i = 0; i < values.size(); ++i)
                if (!known.contains(i)) residual.push_back(&values[i]->type);
            const auto& sig = builder.types.function(std::move(residual), original.signature.result);
            auto name = original.name + "$specialized" + std::to_string(owner->serial++);
            it->second = &context.create<I::FunctionSymbol>(source(fn), name, sig, owner->module);
            if (owner->runtimeOnly.contains(&original)) owner->runtimeOnly.insert(it->second);
            if (auto decl = compiler.define(fn, *it->second, known))
                owner->generated.push_back(decl);
        }
        symbol = it->second;
    }

    // Strip only the required constants. Keep the caller's evaluation
    // order for all residual arguments, including named arguments.
    std::vector<size_t> remap(values.size());
    I::Values residual;
    for (size_t i = 0; i < values.size(); ++i) {
        if (known.contains(i)) continue;
        remap[i] = residual.size();
        residual.push_back(values[i]);
    }
    std::erase_if(order, [&](size_t i) { return known.contains(i); });
    for (auto& i : order) i = remap[i];
    values = std::move(residual);
    return *symbol;
}

const I::ValueExpr& Translation::apply(const Callable& target, const std::vector<A::Expr>& arguments,
                                       const I::Values& prepared, std::optional<A::Expr> receiver) {
    if (target.record && builder.types.definition(*target.record).isUnion) {
        if (receiver || arguments.size() != 1 || !arguments.front().is<A::NamedArg>())
            throw std::invalid_argument("Union requires exactly one named field");
        auto arg = arguments.front().as<A::NamedArg>();
        auto origin = source(arg);
        const auto& temp = context.create<I::LocalSymbol>(origin, "$union", *target.record, true, localOwner);
        const auto& place = builder.local(temp);
        const auto& field = builder.field(place, arg.name());
        // A tagged owner later copies or drops this field, so the stored value
        // must already be an independent owner.
        const auto& value = own(checkedExpression(arg.value(), field.type));
        const auto& decl = context.create<I::VariableDeclStmt>(origin, temp, nullptr);
        const auto& store = context.create<I::ExprStmt>(origin, builder.assign(field, value));
        const auto& body = context.create<I::BlockStmt>(origin, I::Statements{&decl, &store});
        return context.create<I::BlockExpr>(origin, body, builder.load(place));
    }
    const auto& params = target.parameters;
    auto function = target.function;
    const auto& name = target.record ? target.record->symbol.name : target.function->name;
    auto invoke = [&](I::Values args) -> const I::ValueExpr& {
        if (target.record) return builder.construct(*target.record, std::move(args));
        return builder.call(*function, std::move(args));
    };
    const bool checked = !run.ownershipProvider.empty();
    bool implicitBorrow = false;
    I::Values values(params.size());
    std::vector<std::size_t> order;
    if (receiver) {
        if (!target.function || params.empty())
            throw std::invalid_argument("Expected a receiver parameter: " + name);
        values[0] = &checkedExpression(*receiver, *params[0].type);
        if (&values[0]->type != params[0].type)
            throw std::invalid_argument("Receiver type mismatch: " + name);
        order.push_back(0);
    }
    bool named = false;
    for (auto arg : arguments) {
        auto at = arg.node()->source;
        auto index = argumentIndex(params, arg, order.size(), named, &Callable::Parameter::name);
        if (arg.is<A::NamedArg>()) arg = arg.as<A::NamedArg>().value();
        if (index >= params.size() && function && function->signature.convention == I::Convention::CVariadic) {
            auto* extra = prepared.empty() ? &expression(arg) : prepared.at(index);
            if (!extra || (aggregate(&extra->type) && extra->type.kind != I::TypeKind::String) || extra->type.kind == I::TypeKind::Void ||
                extra->type.kind == I::TypeKind::Slice || extra->type.kind == I::TypeKind::HeapArray)
                throw std::invalid_argument("Expected scalar C variadic argument");
            values.push_back(extra);
            order.push_back(index);
            continue;
        }
        if (index >= params.size()) throw LocatedError(at, "Too many arguments: " + name);
        if (values[index]) throw LocatedError(at, "Duplicate argument: " + params[index].name);
        auto cached = prepared.empty() ? nullptr : prepared[order.size()];
        auto mode = borrowMode(arg);
        const auto& param = params[index];
        if (!checked && !param.mode.empty()) {
            // A plain caller has no reference syntax. The signature selects the
            // access mode. Preserve the identity of the original place.
            const auto& pointer = dynamic_cast<const I::PointerType&>(*param.type);
            const auto& value = cached ? *cached : checkedExpression(arg, pointer.element);
            auto load = dynamic_cast<const I::LoadExpr*>(&value);
            if (pointer.writable && (!load || !load->place.writable))
                throw LocatedError(at, "Expected writable storage for mut ref " + param.name);
            const I::PlaceExpr& place = load ? load->place :
                context.create<I::MaterializeExpr>(source(arg), value);
            values[index] = &context.create<I::BorrowExpr>(source(arg),
                builder.types.pointer(place.type, pointer.writable), place);
            implicitBorrow = true;
        } else {
            if (checked && !mode.empty() && param.mode.empty() && target.definingUnit &&
                target.definingUnit->ownershipProvider.empty() &&
                param.type->kind == I::TypeKind::Pointer) {
                // A legacy pointer has no lifetime promise. Only adapt it if
                // its definition uses the argument solely through dereference.
                const auto& definitions = target.definingUnit->definitions;
                auto it = definitions.find(target.function);
                auto definition = it == definitions.end() ? nullptr : it->second;
                if (!definition || !definition->body)
                    throw std::invalid_argument("Cannot verify pointer lifetime for " + name);
                try {
                    target.definingUnit->ownership.verifyPointer(*definition->body, *definition->parameters.at(index));
                } catch (const OwnershipError& error) {
                    throw LocatedError(arg.node()->source, std::string(error.what()) + " in " +
                                       target.definingUnit->module->name + ":" + std::to_string(error.at.line));
                }
            } else if (mode != param.mode) {
                throw LocatedError(at, "Borrow mode mismatch for " + param.name +
                                            (param.mode.empty() ? "" : ": expected " + param.mode));
            }
            if (cached && readonlyConversion(cached->type, *param.type))
                cached = &context.create<I::ConversionExpr>(source(arg), *param.type, I::Conversion::Upcast, *cached);
            values[index] = cached ? cached : mode.empty() ? &checkedExpression(arg, *param.type) : &borrow(arg);
        }
        if (&values[index]->type != param.type)
            throw mismatch(arg.node()->source, "Argument type mismatch: " + param.name, *param.type, values[index]->type);
        order.push_back(index);
    }
    for (std::size_t i = 0; i < params.size(); ++i) {
        if (!values[i]) values[i] = params[i].fallback;
        if (!values[i]) throw std::invalid_argument("Missing argument: " + params[i].name);
        if (&values[i]->type != params[i].type)
            throw std::invalid_argument("Argument type mismatch: " + params[i].name);
    }
    if (target.record)
        for (auto& value : values) value = &own(*value);
    else if (!interpreting && !target.comptime)
        function = &specialize(*function, values, order);
    const auto& call = bindArguments(std::move(values), order, function == target.function ? &target : nullptr, invoke);
    if (implicitBorrow) Translation(*target.definingUnit).checkOwnership(call);
    // Nested interpreter calls must see the caller's actual frame (including recursion).
    if (target.comptime && !interpreting) return fold(call, true);
    return call;
}

const I::ValueExpr& Translation::expected(A::Expr e, const I::Type& target) {
    auto literal = e;
    bool negative = false;
    if (e.is<A::UnaryExpr>()) {
        auto unary = e.as<A::UnaryExpr>();
        negative = unary.op() == "-";
        if (negative || unary.op() == "+") literal = unary.operand();
    }
    if (auto integer = dynamic_cast<const I::IntegerType*>(&target)) {
        SourceScope scope(builder, e);
        if (literal.is<A::IntLiteral>()) {
            auto n = literal.as<A::IntLiteral>().value();
            if (negative && n == INT64_MIN) throw std::invalid_argument("Integer literal out of range");
            return builder.integer(*integer, negative ? -n : n);
        }
        if (literal.is<A::WideIntLiteral>()) {
            auto text = literal.as<A::WideIntLiteral>().spelling();
            std::uint64_t n;
            auto end = text.data() + text.size();
            auto parsed = std::from_chars(text.data(), end, n);
            if (parsed.ec == std::errc{} && parsed.ptr == end && integer->bits == 64) {
                if (!negative && !integer->isSigned)
                    return context.create<I::UnsignedConstant>(source(e), target, n);
                if (negative && integer->isSigned && n == (std::uint64_t{1} << 63))
                    return builder.integer(*integer, INT64_MIN);
            }
            throw std::invalid_argument("Integer literal out of range");
        }
    }
    if (literal.is<A::FloatLiteral>() && target.kind == I::TypeKind::Float) {
        auto text = literal.as<A::FloatLiteral>().spelling();
        auto parse = [&](auto value) -> double {
            auto end = text.data() + text.size();
            auto parsed = std::from_chars(text.data(), end, value);
            if (parsed.ec != std::errc{} || parsed.ptr != end || !std::isfinite(value))
                throw std::invalid_argument("Float literal out of range: " + text);
            return negative ? -value : value;
        };
        auto n = static_cast<const I::FloatType&>(target).bits == 32 ? parse(0.0f) : parse(0.0);
        return context.create<I::FloatConstant>(source(e), target, n);
    }
    if (e.is<A::NullLiteral>() && (target.kind == I::TypeKind::Pointer || cPointer(target)))
        return context.create<I::NullConstant>(source(e), target);
    if (e.is<A::ListNode>()) {
        if (auto array = dynamic_cast<const I::ArrayType*>(&target)) {
            I::Values elements;
            auto collect = [&](auto& self, A::ListNode list, size_t axis) -> void {
                auto items = list.items();
                if (items.size() != array->shape[axis])
                    throw std::invalid_argument("Array length mismatch");
                for (auto item : items) {
                    if (axis + 1 < array->shape.size()) {
                        if (!item.is<A::ListNode>()) throw std::invalid_argument("Expected nested array");
                        self(self, item.as<A::ListNode>(), axis + 1);
                    } else {
                        const auto& element = checkedExpression(A::Expr(item.node()), array->element);
                        if (&element.type != &array->element)
                            throw std::invalid_argument("Array element type mismatch");
                        elements.push_back(&own(element));
                    }
                }
            };
            collect(collect, e.as<A::ListNode>(), 0);
            return context.create<I::ArrayExpr>(source(e), target, std::move(elements));
        }
    }
    const auto& value = expression(e);
    if (readonlyConversion(value.type, target))
        return context.create<I::ConversionExpr>(source(e), target, I::Conversion::Upcast, value);
    return value;
}

static bool isPlaceSyntax(A::Expr e) {
    return e.is<A::Identifier>() || e.is<A::MemberExpr>() || e.is<A::IndexExpr>() ||
           (e.is<A::UnaryExpr>() && e.as<A::UnaryExpr>().op() == "*");
}

const I::PlaceExpr& Translation::projectionBase(A::Expr e) {
    if (e.is<A::Identifier>()) {
        auto name = identifier(e);
        if (auto binding = lookup(name); binding && refinement) {
            auto variable = std::get_if<const I::VariableSymbol*>(binding);
            if (variable && &(*variable)->type == parameter)
                return context.create<I::MaterializeExpr>(source(e), expression(e));
        }
        if (constant(name) || (!lookup(name) && run.pending.contains(name)))
            return context.create<I::MaterializeExpr>(source(e), expression(e));
    }
    if (isPlaceSyntax(e)) {
        if (auto value = reflect(e))
            if (auto constant = runtimeConstant(*value))
                return context.create<I::MaterializeExpr>(source(e), *constant);
        return place(e);
    }
    const auto& value = expression(e);
    if (managed(value.type))
        throw std::invalid_argument("Bind a managed temporary before accessing its fields or elements");
    return context.create<I::MaterializeExpr>(source(e), value);
}

// Splicing can cross a lambda whose parameter shadows the quoted name.
// Forward captures by symbol identity, following the insertion site for
// runtime storage while keeping name lookup in the definition environment.
const I::PlaceExpr& Translation::reference(A::Expr e, const I::VariableSymbol& variable) {
    if (variable.owner == localOwner) {
        if (auto p = dynamic_cast<const I::ParameterSymbol*>(&variable))
            return context.create<I::ParameterRefExpr>(source(e), *p);
        return builder.local(dynamic_cast<const I::LocalSymbol&>(variable));
    }
    for (auto scope = this; scope; scope = scope->insertionSite ? scope->insertionSite : scope->parent) {
        if (!scope->lambdaFrame) continue;
        if (variable.type.kind == I::TypeKind::Slice)
            throw std::invalid_argument("Cannot capture a borrowed slice");
        if (variable.type.kind == I::TypeKind::Parameter || variable.type.kind == I::TypeKind::RuntimeType)
            throw std::invalid_argument("Cannot capture runtime generic storage");
        if (auto it = scope->captured.find(&variable); it != scope->captured.end())
            return context.create<I::ParameterRefExpr>(source(e), *it->second);
        const auto& outer = scope->parent->reference(e, variable);
        const auto& binding = context.create<I::ParameterSymbol>(source(e), variable.name, variable.type,
                                                                  false, scope->localOwner);
        scope->captured.emplace(&variable, &binding);
        scope->captures.push_back(&binding);
        scope->snapshots.push_back(&scope->parent->builder.load(outer));
        return context.create<I::ParameterRefExpr>(source(e), binding);
    }
    throw std::invalid_argument("Variable outside its lifetime: " + variable.name);
}

const I::PlaceExpr& Translation::place(A::Expr e) {
    SourceScope scopeOrigin(builder, e);
    auto dereference = [&](const I::ValueExpr& value) -> const I::PlaceExpr& {
        auto ptr = dynamic_cast<const I::PointerType*>(&value.type);
        if (!ptr || ptr->element.kind == I::TypeKind::Void)
            throw std::invalid_argument("Expected pointer to a value");
        return context.create<I::DereferenceExpr>(source(e), ptr->element, ptr->writable, value);
    };
    if (e.is<A::UnaryExpr>() && e.as<A::UnaryExpr>().op() == "*")
        return dereference(expression(e.as<A::UnaryExpr>().operand()));
    if (e.is<A::MemberExpr>()) {
        auto member = e.as<A::MemberExpr>();
        const auto& object = projectionBase(member.object());
        const auto& base = object.type.kind == I::TypeKind::Pointer ? dereference(builder.load(object)) : object;
        return located(member.member(), [&]() -> const I::PlaceExpr& {
            return builder.field(base, member.member().name());
        });
    }
    if (e.is<A::IndexExpr>()) {
        auto subscript = e.as<A::IndexExpr>();
        const auto* base = &projectionBase(subscript.object());
        if (base->type.kind == I::TypeKind::Pointer) {
            auto indices = subscript.indices();
            if (indices.size() != 1) throw std::invalid_argument("Pointer requires one index");
            const auto& ptr = builder.load(*base);
            return dereference(builder.pointerArithmetic(I::BinaryOp::Add, ptr, expression(indices.front())));
        }
        if (auto array = dynamic_cast<const I::ArrayType*>(&base->type);
            (array && array->shape.size() > 1) || base->type.kind == I::TypeKind::String ||
            base->type.kind == I::TypeKind::HeapArray || base->type.kind == I::TypeKind::Slice) {
            I::Values coordinates;
            for (auto index : subscript.indices()) coordinates.push_back(&expression(index));
            return builder.index(*base, std::move(coordinates));
        }
        for (auto index : subscript.indices()) {
            const auto& value = expression(index);
            base = &builder.index(*base, value);
        }
        return *base;
    }
    auto name = identifier(e);
    if (auto binding = lookup(name)) {
        if (auto variable = std::get_if<const I::VariableSymbol*>(binding)) {
            const auto& storage = reference(e, **variable);
            if (run.ownership.references.contains(*variable)) return dereference(builder.load(storage));
            return storage;
        }
        if (auto arg = std::get_if<Argument>(binding))
            return arg->caller.place(arg->syntax);
        throw std::invalid_argument("Not writable: " + name);
    }
    if (run.pending.contains(name)) throw std::invalid_argument("Not writable: " + name);
    throw std::invalid_argument("Unbound variable: " + name);
}

const I::ValueExpr& Translation::read(A::Identifier id) {
    if (auto binding = lookup(id.name())) {
        if (std::holds_alternative<const I::VariableSymbol*>(*binding)) {
            const auto& load = builder.load(place(id));
            if (refinement && &load.type == parameter)
                return context.create<I::TypeViewExpr>(source(id), *refinement, load);
            return load;
        }
        if (auto arg = std::get_if<Argument>(binding))
            return arg->caller.expression(arg->syntax);
    }
    if (auto value = constant(id.name())) {
        if (auto constant = runtimeConstant(*value)) return *constant;
        if (auto fn = std::get_if<const I::FunctionSymbol*>(value))
            return context.create<I::FunctionRefExpr>(source(id), **fn);
        throw std::invalid_argument("Compile-time value in runtime position: " + id.name());
    }
    if (auto it = run.pending.find(id.name()); it != run.pending.end()) {
        if (!run.evaluating.insert(id.name()).second)
            throw std::invalid_argument("Cyclic constant: " + id.name());
        Translation global(run);
        const auto& result = global.foldConstant(it->second);
        run.evaluating.erase(id.name());
        run.globals.emplace(id.name(), &result);
        return result;
    }
    if (run.callables.contains(id.name()) || std::any_of(visible.units.begin(), visible.units.end(),
            [&](const auto& dep) { return dep.second->exports.contains(id.name()); })) {
        auto choices = lookupCallee(id);
        if (choices.size() != 1) throw std::invalid_argument("Ambiguous function reference: " + id.name());
        if (const auto& target = *choices.front(); target.function) {
            if (target.parameter) throw std::invalid_argument("Bind the runtime type before using a generic function value");
            if (target.comptime || !target.staticParameters.empty())
                throw std::invalid_argument("@comptime function requires a direct call: " + id.name());
            auto fn = target.function;
            if (!interpreting) {
                if (fn->owner == run.module) run.residualUses.insert(fn);
                else for (auto& [path, unit] : visible.units)
                    if (unit->module == fn->owner) unit->residualUses.insert(fn);
            }
            return context.create<I::FunctionRefExpr>(source(id), *fn);
        }
    }
    return builder.load(place(id));
}

// Only source macros with a single expression can be inspected without
// executing a generator. Respect native and syntax function precedence.
std::optional<std::pair<Translation::Run*, A::MacroDecl>> Translation::probeMacro(const std::string& name) {
    if (run.pass.macros.contains(name)) return {};
    if (auto it = run.macros.find(name); it != run.macros.end()) return std::pair{&run, it->second};
    if (generator(name) || generator(name, {}, GeneratorKind::Type)) return {};
    Run* owner = nullptr;
    for (auto& [_, dep] : visible.units) {
        if (!visible.accessible(*dep, name) || !dep->macros.contains(name)) continue;
        if (owner) return {};
        owner = dep;
    }
    if (!owner) return {};
    return std::pair{owner, owner->macros.at(name)};
}

// @f(arg) is the surface shorthand for $(f(quote { arg })).
std::optional<Translation::SyntaxValue> Translation::syntaxCall(A::MacroCall call) {
    auto name = identifier(call.callee());
    if (run.macros.contains(name) || run.pass.macros.contains(name)) return {};
    auto owner = generator(name);
    if (!owner || !metaType(owner->generators.at(name).result(), true)) return {};
    auto actual = call.arguments();
    std::vector<A::Syntax> args(actual.begin(), actual.end());
    if (call.body()) args.emplace_back(call.body().value());
    return std::get<SyntaxValue>(generate(*owner, owner->generators.at(name), args, true, call.node()->source));
}

// Macro bodies end in a result expression or a template return. Bind syntax lazily
// so unused arguments disappear and spliced names retain the caller's scope.
const I::ValueExpr& Translation::expand(A::MacroCall call) {
    auto name = identifier(call.callee());
    if (run.depth >= 64 || !run.remaining)
        throw std::invalid_argument("Macro expansion limit: " + name);
    --run.remaining;
    ++run.depth;
    struct Guard { unsigned& depth; ~Guard() { --depth; } } guard{run.depth};

    auto native = run.pass.macros.find(name);
    if (native != run.pass.macros.end()) return native->second(*this, call);
    if (auto syntax = syntaxCall(call)) return insert(*syntax, call);
    auto& origin = run.macros.contains(name) ? run : visible.imported(name, &Run::macros, "macro");
    auto& macro = origin.macros.at(name);
    auto params = macro.parameters();
    auto args = call.arguments();
    if (call.body() || params.size() != args.size())
        throw std::invalid_argument("Macro argument mismatch: " + name);

    Translation frame(origin);
    // Generated locals belong to the enclosing function without capturing its scope.
    frame.localOwner = localOwner;
    frame.insertionSite = this;
    for (std::size_t i = 0; i < params.size(); ++i)
        frame.symbols.emplace(params[i].name(), Argument{*this, args[i]});
    auto items = macro.body().statements();
    if (items.empty()) throw std::invalid_argument("Empty macro: " + name);
    auto last = items.back();
    items.pop_back();
    auto result = [&]() -> A::Expr {
        if (last.is<A::ExprStmt>()) return last.as<A::ExprStmt>().expression();
        if (last.is<A::ReturnStmt>() && last.as<A::ReturnStmt>().value())
            return last.as<A::ReturnStmt>().value().value();
        throw std::invalid_argument("Expected macro result: " + name);
    }();
    if (result.is<A::QuoteExpr>()) result = result.as<A::QuoteExpr>().fragment().as<A::Expr>();
    Insertion trace{context.nextNodeId(), 0, origin.module, run.module, 0, 0,
                    std::make_shared<Generation>(run.module, call.node()->source, origin.module, macro.name())};
    return trace.lower(context, run.insertions, [&]() -> const I::ValueExpr& {
        if (items.empty()) return frame.expression(result);
        const auto& body = frame.block(items);
        return context.create<I::BlockExpr>(source(call), body, frame.expression(result));
    });
}

void IRTranslate::onExpr(std::string kind, ExprRule rule) {
    if (!rule) throw std::invalid_argument("Empty expression rule");
    expressions[std::move(kind)] = std::move(rule);
}

void IRTranslate::onStmt(std::string kind, StmtRule rule) {
    if (!rule) throw std::invalid_argument("Empty statement rule");
    statements[std::move(kind)] = std::move(rule);
}

void IRTranslate::onMacro(std::string name, Macro rule) {
    if (!rule) throw std::invalid_argument("Empty macro rule");
    macros[std::move(name)] = std::move(rule);
}

const I::ValueExpr& Translation::operatorCall(const std::string& op, const std::vector<A::Expr>& operands,
                                              I::Values prepared) {
    auto choices = candidates(op);
    auto& target = resolve(op, choices, operands, prepared);
    return apply(target, operands, prepared);
}

const std::map<std::string, I::BinaryOp> Translation::arithmetic = {
    {"**", I::BinaryOp::Power}, {"+", I::BinaryOp::Add}, {"-", I::BinaryOp::Subtract}, {"*", I::BinaryOp::Multiply},
    {"/", I::BinaryOp::Divide}, {"%", I::BinaryOp::Remainder}, {"&", I::BinaryOp::BitAnd},
    {"|", I::BinaryOp::BitOr}, {"^", I::BinaryOp::BitXor}, {"<<", I::BinaryOp::ShiftLeft},
    {">>", I::BinaryOp::ShiftRight}
};

const I::ValueExpr& Translation::binary(A::Expr e) {
    static const std::map<std::string, I::CompareOp> comparisons = {
        {"==", I::CompareOp::Equal}, {"!=", I::CompareOp::NotEqual}, {"<", I::CompareOp::Less},
        {"<=", I::CompareOp::LessEqual}, {">", I::CompareOp::Greater}, {">=", I::CompareOp::GreaterEqual}
    };
    auto x = e.as<A::BinaryExpr>();
    if ((x.op() == "==" || x.op() == "!=") && (isDescriptor(x.left()) || isDescriptor(x.right()))) {
        auto token = [&](A::Expr arg) -> const I::ValueExpr& {
            if (isDescriptor(arg)) return expression(arg);
            return context.create<I::TypeValueExpr>(source(arg), descriptor->type, typeArgument(arg));
        };
        return context.create<I::CompareExpr>(source(e), builder.types.primitive(I::TypeKind::Bool),
                                               comparisons.at(x.op()), token(x.left()), token(x.right()));
    }
    if (x.op() == "==" || x.op() == "!=") {
        auto boundType = [&](A::Expr operand) {
            if (!operand.is<A::Identifier>()) return false;
            auto binding = constant(identifier(operand));
            return binding && std::holds_alternative<const I::Type*>(*binding);
        };
        if (boundType(x.left()) || boundType(x.right())) {
            bool same = &reflectionTarget(x.left()) == &reflectionTarget(x.right());
            return context.create<I::BoolConstant>(source(e), builder.types.primitive(I::TypeKind::Bool),
                                                   same == (x.op() == "=="));
        }
    }
    auto op = x.op();
    auto arith = arithmetic.find(op);
    auto cmp = comparisons.find(op);
    auto dispatch = [&](I::Values prepared) -> const I::ValueExpr& {
        return operatorCall(op, {x.left(), x.right()}, std::move(prepared));
    };
    if (arith == arithmetic.end() && cmp == comparisons.end() && op != "&&" && op != "||")
        return dispatch({});

    // Give a literal its nonliteral peer's type for builtin operations.
    bool rightFirst = x.left().is<A::NullLiteral>() || (numericLiteral(x.left()) && !numericLiteral(x.right()));
    const auto& first = expression(rightFirst ? x.right() : x.left());
    if (first.type.kind == I::TypeKind::Struct) {
        I::Values prepared(2);
        prepared[rightFirst ? 1 : 0] = &first;
        return dispatch(std::move(prepared));
    }
    auto other = rightFirst ? x.left() : x.right();
    const auto& second = [&]() -> const I::ValueExpr& {
        if (!inference() || !numericLiteral(other)) return expected(other, first.type);
        // A literal outside the peer range may still have a wider common type.
        try { return expected(other, first.type); }
        catch (const std::invalid_argument&) { return expression(other); }
    }();
    I::Values operands = rightFirst ? I::Values{&second, &first} : I::Values{&first, &second};
    unify(operands);
    const auto& left = *operands[0];
    const auto& right = *operands[1];
    if (second.type.kind == I::TypeKind::Struct) return dispatch({&left, &right});
    if (left.type.kind == I::TypeKind::Enum || right.type.kind == I::TypeKind::Enum) {
        bool builtin = &left.type == &right.type && (op == "==" || op == "!=");
        if (!builtin || std::ranges::any_of(candidates(op), [&](auto fn) {
                return fn->parameters.size() == 2 && fn->parameters[0].type == &left.type &&
                       fn->parameters[1].type == &right.type;
            })) return dispatch({&left, &right});
    }
    if ((x.left().is<A::NullLiteral>() || x.right().is<A::NullLiteral>()) && op != "==" && op != "!=")
        throw std::invalid_argument("Only equality comparisons are allowed with null");
    auto lhs = dynamic_cast<const I::PointerType*>(&left.type);
    auto rhs = dynamic_cast<const I::PointerType*>(&right.type);
    if (arith != arithmetic.end()) {
        if (lhs || rhs) return builder.pointerArithmetic(arith->second, left, right);
        return builder.binary(arith->second, left, right);
    }
    const auto& boolean = builder.types.primitive(I::TypeKind::Bool);
    if (&left.type == &boolean && &right.type == &boolean && (op == "&&" || op == "||"))
        return context.create<I::LogicalExpr>(builder.source(), boolean,
            op == "&&" ? I::LogicalOp::And : I::LogicalOp::Or, left, right);
    if (cmp != comparisons.end() && lhs && rhs && &lhs->element == &rhs->element) {
        return context.create<I::CompareExpr>(builder.source(), boolean, cmp->second, left, right);
    }
    if (cmp != comparisons.end() && &left.type == &right.type &&
        (left.type.kind == I::TypeKind::String || left.type.kind == I::TypeKind::Integer || left.type.kind == I::TypeKind::Float ||
         ((&left.type == &boolean || left.type.kind == I::TypeKind::Enum || cPointer(left.type)) && (op == "==" || op == "!="))))
        return context.create<I::CompareExpr>(builder.source(), boolean, cmp->second, left, right);
    throw std::invalid_argument("Unsupported binary operation or operand types: " + op);
}

const I::ValueExpr* Translation::enumValue(A::MemberExpr member) {
    auto path = member.object();
    std::string suffix;
    while (path.is<A::MemberExpr>()) {
        auto part = path.as<A::MemberExpr>();
        suffix = "." + part.member().name() + suffix;
        path = part.object();
    }
    if (!path.is<A::Identifier>()) return nullptr;
    auto root = identifier(path);
    if (lookup(root) || run.pending.contains(root) || run.globals.contains(root)) return nullptr;

    auto full = root + suffix;
    auto dot = full.rfind('.');
    auto name = full.substr(dot + 1);
    const I::Type* type = nullptr;
    if (dot != std::string::npos) {
        auto package = full.substr(0, dot);
        if (!visible.qualifiers.contains(package)) return nullptr;
        type = visible.imported(name, &Run::namedTypes, "type", package).namedTypes.at(name);
    } else if (run.namedTypes.contains(name)) {
        type = run.namedTypes.at(name);
    } else {
        for (auto& [_, dep] : visible.units)
            if (dep->namedTypes.contains(name) && visible.accessible(*dep, name)) {
                type = visible.imported(name, &Run::namedTypes, "type").namedTypes.at(name);
                break;
            }
    }
    auto enumeration = dynamic_cast<const I::EnumType*>(type);
    if (!enumeration) return nullptr;
    const auto& names = enumeration->variants;
    auto it = std::find(names.begin(), names.end(), member.member().name());
    if (it == names.end()) throw std::invalid_argument("Unknown enum variant: " + member.member().name());
    return &context.create<I::EnumConstant>(source(member), *enumeration, it - names.begin());
}

static const I::ValueExpr& matchPattern(Translation& t, A::Expr p, const I::IntegerType* integer) {
    SourceScope scope(t.builder, p);
    if (integer && p.is<A::IntLiteral>())
        return t.builder.integer(*integer, p.as<A::IntLiteral>().value());
    if (integer && p.is<A::UnaryExpr>()) {
        auto unary = p.as<A::UnaryExpr>();
        if (unary.op() == "-" && unary.operand().is<A::IntLiteral>()) {
            auto n = unary.operand().as<A::IntLiteral>().value();
            if (n >= 0) return t.builder.integer(*integer, -n);
        }
    }
    return t.expression(p);
}

template<class Match, class Arms, class Lower>
static const Match& lowerMatch(Translation& t, A::Expr input, const Arms& arms, Lower lower) {
    const auto& subject = t.expression(input);
    auto enumeration = dynamic_cast<const I::EnumType*>(&subject.type);
    auto integer = dynamic_cast<const I::IntegerType*>(&subject.type);
    if (!enumeration && !integer && subject.type.kind != I::TypeKind::Bool)
        throw std::invalid_argument("Expected enum, Bool or integer match subject");
    std::set<std::int64_t> seen;
    bool fallback = false;
    std::remove_const_t<decltype(Match::cases)> cases;
    for (auto arm : arms) {
        A::Expr p = arm.pattern();
        if (fallback) throw std::invalid_argument("Wildcard must be the last match arm");
        if (p.is<A::Identifier>() && identifier(p) == "_") {
            fallback = true;
            cases.push_back(lower(nullptr, arm));
            continue;
        }
        const auto& v = matchPattern(t, p, integer);
        if (&v.type != &subject.type) throw std::invalid_argument("Match pattern type mismatch");
        std::int64_t key;
        if (auto x = dynamic_cast<const I::EnumConstant*>(&v)) key = x->tag;
        else if (auto x = dynamic_cast<const I::BoolConstant*>(&v)) key = x->value;
        else if (auto x = dynamic_cast<const I::IntegerConstant*>(&v)) key = x->value;
        else throw std::invalid_argument("Expected constant match pattern");
        if (!seen.insert(key).second) throw std::invalid_argument("Duplicate match pattern");
        cases.push_back(lower(&v, arm));
    }
    if (!fallback) {
        if (enumeration) {
            for (size_t i = 0; i < enumeration->variants.size(); ++i)
                if (!seen.contains(i))
                    throw std::invalid_argument("Non-exhaustive match, missing " + enumeration->variants[i]);
        } else if (integer || seen.size() != 2) {
            throw std::invalid_argument("Non-exhaustive match, add a wildcard");
        }
    }
    if constexpr (std::is_same_v<Match, I::MatchExpr>) {
        I::Values results;
        for (auto& arm : cases) results.push_back(&arm.body);
        t.unify(results);
        std::vector<I::MatchArm> solved;
        for (size_t i = 0; i < cases.size(); ++i) solved.push_back({cases[i].pattern, *results[i]});
        return t.context.create<Match>(t.builder.source(), subject, std::move(solved));
    }
    return t.context.create<Match>(t.builder.source(), subject, std::move(cases));
}

IRTranslate::IRTranslate() {
    onExpr(A::LambdaExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        if (!t.inference()) throw std::invalid_argument("Specify Fn type or import inference");
        return t.lambda(e.as<A::LambdaExpr>(), nullptr);
    });
    onExpr(A::MatchExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto match = e.as<A::MatchExpr>();
        return lowerMatch<I::MatchExpr>(t, match.subject(), match.arms(),
            [&](const I::ValueExpr* p, A::MatchArm arm) { return I::MatchArm{p, t.own(t.expression(arm.result()))}; });
    });
    onStmt(A::MatchStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto match = s.as<A::MatchStmt>();
        return lowerMatch<I::MatchStmt>(t, match.subject(), match.arms(),
            [&](const I::ValueExpr* p, A::MatchStmtArm arm) { return I::Case{p, t.branch(arm.body())}; });
    });
    onExpr(A::BinaryExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.binary(e);
    });
    auto allocate = [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        bool rows = e.is<A::NewRows>();
        const auto& element = t.type(rows ? e.as<A::NewRows>().type() : e.as<A::NewExpr>().type());
        if (element.kind == I::TypeKind::Void) throw std::invalid_argument("Cannot allocate Void");
        I::Values dims;
        auto dimensions = rows ? std::vector<A::Expr>{e.as<A::NewRows>().rows(), e.as<A::NewRows>().columns()}
                               : e.as<A::NewExpr>().dimensions();
        for (auto dim : dimensions) {
            const auto& value = t.expression(dim);
            if (value.type.kind != I::TypeKind::Integer)
                throw std::invalid_argument("Expected integer array length");
            if (dim.is<A::UnaryExpr>() && dim.as<A::UnaryExpr>().op() == "-" &&
                dim.as<A::UnaryExpr>().operand().is<A::IntLiteral>() &&
                dim.as<A::UnaryExpr>().operand().as<A::IntLiteral>().value() > 0)
                throw std::invalid_argument("Negative array length");
            dims.push_back(&value);
        }
        if (rows) {
            const auto& row = t.builder.types.heapArray(element, 1);
            const auto& type = t.builder.types.heapArray(row, 1);
            return t.context.create<I::AllocateExpr>(source(e), type, row, nullptr, std::move(dims));
        }
        auto args = e.as<A::NewExpr>().arguments();
        if (!dims.empty()) {
            if (!args.empty()) throw std::invalid_argument("Unexpected array initializer");
            const auto& type = t.builder.types.heapArray(element, dims.size());
            return t.context.create<I::AllocateExpr>(source(e), type, element, nullptr, std::move(dims));
        }
        const I::ValueExpr* init = nullptr;
        if (auto record = dynamic_cast<const I::StructType*>(&element)) {
            const auto& name = record->symbol.name;
            auto* owner = &t.run;
            for (const auto& [path, dep] : t.visible.units)
                if (dep->module == record->symbol.owner) owner = dep;
            if (owner->module != record->symbol.owner)
                throw std::invalid_argument("No visible constructor: " + name);
            if (owner->callables.contains("$view$" + name))
                throw std::invalid_argument("OO views use class factories, not new: " + name);
            if (!args.empty() || !t.context.definition(record->symbol).isUnion)
                init = &t.apply(owner->callables.at(name).front(), args);
        } else if (!args.empty()) {
            if (args.size() != 1) throw std::invalid_argument("Expected one initializer");
            init = &t.checkedExpression(args.front(), element);
        }
        if (init && &init->type != &element) throw std::invalid_argument("Allocation initializer type mismatch");
        return t.context.create<I::AllocateExpr>(source(e), t.builder.types.pointer(element),
                                                 element, init, I::Values{});
    };
    onExpr(A::NewExpr::kindName(), allocate);
    onExpr(A::NewRows::kindName(), allocate);
    onExpr(A::UnaryExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto unary = e.as<A::UnaryExpr>();
        if (unary.op() == "++" || unary.op() == "--") {
            const auto& target = t.place(unary.operand());
            bool dec = unary.op() == "--";
            if (target.type.kind == I::TypeKind::Pointer)
                return t.context.create<I::PointerUpdateExpr>(source(e), target.type, target,
                    t.builder.integer(t.builder.types.integer(32), 1), dec);
            return t.updatePlace(target, [&](const I::PlaceExpr& slot) -> const I::ValueExpr& {
                const I::ValueExpr* one;
                if (auto integer = dynamic_cast<const I::IntegerType*>(&slot.type))
                    one = &t.builder.integer(*integer, 1);
                else if (slot.type.kind == I::TypeKind::Float)
                    one = &t.context.create<I::FloatConstant>(source(e), slot.type, 1.0);
                else throw std::invalid_argument("Expected numeric or pointer operand for ++ or --");
                auto op = dec ? I::BinaryOp::Subtract : I::BinaryOp::Add;
                return t.builder.assign(slot, t.builder.binary(op, t.builder.load(slot), *one));
            });
        }
        if (unary.op() == "&") {
            auto operand = unary.operand();
            if (!isPlaceSyntax(operand))
                throw std::invalid_argument("Expected addressable operand");
            const auto& place = t.place(operand);
            if (storageRoot(place).type.kind == I::TypeKind::Slice)
                throw std::invalid_argument("Cannot take a raw address through a borrowed slice");
            if (place.type.kind == I::TypeKind::Parameter || place.type.kind == I::TypeKind::RuntimeType)
                throw std::invalid_argument("Cannot take the address of erased generic storage");
            if (dynamic_cast<const I::MaterializeExpr*>(&storageRoot(place)))
                throw std::invalid_argument("Cannot take the address of a temporary");
            return t.builder.addressOf(place);
        }
        if (unary.op() == "*") return t.builder.load(t.place(e));
        if (!borrowMode(e).empty())
            throw std::invalid_argument("A borrow requires a local binding or a matching reference parameter");
        auto op = unary.op();
        if (op != "+" && op != "-" && op != "!" && op != "~")
            return t.operatorCall(op, {unary.operand()}, {});
        const auto& value = t.expression(unary.operand());
        auto kind = value.type.kind;
        if (kind == I::TypeKind::Float && op == "-")
            return t.context.create<I::UnaryExpr>(source(e), value.type, I::UnaryOp::Negate, value);
        if ((kind == I::TypeKind::Integer || kind == I::TypeKind::Float) && op == "+") return value;
        if (kind == I::TypeKind::Integer && (op == "-" || op == "~"))
            return t.context.create<I::UnaryExpr>(t.builder.source(), value.type,
                op == "-" ? I::UnaryOp::Negate : I::UnaryOp::Complement, value);
        if (kind == I::TypeKind::Bool && op == "!")
            return t.context.create<I::UnaryExpr>(t.builder.source(), value.type, I::UnaryOp::Not, value);
        if (kind == I::TypeKind::Struct || kind == I::TypeKind::Enum)
            return t.operatorCall(op, {unary.operand()}, {&value});
        throw std::invalid_argument("Unsupported unary operation or operand type: " + op);
    });
    onExpr(A::BoundConstant::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto slot = e.as<A::BoundConstant>().slot();
        const auto& bindings = t.run.templateValues;
        if (!bindings || slot < 0 || static_cast<size_t>(slot) >= bindings->size())
            throw std::invalid_argument("Invalid template constant binding");
        return *bindings->at(slot);
    });
    onExpr(A::TypedConstant::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto literal = e.as<A::TypedConstant>();
        return t.checkedExpression(literal.value(), t.type(literal.type()));
    });
    onExpr(A::IntLiteral::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto n = e.as<A::IntLiteral>().value();
        auto bits = t.inference() && (n < INT32_MIN || n > INT32_MAX) ? 64 : 32;
        return t.builder.integer(t.builder.types.integer(bits), n);
    });
    onExpr(A::ListNode::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        I::Values items;
        for (auto item : e.as<A::ListNode>().items())
            items.push_back(&t.own(t.expression(A::Expr(item.node()))));
        t.unify(items);
        return t.builder.array(std::move(items));
    });
    onExpr(A::SliceExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto slice = e.as<A::SliceExpr>();
        const auto& object = t.expression(slice.object());
        const I::Type* result = &object.type;
        const I::Type* element = nullptr;
        std::optional<uint64_t> length;
        if (auto array = dynamic_cast<const I::ArrayType*>(&object.type)) {
            element = &array->element;
            length = array->length;
        } else if (auto heap = dynamic_cast<const I::HeapArrayType*>(&object.type)) {
            element = &heap->element;
        } else if (object.type.kind == I::TypeKind::Slice) {
            // Re-slicing preserves the original access mode.
        } else if (auto text = dynamic_cast<const I::StringConstant*>(&object)) {
            length = text->value.size();
        } else if (object.type.kind != I::TypeKind::String) {
            throw std::invalid_argument("Slicing requires a string or array");
        }
        if (element) {
            if (t.managed(*element)) throw std::invalid_argument("Cannot slice elements with lifecycle handlers");
            auto load = dynamic_cast<const I::LoadExpr*>(&object);
            if (!load || dynamic_cast<const I::MaterializeExpr*>(&storageRoot(load->place)))
                throw std::invalid_argument("Cannot borrow a temporary array");
            result = &t.builder.types.slice(*element, load->place.writable ||
                                            object.type.kind == I::TypeKind::HeapArray);
        }
        auto bound = [&](auto syntax, std::optional<uint64_t>& known) -> const I::ValueExpr* {
            if (!syntax) return nullptr;
            const auto& v = t.expression(syntax.value());
            if (v.type.kind != I::TypeKind::Integer) throw std::invalid_argument("Expected integer slice bound");
            known.reset();
            if (auto n = dynamic_cast<const I::IntegerConstant*>(&v)) {
                if (n->value < 0) throw std::invalid_argument("Negative slice bound");
                known = n->value;
            } else if (auto n = dynamic_cast<const I::UnsignedConstant*>(&v)) {
                known = n->value;
            } else if (auto neg = dynamic_cast<const I::UnaryExpr*>(&v); neg && neg->operation == I::UnaryOp::Negate) {
                auto n = dynamic_cast<const I::IntegerConstant*>(&neg->operand);
                if (n && n->value > 0) throw std::invalid_argument("Negative slice bound");
            }
            if (known && length && *known > *length) throw std::invalid_argument("Slice bound out of range");
            return &v;
        };
        std::optional<uint64_t> start = 0, end = length;
        auto first = bound(slice.lower(), start);
        auto last = bound(slice.upper(), end);
        if (start && end && *start > *end) throw std::invalid_argument("Reversed slice bounds");
        return t.context.create<I::SliceExpr>(source(e), *result, object, first, last);
    });
    onExpr(A::IndexExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.builder.load(t.place(e));
    });
    onExpr(A::MemberExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        if (auto value = t.enumValue(e.as<A::MemberExpr>())) return *value;
        return t.builder.load(t.place(e));
    });
    onExpr(A::FloatLiteral::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.expected(e, t.builder.types.floating());
    });
    onExpr(A::BoolLiteral::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto value = e.as<A::BoolLiteral>().value();
        if (value != 0 && value != 1) throw std::invalid_argument("Invalid Boolean literal");
        return t.context.create<I::BoolConstant>(t.builder.source(), t.builder.types.primitive(I::TypeKind::Bool),
                                                 value != 0);
    });
    onExpr(A::StringLiteral::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.context.create<I::StringConstant>(t.builder.source(), t.builder.types.primitive(I::TypeKind::String),
                                                   e.as<A::StringLiteral>().value());
    });
    onExpr(A::Identifier::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.read(e.as<A::Identifier>());
    });
    onExpr(A::MacroCall::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.expand(e.as<A::MacroCall>());
    });
    onExpr(A::SpliceExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        const I::ValueExpr* value = nullptr;
        auto syntax = t.splice(e.as<A::SpliceExpr>(), value);
        return syntax ? t.insert(*syntax, e) : *value;
    });
    onExpr(A::CallExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.call(e.as<A::CallExpr>());
    });
    onExpr(A::PostfixExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto post = e.as<A::PostfixExpr>();
        auto op = post.op();
        if (op != "++" && op != "--") throw std::invalid_argument("Unknown postfix operator: " + op);
        return t.context.create<I::PostfixExpr>(source(e), t.place(post.operand()),
            op == "++" ? I::BinaryOp::Add : I::BinaryOp::Subtract);
    });
    onExpr(A::AssignExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto a = e.as<A::AssignExpr>();
        const auto& target = t.place(a.target());
        if (target.type.kind == I::TypeKind::Slice)
            throw std::invalid_argument("Cannot rebind a borrowed slice");
        if (!target.writable && !t.run.ownershipProvider.empty())
            throw std::invalid_argument("ownership: cannot write through read-only access");
        if (target.type.kind == I::TypeKind::Pointer && (a.op() == "+=" || a.op() == "-="))
            return t.context.create<I::PointerUpdateExpr>(source(e), target.type,
                                                           target, t.expression(a.value()), a.op() == "-=");
        if (a.op() == "=") {
            auto& rhs = t.checkedExpression(a.value(), target.type);
            if (!target.writable) {
                LocatedError error(a.target().node()->source, "Invalid assignment");
                error.reason = "Cannot assign to read-only storage";
                throw error;
            }
            if (&rhs.type != &target.type)
                throw mismatch(a.value().node()->source, "Invalid assignment", target.type, rhs.type);
            if (!t.managed(target.type)) return t.builder.assign(target, rhs);
            return t.updatePlace(target, [&](const I::PlaceExpr& slot) -> const I::ValueExpr& {
                return t.replace(slot, rhs, false);
            });
        }
        static const std::map<std::string, I::BinaryOp> operations{
            {"+=", I::BinaryOp::Add}, {"-=", I::BinaryOp::Subtract}, {"*=", I::BinaryOp::Multiply},
            {"/=", I::BinaryOp::Divide}, {"%=", I::BinaryOp::Remainder},
            {"&=", I::BinaryOp::BitAnd}, {"|=", I::BinaryOp::BitOr}, {"^=", I::BinaryOp::BitXor},
            {"<<=", I::BinaryOp::ShiftLeft}, {">>=", I::BinaryOp::ShiftRight}
        };
        auto op = operations.find(a.op());
        if (op == operations.end()) throw std::invalid_argument("Unsupported assignment: " + a.op());
        auto update = [&](const I::PlaceExpr& slot) -> const I::ValueExpr& {
            auto& old = t.builder.load(slot);
            if (slot.type.kind == I::TypeKind::Struct || slot.type.kind == I::TypeKind::Enum) {
                auto& next = t.operatorCall(a.op().substr(0, a.op().size() - 1), {a.target(), a.value()}, {&old, nullptr});
                return t.replace(slot, next, false);
            }
            auto& value = t.checkedExpression(a.value(), slot.type);
            return t.builder.assign(slot, t.builder.binary(op->second, old, value));
        };
        if (a.target().is<A::Identifier>() && dynamic_cast<const I::DereferenceExpr*>(&target) &&
            !t.managed(target.type)) return update(target);
        return t.updatePlace(target, update);
    });
    onExpr(A::CastExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        auto cast = e.as<A::CastExpr>();
        return t.builder.numericCast(t.expression(cast.value()), t.type(cast.type()));
    });
    onExpr(A::IfExpr::kindName(), [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.conditional(e.as<A::IfExpr>(), nullptr);
    });
    auto blockExpression = [](Translation& t, A::Expr e) -> const I::ValueExpr& {
        return t.blockValue(e, nullptr);
    };
    onExpr(A::EffectExpr::kindName(), blockExpression);
    onExpr(A::BlockExpr::kindName(), blockExpression);
    onStmt(A::Block::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        Translation child(t.run, &t);
        SourceScope scope(child.builder, s);
        return child.block(s.as<A::Block>().statements());
    });
    onStmt(A::ExprStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto input = s.as<A::ExprStmt>().expression();
        // Only the embedded Vector template emits these unspellable operations.
        // Heap capacity is raw storage: only the occupied prefix owns elements.
        if (input.is<A::CallExpr>() && input.as<A::CallExpr>().callee().is<A::Identifier>()) {
            auto call = input.as<A::CallExpr>();
            auto name = identifier(call.callee());
            if (name.starts_with("$storage_")) {
                auto args = call.arguments();
                auto at = source(s);
                auto& dst = t.place(args.at(0));
                I::Statements steps;
                auto store = [&](const I::PlaceExpr& slot, const I::ValueExpr& value) {
                    steps.push_back(&t.context.create<I::ExprStmt>(at, t.builder.assign(slot, value)));
                };
                // An unused slot must not pin the removed text until the next
                // write or deallocation of the entire backing array.
                auto clearText = [&](const I::PlaceExpr& slot) {
                    if (slot.type.kind == I::TypeKind::String)
                        store(slot, t.context.create<I::StringConstant>(at, slot.type, ""));
                };
                if (name == "$storage_drop") {
                    if (t.managed(dst.type, Translation::Event::Exit))
                        steps.push_back(&t.lifetime(dst, Translation::Event::Exit));
                    clearText(dst);
                } else if (name == "$storage_replace") {
                    auto& update = t.replace(dst, t.expression(args.at(1)), false);
                    steps.push_back(&t.context.create<I::ExprStmt>(at, update));
                } else if (name == "$storage_init") {
                    store(dst, t.own(t.expression(args.at(1))));
                } else {
                    auto& src = t.place(args.at(1));
                    if (name == "$storage_swap") {
                        auto& tmp = t.context.create<I::LocalSymbol>(at, "swap", dst.type, false, t.localOwner);
                        steps.push_back(&t.context.create<I::VariableDeclStmt>(at, tmp, &t.builder.load(dst)));
                        store(dst, t.builder.load(src));
                        store(src, t.builder.load(t.builder.local(tmp)));
                    } else if (name == "$storage_move") {
                        store(dst, t.builder.load(src));
                        clearText(src);
                    } else throw std::invalid_argument("Unknown storage operation");
                }
                return t.context.create<I::BlockStmt>(at, std::move(steps));
            }
        }

        if (Translation::MetaExecution::builderEffect(t, input))
            return t.context.create<I::BlockStmt>(source(s), I::Statements{});
        std::optional<Translation::SyntaxValue> syntax;
        const I::ValueExpr* value = nullptr;
        if (input.is<A::SpliceExpr>()) syntax = t.splice(input.as<A::SpliceExpr>(), value);
        if (input.is<A::MacroCall>()) syntax = t.syntaxCall(input.as<A::MacroCall>());
        if (syntax && syntax->fragment.is<A::Block>()) {
            auto& env = *syntax->environment;
            Translation::Run::Expansion guard(env.run);
            Translation frame(env.run, &env);
            frame.insertionSite = &t;
            frame.localOwner = t.localOwner;
            frame.quoteScope = &env;
            return t.withInsertion(*syntax, input, [&]() -> const I::Stmt& {
                return frame.block(syntax->fragment.as<A::Block>().statements());
            });
        }
        const auto& expr = syntax ? t.insert(*syntax, input) : value ? *value : t.expression(input);
        if (t.managed(expr.type, Translation::Event::Exit) && !dynamic_cast<const I::LoadExpr*>(&expr)) {
            const auto& tmp = t.context.create<I::LocalSymbol>(source(s), "discard", expr.type, false, t.localOwner);
            const auto& decl = t.context.create<I::VariableDeclStmt>(source(s), tmp, &expr);
            return t.context.create<I::BlockStmt>(source(s), I::Statements{&decl, &t.lifetime(t.builder.local(tmp), Translation::Event::Exit)});
        }
        return t.context.create<I::ExprStmt>(t.builder.source(), expr);
    });
    auto declareLocal = [](Translation& t, A::Stmt s) -> const I::Stmt& {
        bool reference = false;
        bool direct = s.is<A::DirectInit>();
        auto id = direct ? s.as<A::DirectInit>().name() : s.as<A::VarDecl>().name();
        auto name = id.name();
        if (t.symbols.contains(name))
            throw LocatedError(id.node()->source, "Duplicate variable: " + name);
        bool writable = true;
        auto localType = [&](A::TypeExpr syntax) -> const I::Type* {
            writable = !syntax.is<A::ConstType>();
            if (!writable) syntax = syntax.as<A::ConstType>().base();
            return &t.type(syntax);
        };
        const I::Type* declared = nullptr;
        const I::ValueExpr* value = nullptr;
        if (direct) {
            auto d = s.as<A::DirectInit>();
            auto args = d.arguments();
            if (args.size() != 1)
                throw std::invalid_argument("Direct initialization expects one argument: " + name);
            declared = localType(d.type());
            value = &t.checkedExpression(args.front(), *declared);
            if (&value->type != declared) value = &t.builder.numericCast(*value, *declared);
        } else {
            auto d = s.as<A::VarDecl>();
            bool hole = t.inference() && d.type() && hasHole(d.type().value());
            if (hole) writable = !d.type().value().is<A::ConstType>();
            else if (d.type()) declared = localType(d.type().value());
            if (!writable && !d.initializer()) throw std::invalid_argument("Uninitialized const: " + name);
            if (d.initializer()) {
                auto init = d.initializer().value();
                auto mode = borrowMode(init);
                reference = !mode.empty();
                if ((declared || (hole && !d.type().value().is<A::NamedType>())) && (reference || d.type().value().is<A::RefType>())) {
                    if (!d.type().value().is<A::RefType>() || d.type().value().as<A::RefType>().mode() != mode)
                        throw std::invalid_argument("Reference initializer mode mismatch");
                }
                Translation::LocalHints hints;
                if (!declared && !reference && t.inference()) {
                    if (init.is<A::LambdaExpr>()) {
                        auto params = init.as<A::LambdaExpr>().parameters();
                        if (std::ranges::any_of(params, [](auto p) { return hasHole(p.type()); })) {
                            hints = t.localHints(d, params.size());
                            for (size_t i = 0; i < params.size(); ++i)
                                if (!hasHole(params[i].type())) hints.inputs[i] = nullptr;
                        }
                    } else if ((!hole || d.type().value().is<A::NamedType>()) && t.needsContext(init))
                        hints = t.localHints(d, 0);
                }
                value = reference ? &t.borrow(init) :
                        hints.target ? &t.checkedExpression(init, *hints.target) :
                        hole && !d.type().value().is<A::NamedType>() ?
                            &t.partialInitializer(writable ? d.type().value() : d.type().value().as<A::ConstType>().base(), init, hints.inputs) :
                        !hints.inputs.empty() ? &t.lambda(init.as<A::LambdaExpr>(), nullptr, hints.inputs) :
                        declared ? &t.checkedExpression(init, *declared) : &t.expression(init);
                if (declared && &value->type != declared)
                    throw mismatch(init.node()->source, "Initializer mismatch", *declared, value->type);
            } else if (hole) {
                if (auto evidence = t.localHints(d, 0).target)
                    declared = &t.completeType(d.type().value(), evidence);
            }
            if (!value && d.type() && d.type().value().is<A::RefType>())
                throw std::invalid_argument("Reference requires an initializer");
            if (!declared && !value) throw std::invalid_argument("Cannot infer type: " + name);
        }
        const auto& type = declared ? *declared : value->type;
        if (type.kind == I::TypeKind::Void) throw std::invalid_argument("Void variable: " + name);
        if (!value && type.kind == I::TypeKind::Parameter)
            throw std::invalid_argument("Generic local requires an initializer");
        if (!value && type.kind == I::TypeKind::HeapArray)
            throw std::invalid_argument("Uninitialized heap array: " + name);
        const bool managed = t.managed(type);
        if (managed) {
            if (!value) throw std::invalid_argument("Managed variable requires an initializer: " + name);
            value = &t.notifyBinding(t.own(*value), Translation::Event::Created);
        }
        const auto& v = t.context.create<I::LocalSymbol>(t.builder.source(), name, type, writable, t.localOwner);
        const auto& decl = t.context.create<I::VariableDeclStmt>(t.builder.source(), v, value);
        if (reference) t.run.ownership.references.insert(&v);
        t.symbols.emplace(name, &v);
        if (!t.run.checks.empty() && managed) {
            t.run.semantic.declarations[&v] = s.node();
            t.run.semantic.types[s.node()] = &type;
        }
        if (managed) return t.registerOwner(decl);
        return decl;
    };
    onStmt(A::VarDecl::kindName(), declareLocal);
    onStmt(A::DirectInit::kindName(), declareLocal);
    auto move = [](Translation& t, A::Stmt s) -> const I::Stmt& {
        bool fresh = s.is<A::MoveDecl>();
        auto rhs = fresh ? s.as<A::MoveDecl>().value() : s.as<A::MoveStmt>().value();
        if (!rhs.is<A::Identifier>())
            throw std::invalid_argument("Move requires a source binding");
        const auto& value = t.builder.load(t.place(rhs));
        if (value.type.kind == I::TypeKind::Slice) throw std::invalid_argument("Cannot move a borrowed slice");
        bool managed = t.managed(value.type);
        const I::ValueExpr* incoming = &value;
        if (managed) {
            auto from = dynamic_cast<const I::LocalRefExpr*>(&value.place);
            if (!from || t.run.ownershipProvider.empty())
                throw std::invalid_argument("Managed move requires an owned local");
            bool owned = false;
            for (auto scope = &t; scope; scope = scope->parent)
                if (scope->owners.contains(&from->variable)) { owned = true; break; }
            if (!owned) throw std::invalid_argument("Cannot move borrowed storage");
            incoming = &t.notifyBinding(value, Translation::Event::Moved);
            if (auto flag = t.liveFlag(from->variable)) {
                auto& no = t.context.create<I::BoolConstant>(source(s), flag->type, false);
                auto& clear = t.builder.assign(t.builder.local(*flag), no);
                auto& stmt = t.context.create<I::ExprStmt>(source(s), clear);
                auto& body = t.context.create<I::BlockStmt>(source(s), I::Statements{&stmt});
                incoming = &t.context.create<I::BlockExpr>(source(s), body, *incoming);
            }
        }
        t.run.ownership.moves.insert(&value);
        if (!fresh) {
            const auto& target = t.place(s.as<A::MoveStmt>().target());
            if (managed) {
                auto dest = dynamic_cast<const I::LocalRefExpr*>(&storageRoot(target));
                if (!dest) throw std::invalid_argument("Managed move requires a local destination");
                if (&dest->variable == &dynamic_cast<const I::LocalRefExpr&>(value.place).variable)
                    throw std::invalid_argument("overlapping move");
            }
            auto& store = managed ? t.updatePlace(target, [&](const I::PlaceExpr& slot) -> const I::ValueExpr& {
                return t.replace(slot, *incoming, true);
            }) : t.builder.assign(target, *incoming);
            return t.context.create<I::ExprStmt>(source(s), store);
        }
        auto decl = s.as<A::MoveDecl>();
        auto name = decl.name().name();
        if (decl.type() && decl.type().value().is<A::RefType>())
            throw std::invalid_argument("Cannot initialize a reference by moving");
        const auto& type = decl.type() ? t.type(decl.type().value()) : value.type;
        const auto& local = t.context.create<I::LocalSymbol>(source(s), name, type, true, t.localOwner);
        if (!t.symbols.emplace(name, &local).second)
            throw std::invalid_argument("Duplicate variable: " + name);
        auto& binding = t.context.create<I::VariableDeclStmt>(source(s), local, incoming);
        if (managed) return t.registerOwner(binding);
        return binding;
    };
    onStmt(A::MoveDecl::kindName(), move);
    onStmt(A::MoveStmt::kindName(), move);
    auto release = [](Translation& t, A::Stmt s) -> const I::Stmt& {
        bool array = s.is<A::DeleteArrayStmt>();
        const auto& target = t.expression(array ? s.as<A::DeleteArrayStmt>().target()
                                                : s.as<A::DeleteStmt>().target());
        if (target.type.kind != (array ? I::TypeKind::HeapArray : I::TypeKind::Pointer))
            throw std::invalid_argument(array ? "delete[] requires a heap array" : "delete requires a pointer");
        if (addressOrigin(target) || dynamic_cast<const I::PointerExpr*>(&target))
            throw std::invalid_argument("delete requires the original allocation pointer");
        // Heap records own their fields just like local records. Evaluate
        // the pointer once and run lifecycle hooks before native destruction.
        auto ptr = dynamic_cast<const I::PointerType*>(&target.type);
        if (ptr && t.managed(ptr->element, Translation::Event::Exit)) {
            auto origin = source(s);
            auto& tmp = t.context.create<I::LocalSymbol>(origin, "allocation", target.type, false, t.localOwner);
            auto& save = t.context.create<I::VariableDeclStmt>(origin, tmp, &target);
            auto& address = t.builder.load(t.builder.local(tmp));
            auto& zero = t.context.create<I::NullConstant>(origin, target.type);
            auto& live = t.context.create<I::CompareExpr>(origin, t.builder.types.primitive(I::TypeKind::Bool),
                                                          I::CompareOp::NotEqual, address, zero);
            auto& element = t.context.create<I::DereferenceExpr>(origin, ptr->element, ptr->writable, address);
            auto& drop = t.context.create<I::IfStmt>(origin, live, t.lifetime(element, Translation::Event::Exit));
            auto& free = t.context.create<I::FreeStmt>(origin, address);
            return t.context.create<I::BlockStmt>(origin, I::Statements{&save, &drop, &free});
        }
        return t.context.create<I::FreeStmt>(source(s), target);
    };
    onStmt(A::DeleteStmt::kindName(), release);
    onStmt(A::DeleteArrayStmt::kindName(), release);
    onStmt(A::DeferStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto action = s.as<A::DeferStmt>().action();
        if (!action.is<A::ExprStmt>() && !action.is<A::DeleteStmt>() && !action.is<A::DeleteArrayStmt>())
            throw std::invalid_argument("defer requires an expression statement");
        Translation cleanup(t.run, &t);
        cleanup.function = nullptr;
        cleanup.loop = nullptr;
        const auto& stmt = cleanup.statement(action);
        if (auto expr = dynamic_cast<const I::ExprStmt*>(&stmt);
            expr && expr->expression.type.kind != I::TypeKind::Void &&
            !(action.is<A::ExprStmt>() && action.as<A::ExprStmt>().expression().is<A::AssignExpr>()))
            throw std::invalid_argument("defer requires a Void action");
        return t.cleanup(stmt);
    });
    onStmt(A::ReturnStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        for (auto scope = &t; scope && !scope->lambdaFrame; scope = scope->parent)
            if (scope->expressionFrame) throw std::invalid_argument("Use a tail expression in a value block");
        if (!t.function) throw std::invalid_argument("Return outside function");
        auto result = s.as<A::ReturnStmt>().value();
        const auto& output = t.function->signature.result;
        const auto& expected = &output == t.parameter && t.refinement ? *t.refinement : output;
        auto* value = result ? &t.checkedExpression(result.value(), expected) : nullptr;
        if (value && &output == t.parameter && &value->type != &output) {
            if (&value->type != t.refinement) throw std::invalid_argument("Return value does not match runtime T");
            value = &t.context.create<I::TypeViewExpr>(source(s), output, *value);
        }
        if (value && &value->type != &output)
            throw mismatch(result.value().node()->source, "Return type mismatch", output, value->type);
        if (auto addr = value ? addressOrigin(*value) : nullptr) {
            const auto& root = storageRoot(addr->place);
            if (dynamic_cast<const I::LocalRefExpr*>(&root) || dynamic_cast<const I::ParameterRefExpr*>(&root))
                throw std::invalid_argument("Cannot return the address of local storage");
        }
        auto actions = t.cleanups(false);
        // Transfer a directly returned local on this edge only. Other branches
        // still own it. Returning a parameter or field needs an independent copy.
        if (auto load = dynamic_cast<const I::LoadExpr*>(value); load && t.managed(load->type)) {
            auto local = dynamic_cast<const I::LocalRefExpr*>(&load->place);
            bool transfer = false;
            for (auto scope = &t; local && scope; scope = scope->parent) {
                auto it = scope->owners.find(&local->variable);
                if (it == scope->owners.end()) continue;
                if (it->second) std::erase(actions, it->second);
                transfer = true;
                break;
            }
            value = transfer ? &t.notifyBinding(*value, Translation::Event::Moved) : &t.own(*value);
        }
        return t.context.create<I::ReturnStmt>(t.builder.source(), *t.function, value, std::move(actions));
    });
    onStmt(A::IfStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto branch = s.as<A::IfStmt>();
        const auto& condition = t.expression(branch.condition());
        if (auto choice = t.staticCondition(condition)) {
            if (*choice) return t.branch(branch.thenBranch());
            if (auto other = branch.elseBranch()) return t.branch(other.value());
            return t.context.create<I::BlockStmt>(source(s), I::Statements{});
        }
        Translation positive(t.run, &t), negative(t.run, &t);
        if (t.descriptor) {
            auto guard = I::typeGuard(condition, *t.descriptor);
            if (guard.concrete) (guard.whenTrue ? positive : negative).refinement = guard.concrete;
        }
        const auto& yes = positive.branch(branch.thenBranch());
        auto other = branch.elseBranch();
        const auto* no = other ? &negative.branch(other.value()) : nullptr;
        return t.context.create<I::IfStmt>(t.builder.source(), condition, yes, no);
    });
    using Test = I::WhileStmt::Test;
    auto registerLoop = [this]<typename Node>(Test mode) {
        onStmt(Node::kindName(), [mode](Translation& t, A::Stmt s) -> const I::Stmt& {
            auto loop = s.as<Node>();
            Translation scope(t.run, &t);
            scope.loop = &t.context.create<I::LabelSymbol>(t.builder.source(), "while", t.localOwner);
            const auto& cond = t.expression(loop.condition());
            return t.context.create<I::WhileStmt>(t.builder.source(), *scope.loop, cond,
                                                  scope.branch(loop.body()), mode);
        });
    };
    registerLoop.operator()<A::WhileStmt>(Test::While);
    registerLoop.operator()<A::DoWhileStmt>(Test::DoWhile);
    registerLoop.operator()<A::DoUntilStmt>(Test::DoUntil);
    onStmt(A::ForEachStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto loop = s.as<A::ForEachStmt>();
        auto value = t.evaluate(loop.iterable());
        auto fields = value ? std::get_if<Translation::Fields>(&*value) : nullptr;
        const I::ArrayExpr* array = nullptr;
        if (!fields) {
            auto input = value ? t.runtimeConstant(*value) : &t.expression(loop.iterable());
            if (!input || input->type.kind != I::TypeKind::Array)
                throw std::invalid_argument("Expected compile-time Fields or fixed array");
            array = dynamic_cast<const I::ArrayExpr*>(&t.fold(*input, true));
            if (!array) throw std::invalid_argument("Expected a compile-time fixed array");
        }
        auto count = fields ? fields->size() : array->elements.size();
        auto at = source(s);
        auto& exit = t.context.create<I::LabelSymbol>(at, "$fields", t.localOwner);
        auto& stop = t.context.create<I::BoolConstant>(at, t.builder.types.primitive(I::TypeKind::Bool), false);
        bool hasBreak = false;
        I::Statements statements;
        for (size_t i = 0; i < count; ++i) {
            t.chargeIR();
            Translation iteration(t.run, &t);
            iteration.specializing = true;
            iteration.loop = &exit;
            iteration.fieldIteration = &t.context.create<I::LabelSymbol>(at, "$field", t.localOwner);
            auto item = fields ? Translation::Meta{fields->at(i)} : Translation::Meta{array->elements[i]};
            iteration.symbols.emplace(loop.name().name(), CT::Local{std::move(item)});
            auto& body = iteration.branch(loop.body());
            bool hasContinue = false;
            I::walk(body, [&](const I::IRNode& n) {
                if (auto jump = dynamic_cast<const I::JumpStmt*>(&n)) {
                    hasBreak |= &jump->target == &exit;
                    hasContinue |= &jump->target == iteration.fieldIteration;
                }
            });
            if (hasContinue)
                statements.push_back(&t.context.create<I::WhileStmt>(at, *iteration.fieldIteration, stop, body, Test::DoWhile));
            else statements.push_back(&body);
        }
        auto& block = t.context.create<I::BlockStmt>(at, std::move(statements));
        if (!hasBreak) return block;
        return t.context.create<I::WhileStmt>(at, exit, stop, block, Test::DoWhile);
    });
    onStmt(A::ForStmt::kindName(), [](Translation& t, A::Stmt s) -> const I::Stmt& {
        auto loop = s.as<A::ForStmt>();
        Translation scope(t.run, &t);
        auto initSyntax = loop.init();
        if (!initSyntax.is<A::VarDecl>() && !initSyntax.is<A::DirectInit>() && !initSyntax.is<A::ExprStmt>())
            throw std::invalid_argument("Expected variable or expression in for initializer");
        const auto& init = scope.statement(initSyntax);
        const auto& cond = scope.expression(loop.condition());
        const auto& step = scope.expression(loop.step());
        if (scope.managed(step.type))
            throw std::invalid_argument("Managed for step result must be consumed");
        Translation iteration(t.run, &scope);
        iteration.loop = &t.context.create<I::LabelSymbol>(t.builder.source(), "for", t.localOwner);
        const auto& body = iteration.branch(loop.body());
        if (scope.registered.empty())
            return t.context.create<I::ForStmt>(t.builder.source(), *iteration.loop, init, cond, step, body);
        // Keep initializer storage alive through the exit edge of the loop.
        const auto& empty = t.context.create<I::BlockStmt>(source(s), I::Statements{});
        const auto& counted = t.context.create<I::ForStmt>(source(s), *iteration.loop, empty, cond, step, body);
        I::Statements statements;
        scope.appendLocal(statements, init);
        statements.push_back(&counted);
        return t.context.create<I::BlockStmt>(source(s), std::move(statements), scope.registered);
    });
    onStmt(A::BreakStmt::kindName(), [](Translation& t, A::Stmt) -> const I::Stmt& {
        if (!t.loop) throw std::invalid_argument("Break outside loop");
        return t.context.create<I::BreakStmt>(t.builder.source(), *t.loop, t.cleanups(true));
    });
    onStmt(A::ContinueStmt::kindName(), [](Translation& t, A::Stmt) -> const I::Stmt& {
        if (!t.loop) throw std::invalid_argument("Continue outside loop");
        for (auto scope = &t; scope && scope->loop == t.loop; scope = scope->parent)
            if (scope->fieldIteration)
                return t.context.create<I::BreakStmt>(t.builder.source(), *scope->fieldIteration, t.cleanups(true));
        return t.context.create<I::ContinueStmt>(t.builder.source(), *t.loop, t.cleanups(true));
    });
}

}
}

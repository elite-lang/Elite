#pragma once
#include "Elite/Translater/PassManager.h"
#include "AST/EliteNodes.h"
#include "TypeSystem/Requirement.h"
#include "TypeSystem/Instantiation.h"
#include "IR/IRBuilder.h"
#include "Lifecycle.h"
#include "ComptimeValue.h"
#include <functional>
#include <map>
#include <memory>
#include <set>
#include <variant>
#include <optional>
#include <span>

namespace Elite {
namespace Translater {

struct TemplateEvaluation;
class Translation;

// A pass holds reusable rules only. Symbols and macro definitions belong to one run.
class IRTranslate {
public:
    using ExprRule = std::function<const IR::ValueExpr&(Translation&, AST::Expr)>;
    using StmtRule = std::function<const IR::Stmt&(Translation&, AST::Stmt)>;
    using Macro = std::function<const IR::ValueExpr&(Translation&, AST::MacroCall)>;

    // Loaders return a parsed Program or Module. IR nodes live in the caller's context.
    using Loader = std::function<AST::NodeRef(const std::string&)>;
    using Modules = std::map<std::string, const IR::Module*>;
    using Units = std::vector<std::string>;
    // Map an import in a given unit to one or more independent source units.
    using Resolver = std::function<Units(const std::string&, const std::string&)>;
    // Enter returns 0 for a new module, 1 to reuse a completed module,
    // or -1 for a back edge. Finish follows successful lowering only.
    using VisitUnit = std::function<int(const std::string&, bool finished)>;
    struct UnitIO {
        // A unique public provider is required before a template can move
        // its free names into an independent module.
        using Providers = std::map<std::string, std::set<std::string>>;
        std::function<AST::NodeRef(const std::string&, AST::NodeRef, const Providers&,
                                   const Providers&, const TemplateEvaluation&)> expand;
        VisitUnit visit;
        std::function<std::string_view(const std::string&)> loadIR;
        std::function<bool(const std::string&)> archived;
        std::function<bool(const std::string&)> publishing;
        std::function<void(const std::string&, std::string, const std::vector<AST::Decl>&)> publish;
    };
    struct SemanticRules {
        bool ownership = false;
        std::set<std::string> generators;
        std::set<std::pair<bool, std::string>> checks; // rewrite, function
    };
    using SemanticProviders = std::map<std::string, SemanticRules>;
    Modules translateUnits(IR::IRContext&, const Units&, const Loader&, const Resolver&,
                           bool allowScript = false,
                           const SemanticProviders& providers = {},
                           const UnitIO* io = nullptr) const;
    Modules translatePackage(IR::IRContext&, const std::string& entry, const Loader&) const;

    IRTranslate();
    PassManager passes;
    void onExpr(std::string kind, ExprRule rule);
    void onStmt(std::string kind, StmtRule rule);
    void onMacro(std::string name, Macro rule);

    const IR::Module& translate(IR::IRContext&, AST::Module, std::string name) const;
    const IR::Module& translateMain(IR::IRContext&, AST::Program) const;
    // Parsed files use Program as their root. Supplying a name selects module semantics.
    const IR::Module& translate(IR::IRContext&, AST::Program, std::string name) const;
    const IR::BlockStmt& translate(IR::IRContext&, AST::Program) const;
    const IR::ValueExpr& translate(IR::IRContext&, AST::Expr) const;

private:
    const IR::Module& module(IR::IRContext&, const std::vector<AST::Decl>&, std::string) const;
    friend class Translation;
    std::map<std::string, ExprRule> expressions;
    std::map<std::string, StmtRule> statements;
    std::map<std::string, Macro> macros;
};

// Callback context, valid only for the current traversal.
class Translation {
public:
    IR::IRContext& context;
    IR::IRBuilder builder;
    const IR::ValueExpr& expression(AST::Expr);
    const IR::Stmt& statement(AST::Stmt);
    const IR::Type& type(AST::TypeExpr);
    const IR::PlaceExpr& place(AST::Expr);
    void unify(IR::Values&);

private:
    friend class IRTranslate;
    friend AST::Syntax invokeEmbedded(const AST::Registry&, AST::Program, const std::string&,
                                      const std::vector<AST::Syntax>&);
    bool embeddedSyntax() const;
    struct Run;
    Run& run;
    Translation* layoutOwner = nullptr;
    struct Imports {
        std::map<std::string, Run*> units;
        std::set<const Run*> peers;
        bool accessible(const Run&, const std::string&) const;
        std::map<std::string, std::set<std::string>> qualifiers;
        template<class Table>
        Run& imported(const std::string&, Table Run::*, const std::string&,
                      const std::string& qualifier = {}) const;
    };
    Imports visible;
    const IR::Module& script(AST::Program);
    Translation* parent;
    const IR::FunctionSymbol* function;
    const IR::Symbol* localOwner;
    const IR::TypeParameter* parameter = nullptr;
    const IR::ParameterSymbol* descriptor = nullptr;
    const IR::Type* refinement = nullptr;
    bool isDescriptor(AST::Expr) const;
    bool denotesType(AST::Expr);
    const IR::Type& typeArgument(AST::Expr);
    void checkRuntimeType(const IR::Type&);
    void constraintPolicy();
    const IR::ValueExpr& genericCall(const IR::FunctionSymbol&, const std::vector<AST::Expr>&);
    const IR::LabelSymbol* loop;
    // A field expansion has a distinct continue target per generated iteration.
    const IR::LabelSymbol* fieldIteration = nullptr;
    bool specializing = false;
    const IR::LabelSymbol* region = nullptr;
    IR::Cleanups registered;
    std::map<const IR::LocalSymbol*, const IR::CleanupStmt*> owners;
    std::map<const IR::LocalSymbol*, const IR::LocalSymbol*> liveFlags;
    const IR::LocalSymbol* liveFlag(const IR::LocalSymbol&) const;
    void appendLocal(IR::Statements&, const IR::Stmt&);
    const IR::Stmt& registerOwner(const IR::VariableDeclStmt&);
    const IR::Stmt& releaseOwner(const IR::PlaceExpr&);
    template<class Update>
    const IR::ValueExpr& updatePlace(const IR::PlaceExpr&, Update);
    const IR::ValueExpr& replace(const IR::PlaceExpr&, const IR::ValueExpr&, bool move);
    using Event = Lifecycle::Event;
    bool managed(const IR::Type&, std::optional<Event> = {}) const;
    const IR::Stmt& lifetime(const IR::PlaceExpr&, Event);
    const IR::ValueExpr& notifyBinding(const IR::ValueExpr&, Event);
    const IR::CleanupStmt& cleanup(const IR::Stmt&);
    const IR::ValueExpr& own(const IR::ValueExpr&);
    IR::Cleanups cleanups(bool loopExit) const;
    const IR::Stmt& branch(AST::Stmt);
    // Keep the immutable tree available for inspection without elaborating it.
    using SyntaxValue = CT::Syntax;
    SyntaxValue quote(AST::Syntax);
    SyntaxValue literal(AST::Expr);
    std::optional<SyntaxValue> splice(AST::SpliceExpr, const IR::ValueExpr*&);
    std::optional<SyntaxValue> syntaxCall(AST::MacroCall);
    template<class F> decltype(auto) withInsertion(const SyntaxValue&, AST::Expr, F);
    const IR::ValueExpr& insert(const SyntaxValue&, AST::Expr);
    Translation* quoteScope = nullptr; // Lexical environment of $(...).
    Translation* insertionSite = nullptr; // Runtime path to enclosing closures.
    const IR::PlaceExpr& reference(AST::Expr, const IR::VariableSymbol&);
    std::map<const IR::VariableSymbol*, const IR::ParameterSymbol*> captured;
    enum class GeneratorKind { Syntax, Type, Metadata };
    Run* generator(const std::string&, const std::string& qualifier = {},
                   GeneratorKind kind = GeneratorKind::Syntax) const;
    using Fields = CT::Fields;
    using Field = CT::Field;
    Fields appendField(Fields, AST::CallExpr);
    using Pack = CT::Storage;
    using Meta = CT::Value;
    bool metadata(AST::TypeExpr) const;
    bool metadataFunction(AST::FunctionDecl) const;
    Meta metaInput(AST::Expr, AST::TypeExpr);
    Meta checkedMeta(AST::Expr, AST::TypeExpr);
    Meta constructMeta(AST::StructDecl, AST::CallExpr);
    bool metaCall(AST::Expr) const;
    using ConstraintValue = CT::ConstraintValue;
    using ConstraintList = CT::ConstraintList;
    void checkRewriteRule(const std::string&, size_t arity) const;
    Meta generate(Run&, AST::FunctionDecl, const std::vector<AST::Syntax>&, bool autoQuote, AST::SourceRange site = {});
    std::optional<Meta> metaConstant(AST::ConstDecl);
    bool matchesMeta(AST::TypeExpr, const Meta&);
    const IR::Type& reflectionTarget(AST::Expr);
    std::optional<Meta> reflect(AST::Expr);
    const IR::FunctionDecl& resolveBody(const IR::FunctionSymbol&, bool);
    CT::Node irFunction(AST::Expr);
    CT::Node irChild(CT::Node, size_t);
    Meta irProperty(CT::Node, const std::string&);
    Meta irMethod(CT::Node, const std::string&, AST::CallExpr);
    void chargeIR();
    Meta buildOperation(CT::FunctionBuilder&, AST::CallExpr);
    bool runtimeOnly(const IR::FunctionSymbol&) const;
    bool shadowsBuiltin(const std::string&) const;
    const Meta* constant(const std::string&) const;
    const IR::Type* namedType(const std::string&);
    std::optional<Meta> evaluate(AST::Expr);
    bool lambdaFrame = false;
    bool expressionFrame = false;
    const IR::ValueExpr& blockValue(AST::Expr, const IR::Type* expected, bool lambdaBody = false);
    std::optional<bool> staticCondition(const IR::ValueExpr&);
    const IR::ValueExpr& conditional(AST::IfExpr, const IR::Type* expected);
    IR::Parameters captures;
    IR::Values snapshots;
    const IR::ValueExpr& lambda(AST::LambdaExpr, const IR::Type*, const IR::Types& hints = {},
                                std::optional<AST::TypeExpr> resultPattern = {});
    bool inference() const;
    Run* reflectedPolicy(const std::string&, IR::Types, const IR::Type&);
    int64_t promotionRank(const IR::Type&, int64_t);
    int conversionCost(const IR::Type&, const IR::Type&);
    const IR::ValueExpr& coerce(const IR::ValueExpr&, const IR::Type&);
    const IR::Type& completeType(AST::TypeExpr, const IR::Type*);
    const IR::ValueExpr& partialInitializer(AST::TypeExpr, AST::Expr, const IR::Types& = {});
    std::span<const AST::Stmt> currentStatements;
    struct LocalHints { const IR::Type* target = nullptr; IR::Types inputs; };
    LocalHints localHints(AST::VarDecl, size_t arity);
    const IR::Module& checkSemantics(const IR::Module&);
    const IR::ValueExpr& contextualExpression(AST::Expr, const IR::Type&);
    const IR::ValueExpr& checkedExpression(AST::Expr, const IR::Type&);
    struct MetaExecution;
    Meta invoke(const std::string&, std::vector<Meta>);
    Meta traceGenerator(Run&, AST::FunctionDecl, AST::SourceRange, const std::function<Meta()>&);
    Meta invokeGenerator(Run&, const std::string&, std::vector<Meta>, AST::SourceRange);
    Meta executeGenerator(AST::FunctionDecl, size_t, const std::function<Meta(Translation&, size_t)>&);
    Meta interpret(const IR::ValueExpr&, bool staged = false);
    const IR::ValueExpr* runtimeConstant(const Meta&);
    const IR::ValueExpr& fold(const IR::ValueExpr&, bool staged = false);
    const IR::ValueExpr& foldConstant(AST::ConstDecl);
    bool bindConstant(AST::VarDecl);
    struct Argument { Translation& caller; AST::Expr syntax; };
    // Each Translation owns one lexical frame. Its lifetime pushes/pops the
    // frame without mutating the caller's environment (including on errors).
    using Binding = std::variant<const IR::VariableSymbol*, CT::Local, Argument>;
    using Symbols = std::map<std::string, Binding>;
    Symbols symbols;
    const Binding* lookup(const std::string&) const;
    Symbols snapshot() const;

    explicit Translation(Run&, Translation* outer = nullptr);
    Translation(const Translation&) = delete;
    const IR::ValueExpr& expand(AST::MacroCall);
    const IR::ValueExpr& read(AST::Identifier);
    const IR::BlockStmt& block(const std::vector<AST::Stmt>&, IR::Statements = {});
    const IR::ValueExpr& call(AST::CallExpr);
    const IR::ValueExpr& borrow(AST::Expr);
    void checkOwnership(const IR::IRNode&);
    void declareType(AST::Decl);
    const IR::ValueExpr* enumValue(AST::MemberExpr);
    const IR::ValueExpr& operatorCall(const std::string&, const std::vector<AST::Expr>&, IR::Values);
    static const std::map<std::string, IR::BinaryOp> arithmetic;
    const IR::ValueExpr& binary(AST::Expr);
    const IR::Module& lowerModule(const std::vector<AST::Decl>&);
    void prescan(AST::Decl);
    // Interpreter-only bodies read formal and local values from the active
    // interpreter frame. They must never enter the runtime module.
    bool interpreting = false;
    using Known = std::map<size_t, const IR::ValueExpr*>;
    const IR::FunctionDecl* define(AST::FunctionDecl, const IR::FunctionSymbol&, const Known& = {});
    const IR::FunctionSymbol& specialize(const IR::FunctionSymbol&, IR::Values&, std::vector<size_t>&);
    void checkStages() const;
    struct Callable {
        struct Parameter {
            std::string name;
            const IR::Type* type;
            const IR::ValueExpr* fallback;
            std::string mode;
        };
        const IR::FunctionSymbol* function = nullptr;
        const IR::StructType* record = nullptr;
        std::vector<Parameter> parameters;
        Run* definingUnit = nullptr;
        bool exported = false;
        const IR::ModuleSymbol* module = nullptr;
        const IR::TypeParameter* parameter = nullptr;
        bool comptime = false;
        std::vector<size_t> staticParameters;
        std::optional<AST::FunctionDecl> generic;
        std::vector<std::pair<std::string, TypeSystem::Requirements>> variables;
        std::vector<AST::Expr> guards;
        IR::Types placeholders;
        const IR::Type* resultPattern = nullptr;
    };
    void bindRequirements(Callable&, AST::Parameter);
    CT::Domain overloadDomain(const Callable&);
    size_t narrowestDomain(const std::vector<CT::Domain>&);
    bool guardsMatch(const Callable&, const IR::Types&);
    static Callable runtimePattern(const Callable&);
    Run* recordFamily(const std::string& name, const std::string& package = {}) const;
    Run* recordFamily(AST::Expr callee, std::string& name) const;
    using InstanceKey = TypeSystem::InstanceKey;
    using ScalarKey = InstanceKey::Scalar;
    const Callable& materializeRecord(InstanceKey,
        const std::string&, AST::Block, AST::Syntax, const IR::Types&, const IR::Types*, Callable*);
    const Callable& instantiateRecord(Run&, const std::string&, const IR::Types&, AST::Syntax, Callable* = nullptr);
    const Callable& recordConstructor(Run&, const std::string&, AST::CallExpr, IR::Values&,
                                      const std::vector<AST::TypeExpr>& patterns = {});
    void checkLayout(const IR::StructType&);
    IR::Types fieldTypes(AST::Block);
    const IR::StructDecl& defineRecord(AST::Block, const IR::Types&, IR::Origin, Callable&, bool overlap = false, IR::Types args = {});
    const IR::Type& placeholder(size_t index);
    std::string referenceName(AST::Expr);
    const IR::FunctionSymbol& functionReference(const std::vector<const Callable*>&, const IR::Types&, const IR::Type*,
                                                const std::string&, const IR::FunctionType* exact = nullptr);
    struct ResultHint { AST::NodeRef node; const IR::Type* type = nullptr; } resultHint;
    bool declareGeneric(Callable&, AST::FunctionDecl);
    bool hasTypePredicate(const std::string&, const std::string&) const;
    TypeSystem::Requirement reflectedRequirement(const std::string&, const std::string&, const std::vector<AST::TypeExpr>&);
    bool satisfies(const IR::Type&, const TypeSystem::Requirement&);
    Run* recordOwner(const IR::StructType&) const;
    const IR::FunctionSymbol* exactMethod(const IR::StructType&, const std::string&) const;
    TypeSystem::Requirement requirement(AST::TypeExpr);
    TypeSystem::Requirements requirements(const std::vector<AST::TypeExpr>&);
    const IR::ValueExpr& operatorPolicy(const std::string&, const std::string&, IR::TypeKind);
    const IR::Type* binaryResult(const std::string&, const IR::Type&, const IR::Type&);
    bool lambdaCompatible(AST::LambdaExpr, const IR::FunctionType&);
    struct ConstraintFailure {
        const IR::Type* type = nullptr;
        const TypeSystem::Requirement* rule = nullptr;
    };
    const IR::Type* solveBounds(const IR::Types&, const TypeSystem::Requirements&, bool diagnose,
                                Run* definition = nullptr, ConstraintFailure* failure = nullptr);
    const IR::FunctionDecl& concreteIR(const IR::FunctionSymbol&, const IR::Type&);
    const IR::FunctionSymbol& specialize(const Callable&, const IR::Types&);
    int implicitCost(const IR::Type&, const IR::Type&);
    int overloadRank(int cost, int converted, int defaults, int generic);
    const IR::ValueExpr& resolveOverload(const std::vector<const Callable*>&, const std::vector<AST::Expr>&,
                                        std::optional<AST::Expr>, const IR::Type*, const std::string&);
    const IR::ValueExpr& bindArguments(IR::Values, const std::vector<size_t>&, const Callable*,
                                       const std::function<const IR::ValueExpr&(IR::Values)>&);
    using Candidates = std::vector<const Callable*>;
    struct Actual {
        std::string keyword;
        AST::Expr syntax;
        const IR::Type* literal = nullptr;
        const IR::Type* type = nullptr;
        const IR::ValueExpr* value = nullptr;
    };
    struct Selection {
        const Callable* best = nullptr;
        IR::Types bindings;
        std::vector<size_t> order;
        const Callable* tie = nullptr;
        ConstraintFailure failure;
    };
    const IR::Type* literalType(AST::Expr);
    struct LambdaProbe;
    bool needsContext(AST::Expr, unsigned depth = 0) const;
    bool acceptsContext(AST::Expr, const IR::Type&, LambdaProbe*, int&);
    [[noreturn]] void overloadError(const std::string&, const Candidates&, const std::vector<Actual>&, bool,
                                    const ConstraintFailure* = nullptr);
    Selection selectOverload(const Candidates&, std::vector<Actual>&, const IR::Type*, const std::string&, LambdaProbe* = nullptr);
    std::optional<std::pair<Run*, AST::MacroDecl>> probeMacro(const std::string&);
    Candidates candidates(const std::string&, const std::string& package = {}) const;
    Candidates lookupCallee(AST::Expr);
    const Callable& resolve(const std::string&, const Candidates&, const std::vector<AST::Expr>&, IR::Values&);
    const IR::ValueExpr& apply(const Callable&, const std::vector<AST::Expr>&, const IR::Values& prepared = {}, std::optional<AST::Expr> = {});
    const IR::ValueExpr* defaultValue(AST::OptionalChild<AST::Expr>, const IR::Type&,
                                       const std::string& name);
    const IR::ValueExpr& expected(AST::Expr, const IR::Type&);
    const IR::PlaceExpr& projectionBase(AST::Expr);
};

}
}

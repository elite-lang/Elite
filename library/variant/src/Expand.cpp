#include "Expand.h"
#include "AST/Rewrite.h"
#include "BundledRules.h"
#include "EliteGrammar.h"
#include "Translater/EmbeddedSyntax.h"
#include <map>

namespace Elite::Variant {
namespace {
using namespace AST;

// Generated names contain '$', which cannot occur in a source identifier.
class Expansion {
    const Registry& r;
    std::map<std::string, VariantDecl> variants;
    unsigned serial = 0;

    Identifier id(const std::string& name) const { return Identifier(r, name); }
    MemberExpr field(Expr base, const std::string& name) const { return MemberExpr(r, base, id(name)); }
    Syntax generate(const std::string& name, const std::vector<Syntax>& args) {
        static const Program rules(Sdf::eliteParser().parse(Sdf::variantRules));
        return Translater::expandEmbedded(r, rules, name, args);
    }

    void emit(VariantDecl decl, std::vector<Stmt>& out) {
        auto name = decl.name().name();
        if (!variants.emplace(name, decl).second)
            throw std::invalid_argument("Duplicate variant: " + name);
        auto generated = generate("expandVariant", {decl});
        for (auto stmt : generated.as<Block>().statements()) out.push_back(stmt);
    }

    std::pair<std::string, std::string> alternative(Expr e) const {
        if (!e.is<MemberExpr>()) return {};
        auto m = e.as<MemberExpr>();
        if (!m.object().is<Identifier>()) return {};
        auto name = m.object().as<Identifier>().name();
        if (!variants.contains(name)) return {};
        return {name, m.member().name()};
    }

    // Bind the subject once. Payload reads occur only in the corresponding
    // tag arm, leaving exhaustiveness and duplicate checks to enum matching.
    template<class Match>
    NodeRef match(Match m) {
        auto temp = id("$subject" + std::to_string(serial++));
        auto arms = m.arms();
        std::string owner;
        for (auto& arm : arms) {
            auto p = arm.pattern();
            bool call = p.template is<CallExpr>();
            auto [name, key] = alternative(call ? p.template as<CallExpr>().callee() : p);
            if (name.empty()) continue;
            if (!owner.empty() && owner != name) throw std::invalid_argument("Mixed variant patterns");
            owner = name;
            auto bindings = generate("bindPayload", {p, variants.at(name), id(key), temp}).template as<Block>().statements();
            auto tag = field(id(name + "$Tag"), key);
            if constexpr (std::is_same_v<Match, MatchExpr>)
                arm = MatchArm(r, tag, BlockExpr(r, Block(r, bindings), arm.result()));
            else {
                auto body = arm.body().statements();
                bindings.insert(bindings.end(), body.begin(), body.end());
                arm = MatchStmtArm(r, tag, Block(r, bindings));
            }
        }
        if (owner.empty()) return m.node();
        auto init = VarDecl(r, temp, NamedType(r, owner), m.subject());
        auto dispatch = Match(r, field(temp, "$tag"), arms);
        if constexpr (std::is_same_v<Match, MatchExpr>)
            return BlockExpr(r, Block(r, {init}), dispatch).node();
        else return Block(r, {init, dispatch}).node();
    }

    NodeRef rewrite(NodeRef root) {
        unsigned functions = 0;
        Rewrite walk{r};
        // Lower patterns before visiting their children, otherwise a case
        // pattern would be mistaken for a constructor call.
        walk.before = [&](Syntax s, Rewrite::Edge) {
            if (s.is<FunctionDecl>()) ++functions;
            if (functions && s.is<VarDecl>()) {
                auto local = s.as<VarDecl>();
                if (!local.initializer() && local.type() && local.type().value().is<NamedType>() &&
                    variants.contains(local.type().value().as<NamedType>().name()))
                    throw std::invalid_argument("Variant requires an initializer: " + local.name().name());
            }
            if (s.is<MatchExpr>()) return match(s.as<MatchExpr>());
            if (s.is<MatchStmt>()) return match(s.as<MatchStmt>());
            if (s.is<CallExpr>() || s.is<MemberExpr>()) {
                auto member = s.is<CallExpr>() ? s.as<CallExpr>().callee() : s.as<Expr>();
                auto name = alternative(member).first;
                if (!name.empty())
                    return generate("constructCase", {s, variants.at(name), member.as<MemberExpr>().member()}).node();
            }
            return s.node();
        };
        walk.after = [&](Syntax s, Rewrite::Edge) {
            if (s.is<FunctionDecl>()) --functions;
            return s.node();
        };
        return walk.visit(root);
    }
public:
    explicit Expansion(const Registry& registry) : r(registry) {}
    NodeRef run(Program program) {
        std::vector<Stmt> out;
        for (auto stmt : program.statements())
            if (stmt.is<VariantDecl>()) emit(stmt.as<VariantDecl>(), out);
        for (auto stmt : program.statements())
            if (!stmt.is<VariantDecl>()) out.emplace_back(rewrite(stmt.node()));
        return program.withStatements(r, out).node();
    }
};
}
AST::NodeRef expand(const AST::Registry& r, AST::Program program) {
    return Expansion(r).run(program);
}
}

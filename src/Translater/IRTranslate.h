#pragma once
#include "AST/EliteNodes.h"
#include "IR/IRBuilder.h"
#include <functional>
#include <map>

namespace Elite {
namespace Translater {

class Translation;

// A pass holds reusable rules only. Symbols and macro definitions belong to one run.
class IRTranslate {
public:
    using ExprRule = std::function<const IR::ValueExpr&(Translation&, AST::Expr)>;
    using StmtRule = std::function<const IR::Stmt&(Translation&, AST::Stmt)>;
    using Macro = std::function<const IR::ValueExpr&(Translation&, AST::MacroCall)>;

    IRTranslate();
    void onExpr(std::string kind, ExprRule rule);
    void onStmt(std::string kind, StmtRule rule);
    void onMacro(std::string name, Macro rule);

    const IR::Module& translate(IR::IRContext&, AST::Module, std::string name) const;
    const IR::Module& translateMain(IR::IRContext&, AST::Program) const;
    const IR::BlockStmt& translate(IR::IRContext&, AST::Program) const;
    const IR::ValueExpr& translate(IR::IRContext&, AST::Expr) const;

private:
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

private:
    friend class IRTranslate;
    struct Run;
    Run& run;
    Translation* parent;
    const IR::FunctionSymbol* function;
    const IR::FunctionSymbol* localOwner;
    const IR::LabelSymbol* loop;
    std::map<std::string, const IR::VariableSymbol*> variables;
    struct Argument { Translation& caller; AST::Expr syntax; };
    std::map<std::string, Argument> arguments;

    explicit Translation(Run&, Translation* outer = nullptr);
    Translation(const Translation&) = delete;
    const IR::ValueExpr& expand(AST::MacroCall);
    const IR::ValueExpr& read(AST::Identifier);
    const IR::BlockStmt& block(const std::vector<AST::Stmt>&);
    void prescan(AST::Decl);
    const IR::FunctionDecl& define(AST::FunctionDecl);
    const IR::FunctionSymbol& lookupFunction(AST::Expr);
};

}
}

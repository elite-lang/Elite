#pragma once
#include "AST/EliteNodes.h"
#include "IR/Symbol.h"
#include <map>
#include <functional>

namespace Elite::Translater {

using IR::Visibility;

// Source paths are distinct from the keys used by the existing overload,
// type and macro tables. Only accessible paths participate in lookup.
struct NamespaceIndex {
    struct Binding {
        std::string key;
        Visibility visibility;
        std::string owner;
        bool constant = false;
    };
    using Table = std::map<std::string, Binding>;
    Table exports;
    std::map<std::string, Visibility> restricted;
    Table imports;
    std::function<void(NamespaceIndex&, const std::string&)> load;
    std::vector<AST::Stmt> bindLocals(IR::IRContext&, const std::vector<AST::Stmt>&);
    void import(const NamespaceIndex&, const std::string& qualifier, bool samePackage);
    std::map<AST::NodeRef, IR::SymbolScope> scopes;
    std::vector<AST::Decl> bind(IR::IRContext&, const IR::ModuleSymbol&, const std::vector<AST::Decl>&);
};

}

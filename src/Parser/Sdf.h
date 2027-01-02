#pragma once

#include "AST/Registry.h"
#include <stdexcept>
#include <compare>
#include <cstddef>
#include <filesystem>
#include <map>
#include <memory>
#include <span>
#include <utility>
#include <string>
#include <string_view>
#include <vector>

namespace Elite::Sdf {

// Offsets are zero-based. Lines and byte columns start at one.
struct SourcePosition {
    size_t offset = 0;
    size_t line = 1;
    size_t column = 1;
};

struct Declaration {
    std::string module;
    std::string source;
    SourcePosition begin, end; // half-open range in the grammar source

    std::string describe() const;
};

struct NodeId {
    size_t index;
    auto operator<=>(const NodeId&) const = default;
};

// One reduction, with child references in input order. An empty sequence
// represents a reduction with no nonterminal children.
struct Derivation {
    std::vector<NodeId> children;
    bool operator==(const Derivation&) const = default;
};

enum class NodeKind { Syntax, Lexical, Layout, Synthetic };

// Production IDs are local to a compiled grammar. All occurrences of one
// production share its metadata, even across parses by the same parser.
struct ProductionId {
    size_t index;
    auto operator<=>(const ProductionId&) const = default;
};

struct Production {
    NodeKind kind;
    std::string sort, constructor;
    Declaration origin;
    bool bracket = false;
};

struct ForestNode {
    ProductionId production;
    size_t begin, end; // half-open byte range in the parsed input

    // Multiple reductions of this production over the same span share a node.
    std::vector<Derivation> derivations;
};

struct Repair {
    NodeId node;
    size_t begin, end; // insertion if begin == end, otherwise skipped input
    std::string expected; // declaration available via result.production(node).origin
};

class Result;
struct ResultData;
struct Table;
struct Module;

struct SourceView {
    std::string_view name;
    std::string_view text;
};

class ParseError : public std::runtime_error {
public:
    using std::runtime_error::runtime_error;
};

struct AstBinding {
    std::string kind;
    // Named constants supply literals omitted by the scannerless forest.
    // Remaining fields consume grammar slots in schema order.
    std::map<std::string, std::string> constants;
    // Optional permutation of grammar slots in nonconstant schema field order.
    std::vector<size_t> slotOrder = {};
    // Optional and zero-or-more schema fields absent from this production consume no slot.
    std::vector<std::string> omitted = {};
    // Optional text constructor for integer tokens exceeding signed 64-bit storage.
    std::string overflowKind = {};
    // Turn expression operands into a call to this Elite function.
    std::string callee = {};
    bool quotedString = false;
    std::string stringPrefix = {};
};

struct AstBindings {
    AstBindings(); // pre-registers the standard Elite node kinds
    AST::Registry registry;
    std::map<std::string, AstBinding> constructors; // qualified Sort.Constructor
};

class Imploder;

// Half-open byte ranges in which a source-imported grammar is active.
using SyntaxScopes = std::map<std::string, std::vector<std::pair<size_t, size_t>>>;

class Grammar {
public:
    class Parser {
    public:
        // Strict parsing requires a unique tree. Use parseForest for diagnostics
        // and recover for editor repairs; neither chooses a semantic interpretation.
        AST::NodeRef parse(std::string_view input) const;
        AST::NodeRef parse(std::string_view input, const SyntaxScopes&) const;
        const AST::Registry& astRegistry() const;
        Result parseForest(std::string_view input) const;
        Result recover(std::string_view input, size_t maxRepairs = 2) const;

    private:
        friend class Grammar;
        friend struct SdfReference; // Bootstrap differential tests inspect the linked grammar.
        Parser() = default;
        std::shared_ptr<ResultData> run(std::string_view input, size_t budget,
                                        const SyntaxScopes* scopes = nullptr) const;
        std::shared_ptr<const Table> table;
        std::shared_ptr<const Imploder> imploder;
    };

    // Both loaders return the declared module name. Views are borrowed only
    // during the call. Imports are resolved when compiling a selected root.
    std::string loadSource(SourceView source);
    std::string loadFile(const std::filesystem::path& path);
    const Module& declaration(const std::string& name) const { return *modules.at(name); }
    std::vector<std::string> extensionImports(const std::string& module) const;
    Parser compile(const std::string& module, std::string start = {}, AstBindings bindings = {}) const;

private:
    std::map<std::string, std::shared_ptr<const Module>> modules;
};

// Copies share immutable storage. Views and references remain valid while
// at least one copy of this result is alive.
class Result {
public:
    bool accepted() const;
    bool recovered() const;
    size_t offset() const;
    std::string_view error() const;

    std::span<const NodeId> roots() const;
    size_t nodeCount() const;
    const ForestNode& node(NodeId id) const;
    const Production& production(NodeId id) const;
    // The first minimum-cost derivation, in occurrence order.
    std::span<const Repair> repairs() const;
    const Repair* repairFor(NodeId id) const;

    std::string ambiguity() const;
    bool ambiguous() const { return !ambiguity().empty(); }
    std::string tree(std::string_view input) const;

private:
    friend class Grammar::Parser;
    friend struct SdfReference; // Inspect scoped forests without AST construction.
    explicit Result(std::shared_ptr<const ResultData> storage)
        : data(std::move(storage)) {}
    std::shared_ptr<const ResultData> data;
};

} // namespace Elite::Sdf

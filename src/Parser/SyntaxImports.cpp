#include "EliteGrammar.h"
#include "EliteSource.h"
#include "BundledRules.h"
#include "Translater/EmbeddedSyntax.h"
#include "ImportPaths.h"
#include <algorithm>
#include <cctype>
#include <fstream>
#include <set>
#include <sstream>

namespace Elite::Sdf {
namespace {
namespace fs = std::filesystem;
struct Import {
    std::string name;
    size_t begin, end;
};

bool letter(char c) {
    return c == '_' || std::isalpha(static_cast<unsigned char>(c));
}

bool word(char c) {
    return letter(c) || std::isdigit(static_cast<unsigned char>(c));
}

bool identifier(std::string_view name) {
    return !name.empty() && letter(name.front()) && std::ranges::all_of(name, word);
}

// Mask only the directive. Keep byte offsets and line numbers for the full parse.
std::vector<Import> scan(std::string& text, std::vector<PackageImport>* packages = nullptr) {
    std::vector<Import> imports;
    std::vector<std::vector<size_t>> blocks(1);
    const std::string_view input(text);
    auto skip = [&](size_t i) {
        while (i < text.size()) {
            if (std::isspace(static_cast<unsigned char>(text[i]))) ++i;
            else if (input.substr(i, 2) == "//") {
                i = text.find('\n', i);
                if (i == std::string::npos) return text.size();
            } else break;
        }
        return i;
    };
    auto token = [&](size_t& i) {
        size_t start = i;
        while (i < text.size() && word(text[i])) ++i;
        return input.substr(start, i - start);
    };
    bool boundary = true;
    for (size_t i = 0; (i = skip(i)) < text.size();) {
        const auto start = i;
        if (text[i] == '"') {
            ++i;
            while (i < text.size()) {
                char c = text[i++];
                if (c == '"') break;
                if (c == '\\' && i < text.size()) ++i;
            }
            boundary = false;
        } else if (word(text[i])) {
            auto name = token(i);
            auto next = skip(i);
            if (name == "import" && token(next) == "syntax") {
                auto path = skip(next);
                // A module named 'syntax' is still a valid ordinary import.
                if (path < text.size() && letter(text[path])) {
                    next = path;
                    token(next);
                    while (next < text.size() && text[next] == '.') {
                        ++next;
                        if (!identifier(token(next))) throw std::invalid_argument("Invalid syntax module path");
                    }
                    auto module = text.substr(path, next - path);
                    next = skip(next);
                    if (!boundary || next == text.size() || text[next] != ';')
                        throw std::invalid_argument("Expected standalone import syntax " + module + ";");
                    i = next + 1;
                    blocks.back().push_back(imports.size());
                    imports.push_back({module, i, text.size()});
                    for (size_t j = start; j < i; ++j)
                        if (text[j] != '\n' && text[j] != '\r') text[j] = ' ';
                    continue;
                }
            }
            if (packages && name == "import" && blocks.size() == 1) {
                auto pos = skip(i);
                bool quoted = pos < text.size() && text[pos] == '"';
                if (quoted) ++pos;
                const auto first = pos;
                while (pos < text.size() && (word(text[pos]) || text[pos] == '.')) ++pos;
                if (pos > first && (!quoted || (pos < text.size() && text[pos] == '"')))
                    packages->push_back({text.substr(first, pos - first), first});
            }
            boundary = false;
        } else {
            auto c = text[i++];
            if (c == '{') blocks.emplace_back();
            if (c == '}' && blocks.size() > 1) {
                for (auto index : blocks.back()) imports[index].end = start;
                blocks.pop_back();
            }
            boundary = c == ';' || c == '{' || c == '}';
        }
    }
    return imports;
}

fs::path locate(const fs::path& root, const fs::path& directory, std::string name) {
    auto relative = name;
    std::replace(relative.begin(), relative.end(), '.', '/');
    auto parent = directory == root ? root : directory.parent_path();
    for (const auto& base : Imports::searchPaths(root, directory, parent, name)) {
        auto file = base / (relative + ".sdf3");
        if (!fs::is_regular_file(file)) continue;
        auto path = fs::canonical(file);
        auto local = path.lexically_relative(root);
        if (!local.empty() && *local.begin() != "..") return path;
    }
    throw std::invalid_argument("Syntax module not found: " + name);
}

// Bind extension constructors to the same typed IR rules as ordinary Elite expressions.
void bindRules(const fs::path& file, const std::string& module, const std::string& text, AstBindings& bindings) {
    if (module == "library.variant") {
        bindings.constructors[module + ":Elite.Stmt.VariantDecl"] = {"Elite.VariantDecl"};
        bindings.constructors[module + ":Elite.Stmt.VariantTrailing"] = {"Elite.VariantDecl"};
        bindings.constructors[module + ":library.variant.Alternative.VariantCase"] = {"Elite.VariantCase"};
    }
    if (module == "library.oo") {
        for (std::string kind : {"OOClassDecl", "OOInterfaceDecl"})
            bindings.constructors[module + ":Elite.Stmt." + kind] = {"Elite." + kind};
    }
    std::istringstream lines(text);
    std::string line;
    while (std::getline(lines, line)) {
        std::istringstream fields(line);
        std::string marker, directive, ctor, kind, target, extra;
        if (!(fields >> marker >> directive) || marker != "//") continue;
        if (directive == "@node") {
            AstBinding binding;
            if (!(fields >> ctor >> binding.kind) || !bindings.registry.contains(binding.kind))
                throw std::invalid_argument(file.string() + ": invalid @node binding");
            if (fields >> target) {
                std::getline(fields >> std::ws, extra);
                if (extra.empty()) throw std::invalid_argument("Missing @node constant");
                binding.constants[target] = extra;
            }
            if (!bindings.constructors.emplace(module + ":" + ctor, std::move(binding)).second)
                throw std::invalid_argument("Duplicate @node binding: " + ctor);
            continue;
        }
        if (directive != "@ir") continue;
        if (!(fields >> ctor >> kind >> target) || fields >> extra || !identifier(ctor))
            throw std::invalid_argument(file.string() + ": invalid @ir directive");
        AstBinding binding;
        if (kind == "binary" || kind == "unary") {
            binding.kind = kind == "binary" ? "Elite.BinaryExpr" : "Elite.UnaryExpr";
            binding.constants["op"] = target;
        } else if ((kind == "declarations" || kind == "module") && identifier(target)) {
            binding.kind = "Elite.ExpansionDecl";
            binding.constants["scope"] = kind;
            binding.callee = target;
        } else if ((kind == "call" || kind == "macro") && identifier(target)) {
            binding.kind = kind == "call" ? "Elite.CallExpr" : "Elite.MacroCall";
            if (kind == "macro") binding.omitted = {"body"};
            binding.callee = target;
        } else throw std::invalid_argument(file.string() + ": unsupported @ir rule: " + line);
        auto sort = binding.kind == "Elite.ExpansionDecl" ? ":Elite.Stmt." : ":Elite.Expr.";
        if (!bindings.constructors.emplace(module + sort + ctor, std::move(binding)).second)
            throw std::invalid_argument(file.string() + ": duplicate @ir rule: " + ctor);
    }
}
}

std::vector<std::string> packageImports(std::string text) {
    std::vector<std::string> result;
    for (auto& site : packageImportSites(std::move(text))) result.push_back(std::move(site.name));
    return result;
}

std::vector<PackageImport> packageImportSites(std::string text) {
    std::vector<PackageImport> result;
    if (text.find("import") != std::string::npos) scan(text, &result);
    return result;
}

AST::NodeRef parseSource(const Grammar::Parser& base, std::string text,
                         const fs::path& root, const fs::path& file, const Extensions& extensions) {
    if (text.find("import") == std::string::npos) return base.parse(text);
    auto imports = scan(text);
    if (imports.empty() && extensions.empty()) return base.parse(text);

    Grammar grammar;
    AstBindings bindings;
    loadElite(grammar, bindings);
    SyntaxScopes scopes;
    struct Extension {
        fs::path path;
        std::vector<std::string> dependencies;
    };
    std::map<std::string, Extension> graph;
    auto visit = [&](auto& self, const std::string& name, const fs::path& directory,
                     const Import& scope, std::set<std::string>& seen) -> void {
        if (name == "Elite") return;
        std::istringstream parts(name);
        std::string part;
        if (name.empty() || name.back() == '.')
            throw std::invalid_argument("Invalid syntax module name: " + name);
        while (std::getline(parts, part, '.'))
            if (!identifier(part)) throw std::invalid_argument("Invalid syntax module name: " + name);
        // Each standard grammar travels with the compiler, but is
        // activated only in source scopes that explicitly import it.
        const bool builtin = name == "library.variant" || name == "library.result" || name == "library.thread";
        auto path = builtin ? fs::path("library/" + name.substr(8) + ".sdf3") : locate(root, directory, name);
        auto [node, fresh] = graph.try_emplace(name, Extension{path, {}});
        if (node->second.path != path)
            throw std::invalid_argument("Conflicting syntax module paths for " + name);
        if (!seen.insert(name).second) return;
        scopes[name].emplace_back(scope.begin, scope.end);
        if (fresh) {
            std::string source;
            if (name == "library.thread") source = threadSource;
            else if (builtin) source = name == "library.result" ? resultSource : variantSource;
            else {
                std::ifstream input(path, std::ios::binary);
                if (!input) throw std::runtime_error("Cannot open " + path.string());
                source.assign(std::istreambuf_iterator<char>(input), {});
            }
            if (grammar.loadSource({path.string(), source}) != name)
                throw std::invalid_argument(path.string() + ": expected module " + name);
            node->second.dependencies = grammar.extensionImports(name);
            bindRules(path, name, source, bindings);
        }
        for (const auto& dep : node->second.dependencies)
            self(self, dep, path.parent_path(), scope, seen);
    };
    std::string wrapper = "module __EliteSource\nimports Elite";
    for (const auto& [path, source] : extensions) {
        auto name = grammar.loadSource({path, source});
        bindRules(path, name, source, bindings);
        wrapper += " " + name;
        scopes[name].emplace_back(0, text.size());
    }
    for (const auto& scope : imports) {
        std::set<std::string> seen;
        visit(visit, scope.name, file.parent_path(), scope, seen);
        wrapper += " " + scope.name;
    }
    auto module = grammar.loadSource({"<syntax imports>", wrapper});
    auto parser = grammar.compile(module, "Program", std::move(bindings));
    auto rootNode = parser.parse(text, scopes);
    // Each imported rule set implements expand(Syntax) -> Syntax. Keep the
    // order explicit so later passes see the declarations of earlier ones.
    auto apply = [&]<auto& data>(const char* name) {
        if (!graph.contains(name)) return;
        static const AST::Program rules(loadRules(data));
        rootNode = Translater::expandEmbedded(parser.astRegistry(), rules, AST::Program(rootNode)).node();
    };
    apply.operator()<variantRules>("library.variant");
    apply.operator()<ooRules>("library.oo");
    apply.operator()<resultRules>("library.result");
    apply.operator()<threadRules>("library.thread");
    return rootNode;
}
}

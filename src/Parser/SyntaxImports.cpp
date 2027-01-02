#include "EliteGrammar.h"
#include "SdfModule.h"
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
    fs::path path;
    std::string source;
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

fs::path locate(const fs::path& root, const fs::path& directory, std::string name);

std::string readUnit(const fs::path& path) {
    std::ifstream input(path, std::ios::binary);
    if (!input) throw std::runtime_error("Cannot open " + path.string());
    return {std::istreambuf_iterator<char>(input), {}};
}

// Mask imports that contribute only syntax. Keep byte offsets and line numbers for the full parse.
std::vector<Import> scan(std::string& text, const fs::path& root, const fs::path& file,
                         std::vector<PackageImport>* packages = nullptr) {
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
            if (name == "import" && boundary && !file.empty()) {
                auto first = skip(i);
                auto next = first;
                bool valid = identifier(token(next));
                while (valid && next < text.size() && text[next] == '.') {
                    ++next;
                    valid = identifier(token(next));
                }
                auto module = text.substr(first, next - first);
                next = skip(next);
                if (valid && next < text.size() && text[next] == ';') {
                    const bool builtin = module == "library.variant" || module == "library.result";
                    auto path = builtin ? fs::path("library/" + module.substr(8) + ".e")
                                        : locate(root, file.parent_path(), module);
                    if (!path.empty()) {
                        std::string code = builtin ? (module == "library.result" ? resultSource : variantSource)
                                                   : readUnit(path);
                        auto declarations = extractSyntax(code);
                        for (auto& decl : declarations) {
                            blocks.back().push_back(imports.size());
                            imports.push_back({decl.name, next + 1, text.size(), path, std::move(decl.source)});
                        }
                        if (!declarations.empty() && code.find_first_not_of(" \t\r\n") == std::string::npos) {
                            i = next + 1;
                            for (size_t j = start; j < i; ++j)
                                if (text[j] != '\n' && text[j] != '\r') text[j] = ' ';
                            continue;
                        }
                    }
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
        auto file = base / (relative + ".e");
        if (!fs::is_regular_file(file)) {
            // A nearer code package shadows more distant syntax of the same name.
            if (fs::is_directory(base / relative) ||
                fs::is_regular_file(base / (relative + ".elp"))) return {};
            continue;
        }
        auto path = fs::canonical(file);
        if (path.extension() != ".e") throw std::invalid_argument("Expected .e syntax source: " + path.string());
        auto local = path.lexically_relative(root);
        if (!local.empty() && *local.begin() != "..") return path;
    }
    return {};
}

// Bind extension constructors to the same typed IR rules as ordinary Elite expressions.
void bindRules(const fs::path& file, const std::string& module, const std::string& text, AstBindings& bindings) {
    if (module == "library.variant") {
        bindings.constructors[module + ":Elite.Stmt.VariantDecl"] = {"Elite.VariantDecl"};
        bindings.constructors[module + ":Elite.Stmt.VariantTrailing"] = {"Elite.VariantDecl"};
        bindings.constructors[module + ":library.variant.Alternative.VariantCase"] = {"Elite.VariantCase"};
    }
    if (module == "library.oo.views") {
        for (std::string kind : {"OOClassDecl", "OOInterfaceDecl"})
            bindings.constructors[module + ":Elite.Stmt." + kind] = {"Elite." + kind};
    }
    std::istringstream lines(text);
    std::string line;
    while (std::getline(lines, line)) {
        std::istringstream fields(line);
        std::string marker, directive, ctor, kind, target, extra;
        if (!(fields >> marker >> directive) || marker != "bind") continue;
        if (directive == "node") {
            AstBinding binding;
            if (!(fields >> ctor >> binding.kind) || !bindings.registry.contains(binding.kind))
                throw std::invalid_argument(file.string() + ": invalid node binding");
            if (fields >> target) {
                std::getline(fields >> std::ws, extra);
                if (extra.empty()) throw std::invalid_argument("Missing node constant");
                binding.constants[target] = extra;
            }
            if (!bindings.constructors.emplace(module + ":" + ctor, std::move(binding)).second)
                throw std::invalid_argument("Duplicate node binding: " + ctor);
            continue;
        }
        if (directive != "ir") continue;
        if (!(fields >> ctor >> kind >> target) || fields >> extra || !identifier(ctor))
            throw std::invalid_argument(file.string() + ": invalid ir directive");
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
        } else throw std::invalid_argument(file.string() + ": unsupported ir rule: " + line);
        auto sort = binding.kind == "Elite.ExpansionDecl" ? ":Elite.Stmt." : ":Elite.Expr.";
        if (!bindings.constructors.emplace(module + sort + ctor, std::move(binding)).second)
            throw std::invalid_argument(file.string() + ": duplicate ir rule: " + ctor);
    }
}
}

// Split before building the parse table. Strings, comments and grammar character
// classes may contain braces. Never move any byte of the remaining Elite code.
std::vector<SyntaxDeclaration> extractSyntax(std::string& code) {
    std::vector<SyntaxDeclaration> declarations;
    if (code.find("syntax") == std::string::npos) return declarations;
    const std::string_view text(code);
    auto skip = [&](size_t& i) {
        while (i < text.size()) {
            if (std::isspace(static_cast<unsigned char>(text[i]))) ++i;
            else if (text.substr(i, 2) == "//") {
                while (i < text.size() && text[i] != '\n') ++i;
            } else break;
        }
    };
    auto literal = [&](size_t& i) {
        char close = text[i++] == '[' ? ']' : '"';
        while (i < text.size()) {
            char c = text[i++];
            if (c == close) return;
            if (c == '\\' && i < text.size()) ++i;
        }
    };
    size_t depth = 0;
    bool boundary = true;
    for (size_t i = 0; i < text.size();) {
        skip(i);
        if (i == text.size()) break;
        if (text[i] == '"') { literal(i); boundary = false; continue; }
        if (depth || !boundary || text.substr(i, 6) != "syntax" ||
            (i + 6 < text.size() && word(text[i + 6]))) {
            auto c = text[i++];
            if (c == '{') ++depth;
            if (c == '}' && depth) --depth;
            boundary = c == '}' || c == ';';
            continue;
        }
        auto start = i;
        i += 6;
        skip(i);
        auto first = i;
        while (i < text.size() && (word(text[i]) || text[i] == '.')) ++i;
        auto name = code.substr(first, i - first);
        skip(i);
        if (name.empty() || i == text.size() || text[i] != '{') {
            // "syntax" remains a legal identifier in expressions.
            boundary = false;
            continue;
        }
        auto body = ++i;
        depth = 1;
        while (depth && i < text.size()) {
            skip(i);
            if (i == text.size()) break;
            if (text[i] == '"' || text[i] == '[') { literal(i); continue; }
            if (text[i] == '{') ++depth;
            if (text[i] == '}') --depth;
            ++i;
        }
        if (depth) throw std::invalid_argument("Unclosed syntax declaration " + name);
        std::string source(std::count(code.begin(), code.begin() + start, '\n'), '\n');
        source += "syntax " + name + " {";
        if (body < i && text[body] != '\n' && text[body] != '\r') source += '\n';
        source.append(code, body, i - body - 1);
        source += "\n}\n";
        declarations.push_back({name, std::move(source), i});
        for (size_t j = start; j < i; ++j)
            if (code[j] != '\n' && code[j] != '\r') code[j] = ' ';
    }
    return declarations;
}

std::vector<std::string> packageImports(std::string text) {
    std::vector<std::string> result;
    for (auto& site : packageImportSites(std::move(text))) result.push_back(std::move(site.name));
    return result;
}

std::vector<PackageImport> packageImportSites(std::string text, const fs::path& root, const fs::path& file) {
    std::vector<PackageImport> result;
    if (text.find("import") != std::string::npos) {
        extractSyntax(text);
        scan(text, root, file, &result);
    }
    return result;
}

AST::NodeRef parseSource(const Grammar::Parser& base, std::string text,
                         const fs::path& root, const fs::path& file, const Extensions& extensions) {
    auto local = extractSyntax(text);
    auto imports = scan(text, root, file);
    if (imports.empty() && extensions.empty() && local.empty()) return base.parse(text);

    Grammar grammar;
    AstBindings bindings;
    loadElite(grammar, bindings);
    SyntaxScopes scopes;
    std::map<std::string, fs::path> paths;
    std::string wrapper = "syntax __EliteSource\nuse Elite";
    auto add = [&](const fs::path& path, const std::string& source) {
        auto name = grammar.loadSource({path.string(), source});
        bindRules(path, name, source, bindings);
        paths.emplace(name, path);
        wrapper += " " + name;
        return name;
    };
    for (const auto& [path, source] : extensions) {
        auto name = add(path, source);
        scopes[name].emplace_back(0, text.size());
    }
    for (const auto& decl : local) {
        if (decl.name == "Elite") {
            Grammar replacement;
            replacement.compile(replacement.loadSource({file.string(), decl.source}));
            continue;
        }
        add(file, decl.source);
    }
    // Register all siblings before resolving dependencies, including forward references.
    for (const auto& scope : imports) {
        if (!paths.contains(scope.name)) add(scope.path, scope.source);
        else if (paths.at(scope.name) != scope.path)
            throw std::invalid_argument("Conflicting syntax declarations for " + scope.name);
    }
    auto activate = [&](auto& self, const std::string& name, size_t begin, size_t end,
                        std::set<std::string>& seen, bool scoped) -> void {
        if (name == "Elite" || !seen.insert(name).second) return;
        scopes[name].emplace_back(begin, end);
        if (scoped) grammar.extensionImports(name);
        for (const auto& [dep, origin] : grammar.declaration(name).imports) {
            if (dep == "Elite") continue;
            if (!paths.contains(dep)) {
                auto path = locate(root, paths.at(name).parent_path(), dep);
                if (!path.empty()) {
                    auto code = readUnit(path);
                    for (auto& decl : extractSyntax(code))
                        if (decl.name == dep) add(path, decl.source);
                }
                if (!paths.contains(dep)) throw std::invalid_argument(origin.describe() + ": unknown module " + dep);
            }
            self(self, dep, begin, end, seen, scoped);
        }
    };
    for (const auto& decl : local) {
        std::set<std::string> seen;
        activate(activate, decl.name, decl.after, text.size(), seen, false);
    }
    for (const auto& scope : imports) {
        std::set<std::string> seen;
        activate(activate, scope.name, scope.begin, scope.end, seen, true);
    }
    auto module = grammar.loadSource({"<syntax imports>", wrapper});
    auto parser = grammar.compile(module, "Program", std::move(bindings));
    // A declaration-only unit has no runtime statements. Parsing thousands
    // of padding bytes as layout can build a very large parse forest.
    if (!local.empty() && text.find_first_not_of(" \t\r\n") == std::string::npos)
        return base.parse("");
    auto rootNode = parser.parse(text, scopes);
    // Each imported rule set implements expand(Syntax) -> Syntax. Keep the
    // order explicit so later passes see the declarations of earlier ones.
    auto apply = [&]<auto& data>(const char* name) {
        if (!scopes.contains(name)) return;
        static const AST::Program rules(loadRules(data));
        rootNode = Translater::expandEmbedded(parser.astRegistry(), rules, AST::Program(rootNode)).node();
    };
    apply.operator()<variantRules>("library.variant");
    apply.operator()<ooRules>("library.oo.views");
    apply.operator()<resultRules>("library.result");
    return rootNode;
}
}

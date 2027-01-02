#include "Diagnostic.h"
#include "Parser/InputError.h"
#include "SourcePackages.h"
#include "Specialize.h"
#include "SyntaxEditor.h"
#include "StandardLibrary.h"
#include "IR/Type.h"
#include "Parser/EliteGrammar.h"
#include "ImportPaths.h"
#include <algorithm>
#include <fstream>
#include <iterator>
#include <regex>
#include <sstream>

namespace Elite::Translater {
namespace fs = std::filesystem;

static IRTranslate::Units sources(const fs::path& root, const fs::path& path) {
    auto relative = path.lexically_relative(root);
    if (relative.empty() || *relative.begin() == "..")
        throw std::invalid_argument("Source outside import root: " + path.string());
    if (fs::is_regular_file(path) && path.extension() == ".e")
        return {relative.generic_string()};
    if (!fs::is_directory(path))
        throw std::invalid_argument("Expected a directory or .e file: " + path.string());

    IRTranslate::Units files;
    for (const auto& entry : fs::directory_iterator(path)) {
        if (entry.path().extension() == ".e" && !entry.is_symlink() && entry.is_regular_file())
            files.push_back(entry.path().lexically_relative(root).generic_string());
    }
    if (files.empty()) throw std::invalid_argument("No .e files in " + path.string());
    std::sort(files.begin(), files.end());
    return files;
}

// Nested-only directories such as compiler/ir are namespaces, not packages.
static bool packageDirectory(const fs::path& path) {
    if (!fs::is_directory(path)) return false;
    for (const auto& entry : fs::directory_iterator(path)) {
        if (entry.path().extension() == ".e" && !entry.is_symlink() && entry.is_regular_file())
            return true;
    }
    return false;
}

static std::string readFile(const fs::path& path) {
    std::ifstream input(path, std::ios::binary);
    if (!input) throw std::runtime_error("Cannot open " + path.string());
    return std::string(std::istreambuf_iterator<char>(input), {});
}

static IRTranslate::SemanticRules semanticRules(const Sdf::Extensions& extensions) {
    IRTranslate::SemanticRules rules;
    for (const auto& [name, text] : extensions) {
        std::istringstream lines(text);
        std::string line;
        while (std::getline(lines, line)) {
            std::istringstream words(line);
            std::string bind, directive, capability, predicate, extra;
            if (!(words >> bind >> directive) || bind != "bind" || directive != "semantic") continue;
            words >> capability;
            if (capability == "ownership" && !(words >> extra)) {
                rules.ownership = true;
            } else if ((capability == "check" || capability == "rewrite" || capability == "generate") && (words >> predicate) && !(words >> extra) &&
                       std::regex_match(predicate, std::regex("[A-Za-z_][A-Za-z_0-9]*"))) {
                if (capability == "generate") rules.generators.insert(predicate);
                else rules.checks.emplace(capability == "rewrite", predicate);
            } else {
                throw std::invalid_argument(name + ": unsupported semantic capability " + capability);
            }
        }
    }
    return rules;
}

fs::path importRoot(const fs::path& entry) {
    auto directory = fs::is_directory(entry) ? entry : entry.parent_path();
    for (auto base = directory; ; base = base.parent_path()) {
        if (Imports::marked(base)) return base;
        if (base == base.parent_path()) break;
    }
    return directory.parent_path();
}

IRTranslate::Modules compileSource(IR::IRContext& context, const fs::path& entry,
                                   const Sdf::Grammar::Parser& parser, ELP::Package* output, const SourceLoader* loader) {
    auto path = fs::canonical(entry);
    auto directory = fs::is_directory(path) ? path : path.parent_path();
    auto root = loader ? loader->root : importRoot(path);
    auto read = [&](const fs::path& file) {
        return loader ? loader->read(file) : readFile(file);
    };
    auto members = [&](const fs::path& target) {
        if (!loader) return sources(root, target);
        IRTranslate::Units units;
        for (auto& file : loader->files(target, ".e")) {
            auto relative = file.lexically_relative(root);
            if (relative.empty() || *relative.begin() == "..")
                throw std::invalid_argument("Source outside import root: " + file.string());
            units.push_back(relative.generic_string());
        }
        if (units.empty()) throw std::invalid_argument("No .e files in " + target.string());
        return units;
    };
    auto extensionsIn = [&](const fs::path& target) {
        Sdf::Extensions result;
        for (const auto& unit : members(target)) {
            auto code = read(root / unit);
            auto declarations = Sdf::extractSyntax(code);
            for (auto& decl : declarations) {
                auto key = fs::path(unit).filename().string();
                if (declarations.size() > 1) key += "." + decl.name + ".e";
                if (!result.emplace(key, std::move(decl.source)).second)
                    throw std::invalid_argument("Duplicate syntax declaration in " + unit);
            }
        }
        return result;
    };
    auto packageParent = directory == root ? root : directory.parent_path();
    IRTranslate::Units entries;
    auto publishing = [&](const std::string& unit) {
        return output && std::binary_search(entries.begin(), entries.end(), unit);
    };
    if (output) {
        auto extensions = extensionsIn(path);
        if (!extensions.empty()) {
            // Validate the exported grammar and constructor bindings before publication.
            Sdf::parseSource(parser, "import validation;", root, path, extensions);
        }
        if (semanticRules(extensions).ownership) output->add("semantic/ownership", {1, true, {}});
        for (auto& [name, text] : extensions)
            output->add("grammar/" + name, {1, true, std::move(text)});
    }

    entries = members(path);

    // Archive units use virtual names and never need extraction to disk.
    IRTranslate::SemanticProviders providers;
    std::map<fs::path, ELP::Package> packages;
    std::map<std::string, fs::path> owners;
    auto archive = [&](const fs::path& file) -> const ELP::Package& {
        auto it = packages.find(file);
        if (it != packages.end()) return it->second;
        auto package = ELP::Package::open(file);
        package.checkCompatibility();
        return packages.emplace(file, std::move(package)).first->second;
    };
    auto locate = [&](const std::string& unit, const std::string& name) -> fs::path {
        auto local = owners.contains(unit) ? owners.at(unit).parent_path() : (root / unit).parent_path();
        if (loader) {
            auto result = loader->locate(local, packageParent, name);
            if (result == "!invalid") throw std::invalid_argument(unit + ": invalid import " + name);
            if (result == "!outside") throw std::invalid_argument("Package outside import root: " + name);
            if (!result.empty()) return result;
        } else {
            static const std::regex valid(R"([a-zA-Z_][a-zA-Z_0-9]*(\.[a-zA-Z_][a-zA-Z_0-9]*)*)");
            if (!std::regex_match(name, valid))
                throw std::invalid_argument(unit + ": invalid import " + name);
            auto relative = name;
            std::replace(relative.begin(), relative.end(), '.', '/');
            for (const auto& base : Imports::searchPaths(root, local, packageParent, name)) {
                for (auto suffix : {".e", "", ".elp"}) {
                    auto file = base / (relative + suffix);
                    if (*suffix ? !fs::is_regular_file(file) : !packageDirectory(file)) continue;
                    auto resolved = fs::canonical(file);
                    if (*resolved.lexically_relative(root).begin() == "..")
                        throw std::invalid_argument("Package outside import root: " + name);
                    return resolved;
                }
            }
        }
        if (name == "std" || standardLibrary.contains(name)) return {};
        throw std::invalid_argument(unit + ": package or file not found: " + name);
    };
    auto parseUnit = [&](const std::string& unit) -> AST::NodeRef {
        try {
            if (unit.starts_with("@std.")) return parser.parse(standardLibrary.at(unit.substr(1)));
            if (owners.contains(unit)) {
                const auto& package = archive(owners.at(unit));
                auto name = fs::path(unit).filename().string();
                if (package.find("ast/" + name)) return package.unit(name, parser.astRegistry());
                return parser.astRegistry().make("Elite.Program", AST::Fields(1));
            }
            auto text = read(root / unit);
            Sdf::Extensions extensions;
            for (const auto& [name, offset] : Sdf::packageImportSites(text, root, root / unit)) {
                fs::path file;
                try {
                    file = locate(unit, name);
                } catch (const std::invalid_argument& error) {
                    auto reason = std::string_view(error.what());
                    if (reason.starts_with(unit + ": ")) reason.remove_prefix(unit.size() + 2);
                    throw LocatedError(unit, Sdf::inputRange(text, offset, offset + name.size()),
                                       std::string(reason), error.what());
                }
                if (file.extension() == ".elp") {
                    const auto& package = archive(file);
                    for (const auto& key : package.grammars())
                        extensions.emplace(file.string() + "/" + key, package.find("grammar/" + key)->bytes);
                } else if (fs::is_directory(file)) {
                    for (auto& [key, source] : extensionsIn(file))
                        extensions.emplace((file / key).string(), std::move(source));
                }
            }
            auto tree = Sdf::parseSource(parser, std::move(text), root, root / unit, extensions);
            SyntaxEditor edit{parser.astRegistry()};
            return edit.adopt(tree);
        } catch (const LocatedError&) {
            throw;
        } catch (const Sdf::InputError& e) {
            throw LocatedError(unit, e.range, e.what(), e.what());
        } catch (const std::exception& e) {
            throw std::invalid_argument(unit + ": " + e.what());
        }
    };
    IR::TypeContext types(context);
    auto resolve = [&](const std::string& unit, const std::string& name) {
        if (name == "$constraints") return IRTranslate::Units{name};
        if (name.starts_with(Sdf::instancePrefix)) return IRTranslate::Units{name};
        // Embedded dependencies recorded in a shared instance cannot be
        // redirected by a consumer's local std directory.
        if (unit.starts_with(Sdf::instancePrefix) && name.starts_with("@std.") &&
            standardLibrary.contains(name.substr(1))) return IRTranslate::Units{name};
        if (owners.contains(unit)) {
            auto file = owners.at(unit);
            if (archive(file).find("ast/" + name + ".e") || archive(file).find("ir/" + name + ".e"))
                return IRTranslate::Units{(file.lexically_relative(root) / (name + ".e")).generic_string()};
        }
        auto file = locate(unit, name);
        if (file.empty()) {
            if (name == "std") {
                IRTranslate::Units all;
                for (auto& [module, _] : standardLibrary) all.push_back("@" + std::string(module));
                return all;
            }
            if (standardLibrary.contains(name)) return IRTranslate::Units{"@" + name};
        }
        if (publishing(unit) && !publishing(file.lexically_relative(root).generic_string()) && !output->find("import/" + name))
            output->add("import/" + name, {1, true, {}});
        if (file.extension() != ".elp") {
            auto units = members(file);
            if (fs::is_directory(file)) {
                auto rules = semanticRules(extensionsIn(file));
                for (auto& id : units) providers.emplace(id, rules);
            }
            return units;
        }
        IRTranslate::Units units;
        for (const auto& name : archive(file).units()) {
            auto id = (file.lexically_relative(root) / name).generic_string();
            owners.emplace(id, file);
            units.push_back(id);
        }
        Sdf::Extensions grammars;
        for (auto& key : archive(file).grammars())
            grammars.emplace(key, archive(file).find("grammar/" + key)->bytes);
        auto rules = semanticRules(grammars);
        if (archive(file).find("semantic/ownership")) rules.ownership = true;
        for (auto& id : units) providers.emplace(id, rules);
        return units;
    };
    // Inspect declarations without recursively expanding dependencies. The
    // translator still owns import ordering and cycle diagnostics.
    std::map<std::string, AST::NodeRef> trees;
    std::map<std::string, std::vector<AST::NodeRef>> exported;
    auto raw = [&](const std::string& unit) {
        if (auto it = trees.find(unit); it != trees.end()) return it->second;
        auto tree = parseUnit(unit);
        for (auto item : AST::Program(tree).statements())
            if (item.is<AST::TemplateDecl>()) exported[unit].push_back(item.node());
        trees.emplace(unit, tree);
        return tree;
    };
    auto load = [&](const std::string& unit) -> AST::NodeRef {
        if (unit == "$constraints") return parser.parse(defaultConstraints);
        if (unit.starts_with(Sdf::instancePrefix)) return Sdf::standardInstance(parser, unit, types);
        auto tree = raw(unit);
        if (unit.starts_with("@std.")) return tree;
        auto program = AST::Program(tree);
        if (owners.contains(unit)) {
            // Published declarations have already been expanded by the producer.
            if (!exported.contains(unit)) return tree;
            auto items = program.statements();
            std::erase_if(items, [](AST::Stmt s) { return s.is<AST::TemplateDecl>(); });
            return program.withStatements(parser.astRegistry(), items).node();
        }
        return tree;
    };
    IRTranslate::UnitIO io;
    io.expand = [&](const std::string& unit, AST::NodeRef tree, const IRTranslate::UnitIO::Providers& functions,
                    const IRTranslate::UnitIO::Providers& typeOwners, const TemplateEvaluation& evaluation) -> AST::NodeRef {
        if (unit.starts_with(Sdf::instancePrefix) || owners.contains(unit)) return tree;
        if (unit.starts_with("@std.")) return Sdf::specializeStandard(parser, tree, {}, types);
        // Only selected declarations can contribute imports and templates.
        tree = Sdf::selectDeclarations(parser, tree, evaluation, types);
        auto program = AST::Program(tree);
        Sdf::TemplateImports imports;
        imports.evaluation = &evaluation;
        auto providedBy = [](const auto& providers, const std::string& symbol, const std::string& module) {
            auto entry = providers.find(symbol);
            return entry != providers.end() && entry->second.size() == 1 && entry->second.contains(module);
        };
        if (providedBy(functions, "hashKey", "@std.hash") && providedBy(functions, "keysEqual", "@std.hash"))
            imports.standardProviders.insert("@std.hash");
        if (providedBy(functions, "freshArenaEpoch", "@std.memory") &&
            providedBy(functions, "invalidArenaId", "@std.memory") && providedBy(typeOwners, "ArenaId", "@std.memory"))
            imports.standardProviders.insert("@std.memory");
        std::map<std::string, std::string> packagesByUnit;
        for (auto item : program.statements()) {
            if (!item.is<AST::ImportDecl>()) continue;
            auto path = item.as<AST::ImportDecl>().path();
            if (imports.declarations.contains(path)) continue;
            auto& visible = imports.declarations[path];
            // A synthetic instance resolves imports from the project root.
            // A caller-local package with the same spelling must stay local.
            auto target = locate(unit, path);
            if (!target.empty()) {
                try {
                    if (target == locate("", path)) imports.stablePackages.insert(path);
                } catch (const std::invalid_argument&) {
                    // The package is only visible relative to the caller.
                }
            }
            for (auto& dep : resolve(unit, path)) {
                if (dep.starts_with("@std.")) continue;
                if (imports.stablePackages.contains(path)) packagesByUnit.emplace(dep, path);
                raw(dep);
                if (auto it = exported.find(dep); it != exported.end())
                    visible.insert(visible.end(), it->second.begin(), it->second.end());
            }
        }
        for (auto& [type, ids] : typeOwners) {
            if (ids.size() != 1) continue;
            auto package = packagesByUnit.find(*ids.begin());
            if (package != packagesByUnit.end()) imports.importedTypes.emplace(type, package->second + "." + type);
        }
        try {
            return Sdf::specializeStandard(parser, tree, imports, types);
        } catch (const std::invalid_argument& e) {
            throw std::invalid_argument(unit + ": " + e.what());
        }
    };
    if (loader) io.visit = loader->visit;
    io.publishing = publishing;
    io.archived = [&](const std::string& name) { return owners.contains(name); };
    io.loadIR = [&](const std::string& unit) -> std::string_view {
        if (!owners.contains(unit)) return {};
        return archive(owners.at(unit)).ir(fs::path(unit).filename().string());
    };
    io.publish = [&](const std::string& unit, std::string bytes, const std::vector<AST::Decl>& syntax) {
        auto name = fs::path(unit).filename().string();
        bool hasIR = !bytes.empty();
        if (hasIR) output->addIR(name, std::move(bytes));
        if (!syntax.empty() || exported.contains(unit) || !hasIR) {
            AST::Fields fields(1);
            // Extension grammars and declaration generators can contribute
            // fragments from different registries to one residual program.
            SyntaxEditor edit{parser.astRegistry()};
            if (auto it = exported.find(unit); it != exported.end())
                for (auto& node : it->second) fields.front().emplace_back(edit.adopt(node));
            for (auto& d : syntax) fields.front().emplace_back(edit.adopt(d.node()));
            output->addUnit(name, *parser.astRegistry().make("Elite.Program", std::move(fields)));
        }
    };
    auto modules = IRTranslate().translateUnits(context, entries, load, resolve,
                                                !output && fs::is_regular_file(path), providers, &io);
    // The private rules are evaluated by the compiler only. Do not export
    // policy helpers or link their code into user programs.
    modules.erase("$constraints");
    specializeKnownGenerics(context, modules);
    return modules;
}
}

#include "Parser/EliteGrammar.h"
#include "SourcePackages.h"
#include <algorithm>
#include <fstream>
#include <iterator>
#include <regex>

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

IRTranslate::Modules compileSource(IR::IRContext& context, const fs::path& entry,
                                   const Sdf::Grammar::Parser& parser) {
    auto path = fs::canonical(entry);
    auto directory = fs::is_directory(path) ? path : path.parent_path();
    auto root = directory.parent_path();
    auto load = [&](const std::string& unit) {
        std::ifstream input(root / unit, std::ios::binary);
        if (!input) throw std::runtime_error("Cannot open " + unit);
        std::string text(std::istreambuf_iterator<char>(input), {});
        try {
            // The extended grammar is opt-in. Verify the parsed import before
            // accepting any extended syntax, including for dependency files.
            if (text.find("ownership") != std::string::npos) {
                static const auto extended = Sdf::ownershipParser();
                try {
                    auto node = extended.parse(text);
                    for (auto stmt : AST::Program(node).statements())
                        if (stmt.is<AST::ImportDecl>() && stmt.as<AST::ImportDecl>().path() == "ownership")
                            return node;
                } catch (const Sdf::ParseError&) {
                    // Let the caller's grammar handle unrelated source.
                }
            }
            return parser.parse(text);
        } catch (const Sdf::ParseError& e) {
            throw std::invalid_argument(unit + ": " + e.what());
        }
    };
    auto resolve = [&](const std::string& unit, const std::string& name) {
        static const std::regex valid(R"([a-zA-Z_][a-zA-Z_0-9]*(\.[a-zA-Z_][a-zA-Z_0-9]*)*)");
        if (!std::regex_match(name, valid))
            throw std::invalid_argument(unit + ": invalid import " + name);
        auto relative = name;
        std::replace(relative.begin(), relative.end(), '.', '/');
        // Search relative to the importing file first, then the common package root.
        for (const auto& base : {(root / unit).parent_path(), root}) {
            auto file = base / (relative + ".e");
            if (fs::is_regular_file(file)) return sources(root, fs::canonical(file));
            auto package = base / relative;
            if (fs::is_directory(package)) return sources(root, fs::canonical(package));
        }
        throw std::invalid_argument(unit + ": package or file not found: " + name);
    };
    auto entries = sources(root, path);
    IRTranslate pass;
    if (fs::is_regular_file(path)) {
        const auto& unit = entries.front();
        auto node = load(unit);
        auto program = AST::Program(node);
        for (auto stmt : program.statements()) {
            if (stmt.is<AST::FunctionDecl>() || stmt.is<AST::ImportDecl>() || stmt.is<AST::StructDecl>() || stmt.is<AST::EnumDecl>())
                return pass.translateUnits(context, entries, [&](const std::string& name) {
                    return name == unit ? node : load(name);
                }, resolve);
        }
        return {{unit, &pass.translateMain(context, program)}};
    }
    return pass.translateUnits(context, entries, load, resolve);
}
}

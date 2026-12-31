#include "SourcePackages.h"
#include <algorithm>
#include <fstream>
#include <iterator>
#include <regex>

namespace Elite::Translater {
namespace fs = std::filesystem;

static AST::NodeRef readPackage(const fs::path& directory, const Sdf::Grammar::Parser& parser) {
    std::vector<fs::path> files;
    for (const auto& entry : fs::directory_iterator(directory)) {
        if (entry.path().extension() == ".e" && !entry.is_symlink() && entry.is_regular_file())
            files.push_back(entry.path());
    }
    if (files.empty()) throw std::invalid_argument("No .e files in " + directory.string());
    std::sort(files.begin(), files.end());

    std::vector<AST::Decl> declarations;
    for (const auto& file : files) {
        std::ifstream input(file, std::ios::binary);
        if (!input) throw std::runtime_error("Cannot open " + file.string());
        std::string text(std::istreambuf_iterator<char>(input), {});
        try {
            AST::Program program(parser.parse(text));
            for (auto stmt : program.statements())
                declarations.emplace_back(stmt.node());
        } catch (const std::exception& e) {
            throw std::invalid_argument(file.string() + ": " + e.what());
        }
    }
    return AST::Module(parser.astRegistry(), declarations).node();
}

IRTranslate::Loader sourcePackages(fs::path root, Sdf::Grammar::Parser parser) {
    return [root = fs::canonical(root), parser = std::move(parser)](const std::string& name) {
        static const std::regex path(R"([a-zA-Z_][a-zA-Z_0-9]*(\.[a-zA-Z_][a-zA-Z_0-9]*)*)");
        if (!std::regex_match(name, path))
            throw std::invalid_argument("Invalid package name: " + name);
        auto relative = name;
        std::replace(relative.begin(), relative.end(), '.', '/');
        auto directory = fs::weakly_canonical(root / relative);
        auto local = directory.lexically_relative(root);
        if (local.empty() || *local.begin() == ".." || !fs::is_directory(directory))
            throw std::invalid_argument("Package not found: " + name + " (" + directory.string() + ")");
        return readPackage(directory, parser);
    };
}

IRTranslate::Modules compileDirectory(IR::IRContext& context, const fs::path& entry,
                                      const Sdf::Grammar::Parser& parser) {
    auto directory = fs::canonical(entry);
    if (!fs::is_directory(directory))
        throw std::invalid_argument("Expected a package directory: " + entry.string());
    auto name = directory.filename().string();
    auto load = sourcePackages(directory.parent_path(), parser);
    return IRTranslate().translatePackage(context, name, [&](const std::string& package) {
        return package == name ? readPackage(directory, parser) : load(package);
    });
}
}

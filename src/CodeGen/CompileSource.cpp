#include "Entry.h"
#include "Elite/CodeGen/CodeGen.h"
#include "Parser/EliteGrammar.h"
#include "stdlib_api.h"
#include <memory>

using namespace Elite;
namespace fs = std::filesystem;

namespace {
// A sink never unwinds through an Elite callback.
int32_t appendText(void* data, const char* chunk) noexcept {
    try {
        static_cast<std::string*>(data)->append(chunk);
        return 0;
    } catch (...) { return 1; }
}

int32_t appendPath(void* data, const char* file) noexcept {
    try {
        static_cast<std::vector<fs::path>*>(data)->emplace_back(file);
        return 0;
    } catch (...) { return 1; }
}
}

EliteString elite_compile_project_impl(const char* path, const char* root, EliteRead read,
                                  EliteFiles files, EliteLocate locate,
                                  void* graph, EliteVisit visit, decltype(&elite_string_slice) copy,
                                  decltype(&elite_string_free) drop) noexcept {
    try {
        if (!path || !root || !read || !files || !locate || !graph || !visit)
            throw std::invalid_argument("Missing source loader");
        Translater::SourceLoader loader;
        loader.root = root;
        loader.visit = [&](const std::string& name, bool finished) {
            return visit(graph, name.c_str(), finished);
        };
        loader.read = [&](const fs::path& file) {
            std::string text;
            if (read(file.string().c_str(), &text, appendText))
                throw std::runtime_error("Cannot read " + file.string());
            return text;
        };
        loader.files = [&](const fs::path& dir, const char* suffix) {
            std::vector<fs::path> paths;
            if (files(dir.string().c_str(), suffix, &paths, appendPath))
                throw std::runtime_error("Cannot enumerate " + dir.string());
            return paths;
        };
        loader.locate = [&](const fs::path& local, const fs::path& parent, const std::string& name) {
            std::unique_ptr<const char, decltype(drop)> path(locate(root, local.string().c_str(), parent.string().c_str(), name.c_str()), drop);
            return std::string(path.get());
        };
        const fs::path entry(path);
        IR::IRContext context;
        auto parser = Sdf::eliteParser();
        auto modules = Translater::compileSource(context, entry, parser, nullptr, &loader);
        auto [main, dependencies] = CodeGen::selectProgram(entry, modules, true, true, loader.root);
        auto ir = CodeGen::emitIR(*main, dependencies);
        if (ir.size() > INT32_MAX) throw std::length_error("LLVM IR exceeds Elite String limit");
        return copy(ir.data(), static_cast<int32_t>(ir.size()));
    } catch (const std::exception& error) {
        std::fprintf(stderr, "%s: %s\n", path ? path : "", error.what());
    } catch (...) {
        std::fputs("Source compilation failed\n", stderr);
    }
    return {};
}

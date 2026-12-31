#pragma once
#include <filesystem>
#include <string_view>
#include <vector>

namespace Elite::Imports {
namespace fs = std::filesystem;

inline bool marked(const fs::path& directory) {
    return fs::is_regular_file(directory / ".elite-root");
}

// Source and syntax imports share the same project boundary. The caller
// supplies the entry package's parent or the importing grammar's parent.
inline std::vector<fs::path> searchPaths(const fs::path& root, const fs::path& local,
                                         const fs::path& parent, std::string_view name) {
    std::vector<fs::path> bases{local};
    if (parent != local && parent != root) bases.push_back(parent);
    if (root != local) bases.push_back(root);
    // std is embedded from modules/ and templates/, not a flat source package.
    if (name != "std" && !name.starts_with("std.") && !name.starts_with("library.") && marked(root))
        bases.push_back(root / "library");
    return bases;
}
}

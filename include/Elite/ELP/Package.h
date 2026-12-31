#pragma once
#include <cstdint>
#include <filesystem>
#include <map>
#include <memory>
#include <string>
#include <vector>
#include <string_view>

namespace Elite::AST { class Node; class Registry; }

namespace Elite::ELP {
// Keys are logical names, never filesystem paths. Opening an archive does not
// evaluate code or register extensions. Optional records survive round trips.
struct Record {
    std::uint32_t version;
    bool required;
    std::string bytes;
};

class Package {
public:
    static constexpr std::uint32_t formatVersion = 2;
    std::uint32_t version() const { return inputVersion; }
    static Package open(const std::filesystem::path&);
    void save(const std::filesystem::path&) const;

    using Directory = std::map<std::string, Record>;
    const Directory& records() const { return directory; }
    const Record* find(const std::string& key) const;
    void add(std::string key, Record record);
    std::vector<std::string> units() const;
    std::vector<std::string> dependencies() const;
    std::vector<std::string> grammars() const;
    void addIR(const std::string& name, std::string bytes);
    std::string_view ir(const std::string& name) const;
    void addUnit(const std::string& name, const AST::Node& tree);
    std::shared_ptr<const AST::Node> unit(const std::string& name, const AST::Registry&) const;
    // Reject required records unsupported by the standard Elite importer.
    void checkCompatibility() const;
private:
    std::vector<std::string> names(std::string_view prefix) const;
    std::uint32_t inputVersion = formatVersion;
    Directory directory;
};
}

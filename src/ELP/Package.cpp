#include "Elite/ELP/Package.h"
#include "AST/Registry.h"
#include <bit>
#include <algorithm>
#include <fstream>
#include <random>
#include <stdexcept>

namespace Elite::ELP {
namespace fs = std::filesystem;
namespace {
constexpr size_t maxBytes = 128 * 1024 * 1024;
constexpr size_t maxRecords = 65536;
constexpr size_t maxDepth = 256;
constexpr size_t maxValues = 1000000;

[[noreturn]] void invalid(const std::string& reason) {
    throw std::invalid_argument("ELP: " + reason);
}

struct Writer {
    std::string data;
    size_t remaining = maxValues;
    void number(uint64_t n, unsigned width = 4) {
        for (unsigned i = 0; i < width; ++i) {
            data.push_back(static_cast<char>(n & 255));
            n >>= 8;
        }
    }
    void string(std::string_view value) {
        if (value.size() > maxBytes || data.size() + value.size() + 4 > maxBytes)
            invalid("size limit exceeded");
        number(value.size());
        data.append(value);
    }
    void node(const AST::Node& tree, size_t depth = 0) {
        if (depth > maxDepth) invalid("tree too deep");
        string(tree.schema().kind);
        number(tree.source.begin, 8);
        number(tree.source.end, 8);
        number(tree.source.line);
        number(tree.source.column);
        number(tree.schema().fields.size());
        for (const auto& field : tree.schema().fields) {
            string(field.name);
            number(static_cast<unsigned>(field.type));
            const auto& values = tree.get(field.name);
            if (values.size() > remaining) invalid("tree too large");
            remaining -= values.size();
            number(values.size());
            for (const auto& value : values) {
                switch (field.type) {
                case AST::Type::Text: string(value.asText()); break;
                case AST::Type::Integer: number(std::bit_cast<uint64_t>(value.asInteger()), 8); break;
                case AST::Type::Child: node(*value.asChild(), depth + 1); break;
                case AST::Type::Reference:
                    string(value.asReference().domain);
                    number(value.asReference().id, 8);
                    break;
                }
            }
        }
    }
};

struct Reader {
    std::string_view data;
    size_t remaining = maxValues;
    uint64_t number(unsigned width = 4) {
        if (data.size() < width) invalid("truncated integer");
        uint64_t value = 0;
        for (unsigned i = 0; i < width; ++i)
            value |= uint64_t(static_cast<unsigned char>(data[i])) << (8 * i);
        data.remove_prefix(width);
        return value;
    }
    std::string string() {
        auto n = number();
        if (n > data.size()) invalid("truncated string");
        auto value = data.substr(0, n);
        data.remove_prefix(n);
        return std::string(value);
    }
    AST::NodeRef node(const AST::Registry& registry, size_t depth = 0) {
        if (depth > maxDepth) invalid("tree too deep");
        const auto& schema = registry.lookup(string());
        AST::SourceRange range;
        range.begin = number(8);
        range.end = number(8);
        range.line = number();
        range.column = number();
        auto fieldCount = number();
        // Early v1 ASTs predate parameter modifiers and fixed-width enums.
        bool oldParameter = schema.kind == "Elite.Parameter" && fieldCount == 3;
        bool oldEnum = schema.kind == "Elite.EnumDecl" && fieldCount == 2;
        if (range.end < range.begin || fieldCount + oldParameter + oldEnum != schema.fields.size())
            invalid("invalid node " + schema.kind);
        AST::Fields fields;
        for (const auto& field : schema.fields) {
            if ((oldParameter && field.name == "modifiers") || (oldEnum && field.name == "underlying")) {
                fields.emplace_back();
                continue;
            }
            if (string() != field.name || number() != static_cast<unsigned>(field.type))
                invalid("incompatible field " + schema.kind + "." + field.name);
            auto count = number();
            if (count > remaining || count > data.size() / 4) invalid("invalid value count");
            remaining -= count;
            auto& slot = fields.emplace_back();
            while (count--) {
                switch (field.type) {
                case AST::Type::Text: slot.emplace_back(string()); break;
                case AST::Type::Integer: slot.emplace_back(std::bit_cast<int64_t>(number(8))); break;
                case AST::Type::Child: {
                    auto child = node(registry, depth + 1);
                    if (oldEnum && field.name == "variants")
                        child = registry.make("Elite.EnumCase", {{AST::Value(child)}, {}}, child->source);
                    slot.emplace_back(std::move(child));
                    break;
                }
                case AST::Type::Reference: slot.emplace_back(AST::Reference{string(), number(8)}); break;
                }
            }
        }
        return registry.make(schema.kind, std::move(fields), range);
    }
    void finish() const { if (!data.empty()) invalid("unexpected trailing bytes"); }
};

bool unitName(const std::string& name) {
    return name.size() > 2 && name.ends_with(".e") && name.find_first_of("/\\") == std::string::npos;
}
}

void Package::add(std::string key, Record record) {
    if (key.empty() || key.find('\0') != std::string::npos || key.size() > 1024 ||
        directory.size() >= maxRecords || !directory.emplace(key, std::move(record)).second)
        invalid("invalid or duplicate record: " + key);
}

const Record* Package::find(const std::string& key) const {
    auto it = directory.find(key);
    return it == directory.end() ? nullptr : &it->second;
}

std::vector<std::string> Package::names(std::string_view prefix) const {
    std::vector<std::string> result;
    for (const auto& item : directory)
        if (item.first.starts_with(prefix)) result.push_back(item.first.substr(prefix.size()));
    return result;
}

std::vector<std::string> Package::units() const {
    auto result = names("ir/");
    for (auto& name : names("ast/"))
        if (!find("ir/" + name)) result.push_back(name);
    std::sort(result.begin(), result.end());
    return result;
}

void Package::addIR(const std::string& name, std::string bytes) {
    if (!unitName(name) || bytes.empty()) invalid("invalid IR unit");
    add("ir/" + name, {1, true, std::move(bytes)});
}

std::string_view Package::ir(const std::string& name) const {
    auto record = find("ir/" + name);
    if (!record) return {};
    if (record->version != 1 || record->bytes.empty()) invalid("invalid IR unit " + name);
    return record->bytes;
}
std::vector<std::string> Package::dependencies() const { return names("import/"); }
std::vector<std::string> Package::grammars() const { return names("grammar/"); }

void Package::addUnit(const std::string& name, const AST::Node& tree) {
    if (!unitName(name)) invalid("invalid unit name");
    Writer writer;
    writer.node(tree);
    add("ast/" + name, {1, true, std::move(writer.data)});
}

AST::NodeRef Package::unit(const std::string& name, const AST::Registry& registry) const {
    auto record = find("ast/" + name);
    if (!record || record->version != 1) invalid("missing or incompatible unit " + name);
    Reader reader{record->bytes};
    auto tree = reader.node(registry);
    reader.finish();
    return tree;
}

void Package::checkCompatibility() const {
    for (const auto& [key, record] : directory) {
        if (key.starts_with("ir/")) {
            if (!unitName(key.substr(3))) invalid("invalid IR unit name");
            ir(key.substr(3));
            continue;
        }
        if (key.starts_with("grammar/") && !unitName(key.substr(8))) invalid("invalid syntax unit name");
        if (key.starts_with("ast/") && !unitName(key.substr(4))) invalid("invalid unit name");
        if (key.starts_with("ast/") || key.starts_with("grammar/") || key.starts_with("import/") ||
            key == "semantic/ownership") {
            if (record.version == 1) continue;
        } else if (!record.required) continue;
        invalid("unsupported record " + key + " version " + std::to_string(record.version));
    }
}

Package Package::open(const fs::path& path) {
    auto size = fs::file_size(path);
    if (size > maxBytes) invalid("package too large");
    std::ifstream input(path, std::ios::binary);
    std::string bytes(size, '\0');
    if (!input.read(bytes.data(), size) || !bytes.starts_with("ELP\x1a")) invalid("invalid header");
    Reader reader{std::string_view(bytes).substr(4)};
    auto version = reader.number();
    if (version != 1 && version != formatVersion) invalid("unsupported format version");
    auto count = reader.number();
    if (count > maxRecords) invalid("too many records");
    Package result;
    result.inputVersion = version;
    while (count--) {
        auto key = reader.string();
        auto version = static_cast<uint32_t>(reader.number());
        auto flags = reader.number();
        if (flags > 1) invalid("unknown record flags");
        result.add(std::move(key), {version, flags != 0, reader.string()});
    }
    reader.finish();
    return result;
}

void Package::save(const fs::path& path) const {
    Writer writer{"ELP\x1a"};
    writer.number(formatVersion);
    writer.number(directory.size());
    for (const auto& [key, record] : directory) {
        writer.string(key);
        writer.number(record.version);
        writer.number(record.required);
        writer.string(record.bytes);
    }
    auto staging = path.parent_path() / (".elp-" + std::to_string(std::random_device{}()));
    if (!fs::create_directory(staging)) invalid("cannot stage package");
    try {
        std::ofstream out;
        out.exceptions(std::ios::failbit | std::ios::badbit);
        out.open(staging / "package", std::ios::binary);
        out.write(writer.data.data(), writer.data.size());
        out.close();
        fs::rename(staging / "package", path);
    } catch (...) {
        std::error_code ignored;
        fs::remove_all(staging, ignored);
        throw;
    }
    fs::remove(staging);
}
}

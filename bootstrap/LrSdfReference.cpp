#include "SdfModule.h"
#include "Table.h"
#include "EliteGrammar.h"
#include "Imploder.h"
#include "AST/Print.h"
#include <fstream>
#include <iostream>
#include <sstream>

namespace Elite::Sdf {
struct SdfReference {
    static void states(const Grammar::Parser& parser) {
        const auto& rows = parser.table->states;
        std::cout << "states " << rows.size() << '\n';
        for (size_t i = 0; i < rows.size(); ++i) {
            const auto& row = rows[i];
            std::cout << i;
            if (row.accept) std::cout << " accept";
            for (auto [c, to] : row.shifts) std::cout << " s" << unsigned(c) << ':' << to;
            for (auto [p, to] : row.gotos) std::cout << " g" << p << ':' << to;
            for (auto p : row.reductions) std::cout << " r" << p;
            std::cout << '\n';
        }
    }

    static int parse(const Grammar::Parser& parser, const char* path, size_t budget, bool tree, bool ast,
                     const SyntaxScopes& scopes) {
        std::ifstream file(path, std::ios::binary);
        if (!file) return 2;
        std::string input{std::istreambuf_iterator<char>(file), {}};
        auto result = scopes.empty() ? parser.recover(input, budget) : Result(parser.run(input, 0, &scopes));
        if (result.recovered()) {
            std::cout << "recovered " << result.offset() << '\n';
            for (const auto& repair : result.repairs())
                std::cout << repair.begin << '-' << repair.end << ' ' << repair.expected << '\n';
            return 0;
        }
        auto ambiguity = result.ambiguity();
        if (result.accepted() && ambiguity.empty()) {
            if (ast) {
                std::cout << AST::print(*parser.imploder->implode(result, input)) << '\n';
                return 0;
            }
            std::cout << (tree ? result.tree(input) : "accepted") << '\n';
            return 0;
        }
        size_t offset = result.offset();
        if (!ambiguity.empty()) {
            constexpr std::string_view prefix = "ambiguous at byte ";
            offset = ambiguity.starts_with(prefix) ? std::stoul(ambiguity.substr(prefix.size())) : 0;
        }
        size_t line = 1, column = 1;
        for (size_t i = 0; i < offset; ++i) {
            if (input[i] == '\n') { ++line; column = 1; }
            else ++column;
        }
        std::cerr << path << ':' << line << ':' << column
                  << (ambiguity.empty() ? ": unexpected input\n" : ": ambiguous input\n");
        return 1;
    }

    static void rules(const std::vector<Rule>& entries, const char* tag) {
        for (const auto& rule : entries) {
            std::cout << tag << ' ' << rule.origin.module << '@' << rule.origin.begin.offset << '-'
                      << rule.origin.end.offset << ' ' << rule.sort << ' ' << rule.constructor << ' ' << rule.group << ' ' << rule.assoc;
            if (rule.lexical) std::cout << " lex";
            if (rule.bracket) std::cout << " bracket";
            if (!rule.expected.empty()) std::cout << " expected=" << rule.expected;
            std::cout << " =";
            for (const auto& sym : rule.rhs) {
                if (!sym.sort.empty()) {
                    std::cout << ' ' << sym.sort;
                    continue;
                }
                std::cout << " [";
                for (unsigned i = 0; i < 256; ++i)
                    if (sym.chars[i]) std::cout << i << ',';
                std::cout << ']';
                if (sym.insertable) std::cout << '!';
            }
            std::cout << '\n';
        }
    }

    static void dump(const Grammar::Parser& parser) {
        const auto& t = *parser.table;
        std::cout << "rules " << t.rules.size() << '\n';
        rules(t.rules, "rule");
        rules(t.repairs, "repair");
        std::set<std::string> keys;
        for (const auto& [sort, rejected] : t.rejected) {
            for (const auto& word : rejected) {
                auto key = sort;
                for (unsigned char c : word) key += " " + std::to_string(c);
                keys.insert(key);
            }
        }
        for (const auto& key : keys) std::cout << "reject " << key << '\n';
        keys.clear();
        for (const auto& [sort, bytes] : t.forbiddenFollow)
            for (unsigned i = 0; i < 256; ++i)
                if (bytes[i]) keys.insert(sort + " " + std::to_string(i));
        for (const auto& key : keys) std::cout << "forbid " << key << '\n';
        for (const auto& [a, b] : t.tighter) std::cout << "priority " << a << ' ' << b << '\n';
    }
};
} // namespace Elite::Sdf

int main(int argc, char** argv) {
    std::string_view cmd = argc > 1 ? argv[1] : "";
    if (argc >= 3 && (cmd == "--link-syntax" || cmd == "--syntax-imports" || cmd == "--lr" || cmd == "--parse")) {
        if (cmd == "--parse" && argc < 4) return 2;
        try {
            Elite::Sdf::Grammar grammar;
            auto root = grammar.loadFile(argv[2]);
            if (std::string_view(argv[1]) == "--syntax-imports") {
                for (auto& name : grammar.extensionImports(root)) std::cout << name << '\n';
                return 0;
            }
            std::string start;
            size_t budget = 0;
            bool tree = false, ast = false;
            Elite::Sdf::SyntaxScopes scopes;
            for (int i = cmd == "--parse" ? 4 : 3; i < argc; ++i) {
                if (std::string_view(argv[i]) == "--start" && i + 1 < argc) start = argv[++i];
                else if (std::string_view(argv[i]) == "--recover" && i + 1 < argc) budget = std::stoul(argv[++i]);
                else if (std::string_view(argv[i]) == "--ast") ast = true;
                else if (std::string_view(argv[i]) == "--tree") tree = true;
                else if (std::string_view(argv[i]) == "--scope" && i + 3 < argc) {
                    scopes[argv[i + 1]].emplace_back(std::stoul(argv[i + 2]), std::stoul(argv[i + 3]));
                    i += 3;
                } else grammar.loadFile(argv[i]);
            }
            Elite::Sdf::AstBindings bindings;
            if (ast && root == "Elite") {
                Elite::Sdf::Grammar builtin;
                Elite::Sdf::loadElite(builtin, bindings);
            }
            auto parser = grammar.compile(root, start, std::move(bindings));
            if (cmd == "--parse") return Elite::Sdf::SdfReference::parse(parser, argv[3], budget, tree, ast, scopes);
            if (cmd == "--lr") Elite::Sdf::SdfReference::states(parser);
            else Elite::Sdf::SdfReference::dump(parser);
            return 0;
        } catch (const std::exception& error) {
            std::cerr << error.what() << '\n';
            return 1;
        }
    }
    if (argc != 2 && argc != 3) return 2;
    std::ifstream file(argv[1], std::ios::binary);
    std::ostringstream contents;
    contents << file.rdbuf();
    if (!file || file.bad()) return 2;
    try {
        auto m = Elite::Sdf::readModule({argv[1], contents.str()});
        if (argc == 3) {
            Elite::Sdf::Grammar grammar;
            grammar.compile(grammar.loadFile(argv[1]));
        }
        std::cout << "module " << m.header.module << '\n';
        for (auto& [name, at] : m.imports) std::cout << "import " << name << '\n';
        for (auto& name : m.starts) std::cout << "start " << name << '\n';
        for (auto& name : m.sorts) std::cout << "sort " << name << '\n';
        for (auto& line : m.lines) {
            std::cout << line.at.begin.offset << '-' << line.at.end.offset << ' ' << line.section;
            for (auto& word : line.words) std::cout << ' ' << word.size() << ':' << word;
            std::cout << '\n';
        }
    } catch (const std::invalid_argument& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}

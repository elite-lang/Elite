#include "EliteGrammar.h"
#include "AST/Print.h"
#include "SdfModule.h"
#include "Parser/EliteGrammar.h"
#include "AST/Print.h"
#include <fstream>
#include <iostream>
#include <sstream>

int main(int argc, char** argv) {
    if (argc == 3 && std::string_view(argv[1]) == "--ast") {
        std::ifstream input(argv[2], std::ios::binary);
        if (!input) return 2;
        std::string text(std::istreambuf_iterator<char>(input), {});
        auto ast = Elite::Sdf::eliteParser().parse(text);
        std::cout << Elite::AST::print(*ast) << "\n";
        return 0;
    }
    // Supply the dependency files explicitly so the oracle does not
    // reproduce the bootstrap driver's module search algorithm.
    if (argc >= 4 && (std::string_view(argv[1]) == "--tree" || std::string_view(argv[1]) == "--recover")) {
        try {
            Elite::Sdf::Grammar grammar;
            auto root = grammar.loadFile(argv[2]);
            for (int i = 4; i < argc; ++i) grammar.loadFile(argv[i]);
            std::ifstream input(argv[3], std::ios::binary);
            if (!input) return 2;
            std::string text(std::istreambuf_iterator<char>(input), {});
            auto parser = grammar.compile(root);
            if (std::string_view(argv[1]) == "--recover") {
                auto result = parser.recover(text);
                if (result.accepted()) std::cout << "accepted\n";
                for (const auto& repair : result.repairs())
                    std::cout << repair.begin << '-' << repair.end << ' ' << repair.expected << '\n';
                return result.roots().empty() ? 1 : 0;
            }
            auto result = parser.parseForest(text);
            if (!result.accepted()) {
                std::cerr << "unexpected " << result.offset() << '\n';
                return 1;
            }
            if (result.ambiguous()) {
                std::cerr << "ambiguous input\n";
                return 1;
            }
            std::cout << result.tree(text) << '\n';
            return 0;
        } catch (const std::invalid_argument& error) {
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
        if (argc == 3 && std::string_view(argv[2]) == "--ast") {
            auto parser = Elite::Sdf::eliteParser();
            std::cout << Elite::AST::print(*parser.parse(contents.str())) << '\n';
            return 0;
        }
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

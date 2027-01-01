#include "SdfModule.h"
#include "Parser/EliteGrammar.h"
#include "AST/Print.h"
#include <fstream>
#include <iostream>
#include <sstream>

int main(int argc, char** argv) {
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

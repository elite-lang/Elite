#include "Parser/EliteGrammar.h"
#include "Translater/SourcePackages.h"
#include <iostream>

int main(int argc, char* argv[])
{
    if (argc != 2) {
        std::cerr << "Usage: Elite_exe <package-directory>\n";
        return 2;
    }
    try {
        Elite::IR::IRContext context;
        auto modules = Elite::Translater::compileDirectory(context, argv[1], Elite::Sdf::eliteParser());
        for (const auto& [name, module] : modules)
            std::cout << name << ": " << module->members.size() << " IR declarations\n";
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}

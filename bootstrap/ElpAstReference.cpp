// Test oracle for the bootstrap reader and writer, including legacy layouts.
#include "AST/EliteNodes.h"
#include "AST/Print.h"
#include "Elite/ELP/Package.h"
#include <iostream>

int main(int argc, char** argv) {
    if (argc != 4) return 2;
    try {
        Elite::AST::Registry registry;
        Elite::AST::registerEliteNodes(registry);
        auto source = Elite::ELP::Package::open(argv[1]);
        auto tree = source.unit(argv[2], registry);
        std::cout << Elite::AST::print(*tree) << '\n';
        Elite::ELP::Package result;
        result.addUnit(argv[2], *tree);
        result.save(argv[3]);
        return 0;
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}

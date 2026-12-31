#include "Elite/JIT/JIT.h"
#include <fstream>
#include <iostream>
#include <iterator>
#include <string>

int main(int argc, char** argv) {
    if (argc < 2 || argc > 3) {
        std::cerr << "Usage: elite-jit file.ll [entry]\n";
        return 1;
    }
    try {
        std::ifstream file(argv[1], std::ios::binary);
        if (!file) throw std::runtime_error(std::string("Cannot open ") + argv[1]);
        std::string ir(std::istreambuf_iterator<char>(file), {});
        Elite::JIT::Engine engine(ir);
        return engine.run(argc == 3 ? argv[2] : "main");
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}

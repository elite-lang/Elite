#include "EliteGrammar.h"
#include "Elite/ELP/Package.h"
#include <fstream>
#include <iostream>
#include <iterator>

// Use the normal parser and ELP codec. The build tool never executes a rule.
int main(int argc, char** argv) try {
    if (argc < 4 || argc % 2 != 0) return 1;
    auto parser = Elite::Sdf::eliteParser();
    std::ofstream out;
    out.exceptions(std::ios::badbit | std::ios::failbit);
    out.open(argv[1]);
    for (int i = 2; i < argc; i += 2) {
        std::ifstream file(argv[i + 1], std::ios::binary);
        if (!file) throw std::runtime_error(argv[i + 1]);
        std::string source(std::istreambuf_iterator<char>(file), {});
        Elite::ELP::Package package;
        package.addUnit("rules.e", *parser.parse(source));
        out << "inline constexpr unsigned char " << argv[i] << "[] = {";
        size_t count = 0;
        for (unsigned char byte : package.find("ast/rules.e")->bytes) {
            if (count++ % 32 == 0) out << '\n';
            out << unsigned(byte) << ',';
        }
        out << "\n};\n";
    }
    out.close();
} catch (const std::exception& e) {
    std::cerr << "Cannot embed syntax: " << e.what() << '\n';
    return 1;
}

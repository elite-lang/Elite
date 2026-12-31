#include "AST/Print.h"
#include "FixtureGrammar.h"
#include "IR/Linear.h"
#include <fstream>
#include <iostream>
#include <set>
#include <sstream>

namespace {
struct Input {
    std::string source;
    bool power;
};
struct Output {
    std::string kind, input, expected;
    size_t line;
};
struct Case {
    std::string name;
    std::map<std::string, Input> inputs;
    std::vector<std::string> order;
    std::vector<Output> outputs;
};

std::vector<Case> readCases(std::istream& file)
{
    std::vector<Case> cases;
    std::set<std::string> names;
    Case* current = nullptr;
    std::string* body = nullptr;
    std::string line, last;
    size_t number = 0;
    auto require = [&](bool ok, std::string message) {
        if (!ok)
            throw std::runtime_error("line " + std::to_string(number) + ": " + message);
    };
    while (std::getline(file, line)) {
        ++number;
        if (line.ends_with('\r'))
            line.pop_back();
        if (line == "#case end") {
            require(current && !current->inputs.empty(), "case needs input");
            for (const auto& [id, input] : current->inputs) {
                std::set<std::string> kinds;
                for (const auto& output : current->outputs)
                    if (output.input == id)
                        require(kinds.insert(output.kind).second, "duplicate output for " + id);
                require(!kinds.empty(), "missing output for " + id);
                require(!kinds.contains("error") || kinds.size() == 1, "error conflicts with successful output");
            }
            current = nullptr;
            body = nullptr;
            last.clear();
        } else if (line.starts_with("#case ")) {
            require(!current, "missing #case end");
            auto name = line.substr(6);
            require(!name.empty() && names.insert(name).second, "empty or duplicate case name");
            current = &cases.emplace_back();
            current->name = name;
        } else if (line.starts_with("<<<") || line.starts_with(">>>")) {
            require(current != nullptr, "expected #case name");
            std::istringstream header(line.substr(3));
            std::string id, extra;
            if (line.starts_with("<<<")) {
                std::string grammar;
                header >> id >> grammar;
                if (id.empty())
                    id = std::to_string(current->inputs.size() + 1);
                require(grammar.empty() || grammar == "Elite" || grammar == "Power", "unknown grammar");
                auto [it, added] = current->inputs.emplace(id, Input{{}, grammar == "Power"});
                require(added, "duplicate input " + id);
                current->order.push_back(id);
                last = id;
                body = &it->second.source;
            } else {
                std::string kind;
                header >> kind >> id;
                if (kind == "AST") kind = "ast";
                if (kind == "IR") kind = "ir";
                if (id.empty())
                    id = last;
                require(current->inputs.contains(id), "unknown input " + id);
                require(kind == "ast" || kind == "ir" || kind == "error", "expected ast, ir or error");
                current->outputs.push_back({kind, id, {}, number + 1});
                body = &current->outputs.back().expected;
            }
            require(!(header >> extra), "unexpected marker arguments");
        } else {
            require(body != nullptr, "expected case or section marker");
            *body += line + "\n";
        }
    }
    require(!file.bad(), "read failure");
    require(!current && !cases.empty(), "expected #case end");
    return cases;
}

bool check(const Case& test, bool dump)
{
    bool passed = true;
    static const auto base = fixtures::compile();
    static const auto power = fixtures::compile(true);
    for (const auto& id : test.order) {
        const auto& input = test.inputs.at(id);
        const auto& parser = input.power ? power : base;
        if (dump)
            std::cout << "<<< " << id << (input.power ? " Power" : "") << "\n" << input.source;
        Elite::AST::NodeRef ast;
        std::string error;
        try {
            ast = parser.parse(input.source);
        } catch (const Elite::Sdf::ParseError& e) {
            error = std::string(e.what()) + "\n";
        }
        for (const auto& output : test.outputs) {
            if (output.input != id)
                continue;
            std::string actual;
            if (!ast)
                actual = error;
            else if (output.kind == "ir")
                actual = Elite::IR::print(Elite::IR::lower(ast));
            else
                actual = Elite::AST::print(*ast) + "\n";
            if (dump)
                std::cout << ">>> " << output.kind << " " << id << "\n" << actual;
            if ((output.kind == "error") != !ast || actual != output.expected) {
                passed = false;
                std::cerr << test.name << " / " << id << " / " << output.kind
                          << " (line " << output.line << ")\nexpected:\n" << output.expected
                          << "actual:\n" << actual;
            }
        }
    }
    return passed;
}
}

int main(int argc, char** argv)
{
    if (argc < 2 || argc > 3 || (argc == 3 && std::string_view(argv[2]) != "--dump")) {
        std::cerr << "usage: golden_test FILE [--dump]\n";
        return 2;
    }
    try {
        std::ifstream file(argv[1]);
        if (!file)
            throw std::runtime_error("cannot open golden file");
        bool passed = true;
        for (const auto& test : readCases(file)) {
            if (argc == 3)
                std::cout << "#case " << test.name << '\n';
            passed &= check(test, argc == 3);
            if (argc == 3)
                std::cout << "#case end\n";
        }
        return passed ? 0 : 1;
    } catch (const std::exception& e) {
        std::cerr << argv[1] << ": " << e.what() << '\n';
        return 2;
    }
}

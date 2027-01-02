#include "IR/Schema.h"
#include "Translater/IRTranslate.h"
#include "AST/Print.h"
#include "FixtureGrammar.h"
#include "IR/Linear.h"
#include <filesystem>
#include <fstream>
#include <iostream>
#include <optional>
#include <set>
#include <sstream>

#ifdef GOLDEN_COMMANDS
#include "GoldenCommand.h"
#include <llvm/Support/JSON.h>
#endif

namespace {
struct Input {
    std::string source;
    bool power;
};
struct Output {
    std::string kind, input, expected;
    size_t line;
    std::string command;
};
struct Case {
    std::string name;
    std::map<std::string, Input> inputs;
    std::vector<std::string> order;
    std::vector<Output> outputs;
};

std::vector<Case> readCases(std::istream& file, bool bootstrap)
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
                bool hasOutput = false;
                for (const auto& output : current->outputs) {
                    if (output.input != id) continue;
                    hasOutput = true;
                    if (output.kind != "command")
                        require(kinds.insert(output.kind).second, "duplicate output for " + id);
                }
                require(hasOutput, "missing output for " + id);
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
                header >> kind;
                std::string command;
                if (kind.starts_with("--") || kind == "elite-jit") {
                    header >> std::ws;
                    if (header.peek() == '@') {
                        header >> id;
                        id.erase(0, 1);
                        require(!id.empty(), "empty command input id");
                    }
                    std::getline(header >> std::ws, command);
                    command = kind + (command.empty() ? "" : " " + command);
                    kind = "command";
                } else {
                    header >> id;
                }
                if (kind == "AST") kind = "ast";
                if (kind == "IR") kind = "ir";
                if (id.empty())
                    id = last;
                require(current->inputs.contains(id), "unknown input " + id);
                require(bootstrap ? kind == "bootstrap" :
                        kind == "ast" || kind == "ir" || kind == "typed-ir" || kind == "error" || kind == "command",
                        bootstrap ? "expected bootstrap" : "expected ast, ir, typed-ir, error or command");
                current->outputs.push_back({kind, id, {}, number + 1, command});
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

void writeFile(const std::string& path, const std::string& text)
{
    std::ofstream file(path, std::ios::binary);
    file.exceptions(std::ios::failbit | std::ios::badbit);
    file << text;
    file.close();
}

void exportBootstrap(const Case& test, const std::filesystem::path& directory)
{
    constexpr auto allowed = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-";
    if (test.name.find_first_not_of(allowed) != std::string::npos)
        throw std::runtime_error(test.name + ": expected a simple case name");
    for (const auto& output : test.outputs) {
        const auto& input = test.inputs.at(output.input);
        if (input.power || output.input.find_first_not_of(allowed) != std::string::npos)
            throw std::runtime_error(test.name + ": expected a simple Elite input ID");
        auto prefix = directory / std::to_string(output.line);
        writeFile(prefix.string() + ".e", input.source);
        writeFile(prefix.string() + ".expected", output.expected);
        std::cout << output.line << ' ' << test.name << ' ' << output.input << '\n';
    }
}

// Export only AST cases, preserving the same input bytes and grammar
// selection as the C++ golden runner. Never execute command fixtures here.
void exportAsts(const Case& test, const std::filesystem::path& directory)
{
    static const auto base = fixtures::compile();
    static const auto power = fixtures::compile(true);
    for (const auto& output : test.outputs) {
        if (output.kind != "ast") continue;
        const auto& input = test.inputs.at(output.input);
        auto ast = (input.power ? power : base).parse(input.source);
        auto actual = Elite::AST::print(*ast) + "\n";
        if (actual != output.expected)
            throw std::runtime_error(test.name + ": C++ AST differs from golden");
        auto prefix = directory / (std::to_string(output.line) + (input.power ? ".Power" : ".Elite"));
        writeFile(prefix.string() + ".e", input.source);
        writeFile(prefix.string() + ".ast", actual);
    }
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
#ifdef GOLDEN_COMMANDS
        std::optional<GoldenCommand> commands;
#endif
        for (const auto& output : test.outputs) {
            if (output.input != id)
                continue;
            std::string actual;
            std::string marker = output.kind + " " + id;
            bool wrongKind = false;
            if (output.kind == "command") {
#ifdef GOLDEN_COMMANDS
                if (!commands) commands.emplace(input.source);
                actual = commands->run(output.command);
                marker = output.command; // Dump groups each input with its outputs.
#else
                throw std::runtime_error("command requires ELITE_BUILD_CODEGEN=ON");
#endif
            } else {
                if (!ast && error.empty()) {
                    try {
                        ast = parser.parse(input.source);
                    } catch (const Elite::Sdf::ParseError& e) {
                        error = std::string(e.what()) + "\n";
                    }
                }
                if (!ast)
                    actual = error;
                else if (output.kind == "typed-ir") {
                    Elite::IR::IRContext ctx;
                    const auto& block = Elite::Translater::IRTranslate{}.translate(ctx, Elite::AST::Program(ast));
                    actual = Elite::IR::print(block);
                } else if (output.kind == "ir")
                    actual = Elite::IR::print(Elite::IR::lower(ast));
                else
                    actual = Elite::AST::print(*ast) + "\n";
                wrongKind = (output.kind == "error") != !ast;
            }
            if (dump)
                std::cout << ">>> " << marker << "\n" << actual;
            if (wrongKind || actual != output.expected) {
                passed = false;
                std::cerr << test.name << " / " << marker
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
#ifdef GOLDEN_COMMANDS
    bool json = argc == 3 && std::string_view(argv[2]) == "--json";
#else
    bool json = false;
#endif
    bool exporting = argc == 4 && std::string_view(argv[2]) == "--export-ast";
    bool bootstrap = argc == 4 && std::string_view(argv[2]) == "--export-bootstrap";
    if (!json && !bootstrap && !exporting && argc != 2 && !(argc == 3 && std::string_view(argv[2]) == "--dump")) {
        std::cerr << "usage: golden_test FILE [--dump | --json | --export-ast DIRECTORY | --export-bootstrap DIRECTORY]\n";
        return 2;
    }
    try {
        std::ifstream file(argv[1]);
        if (!file)
            throw std::runtime_error("cannot open golden file");
        bool passed = true;
        for (const auto& test : readCases(file, bootstrap)) {
            if (bootstrap) {
                exportBootstrap(test, argv[3]);
                continue;
            }
#ifdef GOLDEN_COMMANDS
            if (json) {
                llvm::json::Object inputs;
                for (const auto& [id, input] : test.inputs)
                    inputs[id] = input.source;
                llvm::json::Array outputs;
                for (const auto& out : test.outputs)
                    outputs.push_back(llvm::json::Object{
                        {"input", out.input}, {"kind", out.kind}, {"command", out.command},
                        {"line", out.line}, {"expected", out.expected}});
                llvm::outs() << llvm::json::Value(llvm::json::Object{
                    {"name", test.name}, {"inputs", std::move(inputs)},
                    {"outputs", std::move(outputs)}}) << '\n';
                continue;
            }
#endif
            if (exporting) {
                exportAsts(test, argv[3]);
                continue;
            }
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

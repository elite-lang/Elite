#include "GoldenCommand.h"
#include <llvm/ADT/SmallString.h>
#include <llvm/Support/FileSystem.h>
#include <llvm/Support/Program.h>
#include <fstream>
#include <iomanip>
#include <sstream>

namespace fs = std::filesystem;

GoldenCommand::GoldenCommand(const std::string& source) {
    llvm::SmallString<128> path;
    if (auto ec = llvm::sys::fs::createUniqueDirectory("elite-golden", path))
        throw std::system_error(ec);
    directory = path.str().str();
    std::ofstream file(directory / "input.e", std::ios::binary);
    file << source;
    file.close();
    if (!file) {
        fs::remove_all(directory);
        throw std::runtime_error("Could not write golden input");
    }
}

GoldenCommand::~GoldenCommand() {
    std::error_code ignored;
    fs::remove_all(directory, ignored);
}

std::string GoldenCommand::run(const std::string& command) {
    std::istringstream tokens(command);
    std::string tool;
    tokens >> tool;
    std::vector<std::string> args;
    if (tool.starts_with("--")) args = {ELITE_DRIVER, tool};
    else if (tool == "elite-jit") args.emplace_back(ELITE_JIT);
    else throw std::runtime_error("Unknown golden command: " + tool);

    const auto input = (directory / "input.e").string();
    auto outputPath = [&](unsigned n) { return (directory / (std::to_string(n) + ".ll")).string(); };
    while (tokens >> std::ws && !tokens.eof()) {
        std::string arg;
        if (!(tokens >> std::quoted(arg))) throw std::runtime_error("Invalid arguments: " + command);
        if (arg == "{input}") arg = input;
        else if (arg == "{stdout}") {
            if (!step) throw std::runtime_error("No previous command output");
            arg = outputPath(step);
        } else if (arg.starts_with("{root}/")) arg.replace(0, 6, ELITE_ROOT);
        args.push_back(arg);
    }

    if (args.size() == 2 && tool.starts_with("--")) args.push_back(input);
    std::vector<llvm::StringRef> argv(args.begin(), args.end());
    auto out = outputPath(++step);
    auto err = (directory / "stderr").string();
    std::optional<llvm::StringRef> redirects[] = {llvm::StringRef(""), out, err};
    std::string message;
    int status = llvm::sys::ExecuteAndWait(args.front(), argv, std::nullopt, redirects, 10, 0, &message);
    if (status < 0) throw std::runtime_error(command + " failed: " + message);

    std::string result = "exit " + std::to_string(status) + "\n";
    auto append = [&](const std::string& path, const char* label) {
        std::ifstream file(path);
        if (!file) throw std::runtime_error("Cannot read " + path);
        std::string line;
        bool first = true;
        while (std::getline(file, line)) {
            if (first) result += label;
            first = false;
            if (line.ends_with('\r')) line.pop_back();
            const auto unit = directory.filename().generic_string() + "/input.e: ";
            if (line.starts_with(input + ": " + unit)) line.erase(input.size() + 2, unit.size());
            if (line.starts_with(input)) line.replace(0, input.size(), "{input}");
            if (line.starts_with(ELITE_ROOT)) line.replace(0, std::string_view(ELITE_ROOT).size(), "{root}");
            result += line + "\n";
        }
    };
    append(out, "stdout:\n");
    append(err, "stderr:\n");
    return result;
}

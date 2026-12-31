#pragma once
#include <filesystem>
#include <string>

class GoldenCommand {
    std::filesystem::path directory;
    unsigned step = 0;
public:
    explicit GoldenCommand(const std::string& source);
    ~GoldenCommand();
    GoldenCommand(const GoldenCommand&) = delete;
    std::string run(const std::string& command);
};

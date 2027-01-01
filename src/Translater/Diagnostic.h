#pragma once
#include "AST/Node.h"
#include <stdexcept>
#include <string>
#include <vector>

namespace Elite::Translater {
// Preserve the diagnostic independently of the compact exception text used by API clients.
struct LocatedError : std::invalid_argument {
    AST::SourceRange range;
    std::string reason;
    std::string unit;
    AST::SourceRange related{};
    std::string note;
    // This detail is built only on the error path, before compiler scopes expire.
    static constexpr size_t traceLimit = 5;
    std::string sourceUnit;
    std::vector<std::string> expansion;
    size_t omitted = 0;

    void addFrame(std::string frame) {
        if (expansion.size() < traceLimit) expansion.push_back(std::move(frame));
        else {
            expansion.back() = std::move(frame); // Keep the outermost caller.
            ++omitted;
        }
    }

    LocatedError(AST::SourceRange at, const std::string& message)
        : std::invalid_argument(std::to_string(at.line) + ":" + std::to_string(at.column) + ": " + message),
          range(at), reason(message) {}

    LocatedError(const std::string& file, const LocatedError& error)
        : std::invalid_argument(file + ": " + error.what()), range(error.range), reason(error.reason),
          unit(file), related(error.related), note(error.note), sourceUnit(error.sourceUnit),
          expansion(error.expansion), omitted(error.omitted) {}

    LocatedError(const std::string& file, AST::SourceRange at, const std::string& message,
                 const std::string& compact)
        : std::invalid_argument(file + ": " + compact), range(at), reason(message), unit(file) {}
};
}

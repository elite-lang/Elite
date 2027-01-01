#pragma once
#include "AST/Node.h"
#include <stdexcept>
#include <string>

namespace Elite::Translater {
// Preserve the diagnostic independently of the compact exception text used by API clients.
struct LocatedError : std::invalid_argument {
    AST::SourceRange range;
    std::string reason;
    std::string unit;
    AST::SourceRange related{};
    std::string note;

    LocatedError(AST::SourceRange at, const std::string& message)
        : std::invalid_argument(std::to_string(at.line) + ":" + std::to_string(at.column) + ": " + message),
          range(at), reason(message) {}

    LocatedError(const std::string& file, const LocatedError& error)
        : std::invalid_argument(file + ": " + error.what()), range(error.range), reason(error.reason),
          unit(file), related(error.related), note(error.note) {}

    LocatedError(const std::string& file, AST::SourceRange at, const std::string& message,
                 const std::string& compact)
        : std::invalid_argument(file + ": " + compact), range(at), reason(message), unit(file) {}
};
}

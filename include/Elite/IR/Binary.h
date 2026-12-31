#pragma once
#include "IR/Declaration.h"
#include <map>
#include <string_view>

namespace Elite::IR::Binary {
// Keys are logical import paths qualified by unit name. The caller retains
// ownership of dependency modules and of the context used by decode().
using Dependencies = std::map<std::string, const Module*>;

struct Parameter {
    std::string name, mode;
    const Type* type;
    const ValueExpr* fallback;
};
struct Binding {
    std::string name;
    const Symbol* symbol; // function or record constructor
    bool exported, comptime;
    std::vector<Parameter> parameters;
};
struct Image {
    const Module* runtime;
    std::vector<const FunctionDecl*> compileTime;
    std::vector<Binding> bindings;
    std::vector<std::string> imports;
    unsigned nextGenerated = 0; // Reserve generated names for later specializations.
};

// A staged unit may require syntax when no portable IR is available.
struct Unsupported : std::runtime_error { using std::runtime_error::runtime_error; };
std::string encode(const Image&, const Dependencies& = {});
std::vector<std::string> imports(std::string_view);
Image decode(std::string_view, IRContext&, const ModuleSymbol& destination, const Dependencies& = {});
}

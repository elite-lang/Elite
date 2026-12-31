#include "Schema.h"
#include "Reflection.h"
#include <iomanip>
#include <limits>
#include <locale>
#include <sstream>

namespace Elite::IR {
namespace {
// Number nodes and bindings by encounter order, independently of arena history.
struct Printer {
    bool detailed = false;
    std::ostringstream out;
    std::unordered_map<const Symbol*, size_t> symbols;
    std::unordered_map<const IRNode*, size_t> ids;
    std::vector<const IRNode*> pending;

    void field(const Symbol& s) {
        auto [it, fresh] = symbols.emplace(&s, symbols.size());
        if (detailed && dynamic_cast<const ModuleSymbol*>(s.owner)) out << s.owner->name << "::";
        out << '@' << s.name << '#' << it->second;
    }
    void field(const Type& t) {
        if (auto f = dynamic_cast<const FunctionType*>(&t); detailed && f) {
            switch (f->convention) {
            case Convention::Elite: out << "elite"; break;
            case Convention::C: out << "c"; break;
            case Convention::CPointer: out << "c-pointer"; break;
            case Convention::CVariadic: out << "c-variadic"; break;
            }
            field(f->parameters);
            out << " -> ";
            field(f->result);
        } else if (auto r = dynamic_cast<const ReferenceType*>(&t)) {
            out << (r->writable ? "mut ref " : "ref ");
            field(r->element);
        } else if (auto tuple = dynamic_cast<const TupleType*>(&t)) {
            field(tuple->elements);
        } else if (t.kind == TypeKind::Dynamic) out << "Dynamic";
        else out << typeName(t);
    }
    void field(const OperationDescriptor& op) { out << op.qualifiedName; }
    void field(const IRNode& n) {
        auto [it, fresh] = ids.emplace(&n, ids.size());
        if (fresh) pending.push_back(&n);
        out << '%' << it->second;
    }
    void field(const std::string& value) {
        out << '"';
        for (unsigned char c : value) {
            if (c < 32 || c == 127) out << "\\x" << std::hex << std::setw(2) << std::setfill('0') << int(c) << std::dec;
            else {
                if (c == '"' || c == '\\') out << '\\';
                out << c;
            }
        }
        out << '"';
    }
    template<class T, size_t N>
    void operation(T value, const char* const (&names)[N]) {
        auto i = static_cast<size_t>(value);
        if (detailed && i < N) out << names[i];
        else out << i;
    }
    void field(UnaryOp op) {
        operation(op, {"Negate", "Not", "Complement", "Length"});
    }
    void field(BinaryOp op) {
        operation(op, {"Power", "Add", "Subtract", "Multiply", "Divide", "Remainder", "BitAnd", "BitOr", "BitXor", "ShiftLeft", "ShiftRight"});
    }
    void field(CompareOp op) {
        operation(op, {"Equal", "NotEqual", "Less", "LessEqual", "Greater", "GreaterEqual"});
    }
    void field(LogicalOp op) {
        operation(op, {"And", "Or"});
    }
    void field(Conversion op) {
        operation(op, {"Numeric", "BitCast", "Upcast", "Interface"});
    }
    void field(PointerOp op) {
        operation(op, {"Add", "Subtract", "Difference"});
    }
    void field(WhileStmt::Test op) {
        operation(op, {"While", "DoWhile", "DoUntil"});
    }
    template<class T> requires std::is_arithmetic_v<T>
    void field(T value) { out << value; }
    template<class T> requires std::is_enum_v<T>
    void field(T value) { out << static_cast<int>(value); }
    template<class T> void field(const T* p) {
        if (p) field(*p);
        else out << '_';
    }
    void field(const Case& arm) { field(arm.pattern); out << " -> "; field(arm.body); }
    void field(const MatchArm& arm) { field(arm.pattern); out << " -> "; field(arm.body); }
    template<class T> void field(const std::vector<T>& items) {
        out << '[';
        for (size_t i = 0; i < items.size(); ++i) {
            if (i) out << ", ";
            field(items[i]);
        }
        out << ']';
    }
};

std::string render(Printer& p) {
    p.out.imbue(std::locale::classic());
    p.out << std::setprecision(std::numeric_limits<double>::max_digits10) << std::boolalpha;
    for (size_t i = 0; i < p.pending.size(); ++i) {
        const auto& n = *p.pending[i];
        p.out << '%' << i << " = " << nodeName(kindOf(n));
        auto expr = dynamic_cast<const Expr*>(&n);
        if (expr) {
            p.out << " : ";
            p.field(expr->type);
        }
        describe(n, [&](const auto&, const auto&... args) {
            auto argument = [&](const auto& arg) {
                if constexpr (std::is_base_of_v<Type, std::remove_cvref_t<decltype(arg)>>)
                    if (expr && &arg == &expr->type) return;
                p.out << ' ';
                p.field(arg);
            };
            (argument(args), ...);
        });
        if (p.detailed) {
            if (auto fn = dynamic_cast<const FunctionDecl*>(&n)) {
                p.out << " signature=";
                p.field(fn->function.signature);
            }
            if (auto place = dynamic_cast<const PlaceExpr*>(&n))
                p.out << (place->writable ? " writable" : " readonly");
            if (n.origin.line) p.out << " loc=" << n.origin.line << ':' << n.origin.column;
        }
        p.out << '\n';
    }
    return p.out.str();
}
}

std::string print(const IRNode& root) {
    Printer p;
    p.ids.emplace(&root, 0);
    p.pending.push_back(&root);
    return render(p);
}

std::string printModules(std::span<const Module* const> modules) {
    Printer p;
    p.detailed = true;
    for (auto module : modules) {
        if (!module) throw std::invalid_argument("Missing IR module");
        if (p.ids.emplace(module, p.pending.size()).second) p.pending.push_back(module);
    }
    return render(p);
}
}

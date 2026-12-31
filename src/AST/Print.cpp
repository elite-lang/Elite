#include "Print.h"
#include <stdexcept>

namespace Elite::AST {
void appendQuoted(std::string& out, const std::string& text)
{
    out += '"';
    for (unsigned char c : text) {
        switch (c) {
        case '"': out += "\\\""; break;
        case '\\': out += "\\\\"; break;
        case '\n': out += "\\n"; break;
        case '\r': out += "\\r"; break;
        case '\t': out += "\\t"; break;
        default:
            if (c < 32) {
                constexpr char hex[] = "0123456789abcdef";
                out += "\\x";
                out += hex[c >> 4];
                out += hex[c & 15];
            } else
                out += static_cast<char>(c);
        }
    }
    out += '"';
}

namespace {
void append(std::string& out, const Node& node)
{
    out += node.schema().kind + "(";
    bool comma = false;
    for (const auto& field : node.schema().fields) {
        if (comma)
            out += ", ";
        comma = true;
        out += field.name + "=";
        const auto& slot = node.get(field.name);
        bool list = field.count == Count::Many || field.count == Count::OneOrMore;
        if (list)
            out += '[';
        else if (slot.empty())
            out += "none";
        for (size_t i = 0; i < slot.size(); ++i) {
            if (i)
                out += ", ";
            const auto& value = slot[i];
            switch (value.type()) {
            case Type::Text: appendQuoted(out, value.asText()); break;
            case Type::Integer: out += std::to_string(value.asInteger()); break;
            case Type::Child: append(out, *value.asChild()); break;
            case Type::Reference:
                out += value.asReference().domain + "#" + std::to_string(value.asReference().id);
                break;
            }
        }
        if (list)
            out += ']';
    }
    out += ')';
}
}

std::string print(const Node& node)
{
    std::string out;
    append(out, node);
    return out;
}
}

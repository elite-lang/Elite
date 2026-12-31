#pragma once

#include <string>
#include <vector>

namespace Elite {
namespace AST {

enum class Type { Text, Integer, Child, Reference };
enum class Match { Category, ExactKind };
enum class Count { One, Optional, Many, OneOrMore };

struct Field {
    std::string name;
    Type type;
    std::string target; // Child category or reference namespace
    Count count = Count::One;
    Match match = Match::Category;
};

struct Schema {
    std::string kind;
    std::vector<std::string> categories;
    std::vector<Field> fields;
};

}
}

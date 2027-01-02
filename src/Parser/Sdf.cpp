#include "SdfModule.h"
#include "Table.h"
#include "Imploder.h"
#include <algorithm>
#include <cctype>
#include <charconv>
#include <fstream>
#include <sstream>
#include <stdexcept>

namespace Elite::Sdf {
std::string Declaration::describe() const
{
    return source + ":" + std::to_string(begin.line) + ":" + std::to_string(begin.column)
        + " (" + module + ")";
}

namespace {

[[noreturn]] void fail(const Declaration& at, const std::string& message)
{
    throw std::invalid_argument(at.describe() + ": " + message);
}

// Bootstrap reader for Elite syntax declarations. Preserve quoted strings and character classes
// until normalization, including escaped spaces in LAYOUT.
Words tokenize(const std::string& line, Declaration& at)
{
    auto position = [base = at.begin](size_t index) {
        return SourcePosition{base.offset + index, base.line, index + 1};
    };
    Words words;
    for (size_t i = 0; i < line.size();) {
        auto start = i;
        char c = line[i++];
        if (std::isspace(static_cast<unsigned char>(c)))
            continue;
        if (line.compare(start, 2, "//") == 0)
            break;
        if (words.empty())
            at.begin = position(start);
        if (c == '"' || c == '[') {
            char close = c == '"' ? '"' : ']';
            while (i < line.size() && line[i] != close) {
                if (line[i] == '\\')
                    ++i;
                ++i;
            }
            if (i >= line.size()) {
                at.begin = position(start);
                fail(at, "unterminated literal or character class");
            }
            ++i;
        } else if (std::isalnum(static_cast<unsigned char>(c)) || c == '_' || c == '-') {
            while (i < line.size() && (std::isalnum(static_cast<unsigned char>(line[i]))
                || std::string_view("_./-").find(line[i]) != std::string_view::npos))
                ++i;
        }
        at.end = position(i);
        words.push_back(line.substr(start, i - start));
    }
    return words;
}

unsigned char readByte(const std::string& s, size_t& i)
{
    unsigned char c = s[i++];
    if (c != '\\')
        return c;
    switch (c = s[i++]) {
    case 'n': return '\n';
    case 'r': return '\r';
    case 't': return '\t';
    case 'x': {
        unsigned char value;
        if (i + 2 >= s.size()) throw std::invalid_argument("Incomplete hex escape");
        auto end = s.data() + i + 2;
        auto parsed = std::from_chars(s.data() + i, end, value, 16);
        if (parsed.ec != std::errc{} || parsed.ptr != end)
            throw std::invalid_argument("Invalid hex escape");
        i += 2;
        return value;
    }
    default: return c;
    }
}

Bytes characterClass(const std::string& s, const Declaration& at)
{
    if (s.front() != '[')
        fail(at, "expected character class");
    Bytes bytes;
    for (size_t i = 1; i < s.size() - 1;) {
        unsigned first = readByte(s, i), last = first;
        if (i + 2 < s.size() && s[i] == '-') {
            ++i;
            last = readByte(s, i);
        }
        if (last < first)
            fail(at, "reversed character range");
        for (auto c = first; c <= last; ++c)
            bytes.set(c);
    }
    return bytes;
}

} // namespace

Module readModule(SourceView source)
{
    std::istringstream in{std::string(source.text)};
    Module m;
    Declaration at{"<module>", std::string(source.name), {}, {}};
    size_t offset = 0, line = 0;
    auto& name = m.header.module;
    std::string text, section;
    bool braced = false;
    while (std::getline(in, text)) {
        at.begin = at.end = {offset, ++line, 1};
        offset += text.size() + 1;
        auto w = tokenize(text, at);
        if (w.empty())
            continue;
        if (name.empty()) {
            braced = w.size() == 3 && w.back() == "{";
            if ((!braced && w.size() != 2) || w[0] != "syntax")
                fail(at, "expected module name");
            at.module = w[1];
            m.header = at;
            continue;
        }
        if (braced && w.size() == 1 && w.front() == "}") return m;
        if (w[0] == "bind") {
            if (w.size() < 3 || (w[1] != "node" && w[1] != "ir" && w[1] != "semantic"))
                fail(at, "invalid syntax binding");
            continue;
        }
        if (w[0] == "use" || w[0] == "sorts" || w[0] == "start" || w[0] == "rules" ||
            w[0] == "tokens" || w[0] == "priorities" || w[0] == "restrictions") {
            section = w.front();
            if (section == "use") section = "imports";
            if (section == "start") section = "start-symbols";
            if (section == "tokens") section = "lex";
            if (section == "rules") section = "syntax";
            w.erase(w.begin());
        }
        if (w.empty())
            continue;
        if (section == "imports") {
            for (const auto& imported : w)
                m.imports.emplace(imported, at);
        } else if (section == "sorts")
            m.sorts.insert(w.begin(), w.end());
        else if (section == "start-symbols") {
            m.startDeclaration = at;
            m.starts.insert(m.starts.end(), w.begin(), w.end());
        } else if (section == "syntax" || section == "lex" || section == "priorities" || section == "restrictions") {
            if (section == "lex" && w[0] != "LAYOUT" && w.size() >= 2 && w[1] == "=")
                m.sorts.insert(w[0]);
            m.lines.push_back({at, section, std::move(w)});
        } else
            fail(at, "unexpected declaration " + w[0]);
    }
    if (name.empty())
        fail(at, "empty module");
    if (braced) fail(at, "unclosed syntax declaration");
    return m;
}

namespace {

Symbol ref(std::string sort) { return {std::move(sort), {}}; }

struct Linker {
    Table& t;
    std::map<std::string, const Module*> modules;
    std::map<std::string, std::set<std::string>> visible;
    std::map<std::string, Declaration> declarations;
    std::map<std::pair<std::string, std::string>, Declaration> edges;

    std::string resolve(const Declaration& at, const std::string& sort) const
    {
        std::string found;
        for (auto& mod : visible.at(at.module)) {
            auto local = sort.starts_with(mod + ".") ? sort.substr(mod.size() + 1) : sort;
            if (modules.at(mod)->sorts.contains(local)) {
                if (!found.empty())
                    fail(at, "ambiguous sort " + sort + ", qualify with module");
                found = mod + "." + local;
            }
        }
        if (found.empty())
            fail(at, "unknown sort " + sort);
        return found;
    }

    std::string layout(const std::string& mod) const
    {
        // An extension inherits layout from the owner of its result sort.
        return "#layout." + mod;
    }

    void auxiliary(std::string sort, Declaration at, std::vector<Symbol> rhs)
    {
        Rule rule;
        rule.sort = std::move(sort);
        rule.origin = at;
        rule.rhs = std::move(rhs);
        t.rules.push_back(std::move(rule));
    }

    void production(const Line& line)
    {
        auto [at, section, w] = line;
        bool lex = section == "lex";
        if (w.size() < 2 || w[1] != "=")
            fail(at, "expected Sort.Constructor = ...");
        Rule p;
        p.origin = at;
        p.lexical = lex;
        auto lhs = w[0];
        auto dot = lhs.rfind('.');
        if (!lex && dot != std::string::npos) {
            p.constructor = lhs.substr(dot + 1);
            lhs.resize(dot);
        }
        p.sort = lhs == "LAYOUT" ? "#space." + at.module : resolve(at, lhs);
        auto owner = p.sort.substr(0, p.sort.rfind('.'));
        auto space = layout(owner);
        if (!p.constructor.empty()) {
            p.group = p.sort + "." + p.constructor;
            if (!declarations.emplace(p.group, at).second)
                fail(at, "duplicate constructor " + p.group);
        }
        bool reject = false;
        if (w.back() == "}") {
            auto open = std::find(w.rbegin(), w.rend(), "{").base();
            if (open == w.begin())
                fail(at, "missing {");
            for (auto i = open; i != w.end() - 1; ++i) {
                if (*i == "left" || *i == "right" || *i == "non-assoc")
                    p.assoc = *i;
                else if (*i == "bracket")
                    p.bracket = true;
                else if (*i == "recover")
                    p.recovery = true;
                else if (*i == "reject")
                    reject = true;
                else if (*i == "group" && i + 1 != w.end() - 1)
                    p.group = *++i;
                else if (*i != ",")
                    fail(at, "unknown attribute " + *i);
            }
            w.erase(open - 1, w.end());
        }
        if (reject && (!lex || w.size() != 3 || w[2].front() != '"'))
            fail(at, "reject requires a single lexical literal");
        if (p.recovery && w.size() == 2)
            p.expected = p.sort;
        bool afterEmbed = false;
        for (size_t i = 2; i < w.size(); ++i) {
            // The embedded root owns the whitespace on both inner boundaries.
            bool embedded = w[i] == "embed" && i + 3 < w.size() && w[i + 1] == "(" && w[i + 3] == ")";
            if (!lex && i > 2 && !embedded && !afterEmbed)
                p.rhs.push_back(ref(space));
            afterEmbed = embedded;
            auto& token = w[i];
            std::vector<Symbol> part;
            std::vector<Symbol> separator;
            if (token == "{") {
                if (i + 4 >= w.size() || w[i + 2].front() != '"' || w[i + 3] != "}"
                    || (w[i + 4] != "+" && w[i + 4] != "*"))
                    fail(at, "expected a separated list with a quoted separator");
                part.push_back(ref(resolve(at, w[i + 1])));
                auto& literal = w[i + 2];
                for (size_t j = 1; j < literal.size() - 1;)
                    separator.push_back({{}, Bytes().set(readByte(literal, j))});
                i += 3;
                if (!lex && literal == "\",\"")
                    separator.front().insertable = ',';
            } else if (token.front() == '"') {
                std::string value;
                for (size_t j = 1; j < token.size() - 1;) {
                    auto c = readByte(token, j);
                    part.push_back({{}, Bytes().set(c)});
                    value += static_cast<char>(c);
                }
                if (!lex && value.size() == 1 && std::string_view(",;:)]}").find(value[0]) != std::string_view::npos)
                    part.front().insertable = value[0];
                if (reject) {
                    t.rejected[p.sort].insert(value);
                    return;
                }
            } else if (token.front() == '[') {
                part.push_back({{}, characterClass(token, at)});
            } else if (embedded) {
                auto target = resolve(at, w[i + 2]);
                auto inner = ref(layout(target.substr(0, target.rfind('.'))));
                part = {inner, ref(target), inner};
                i += 3;
            } else {
                part.push_back(ref(resolve(at, token)));
            }
            if (i + 1 < w.size() && (w[i + 1] == "+" || w[i + 1] == "*" || w[i + 1] == "?")) {
                auto op = w[++i];
                // Optional punctuation has no AST slot, even when absent.
                auto prefix = token.front() == '"' ? "#punct." : "#repeat.";
                auto name = prefix + std::to_string(t.rules.size());
                if (op != "+")
                    auxiliary(name, at, {});
                auto nonempty = name;
                if (op == "*") {
                    nonempty += ".plus";
                    auxiliary(name, at, {ref(nonempty)});
                }
                auxiliary(nonempty, at, part);
                if (op != "?") {
                    std::vector<Symbol> more{ref(nonempty)};
                    if (!lex)
                        more.push_back(ref(space));
                    more.insert(more.end(), separator.begin(), separator.end());
                    if (!lex && !separator.empty())
                        more.push_back(ref(space));
                    more.insert(more.end(), part.begin(), part.end());
                    auxiliary(nonempty, at, more);
                }
                part = {ref(name)};
            }
            p.rhs.insert(p.rhs.end(), part.begin(), part.end());
        }
        if (p.recovery)
            t.repairs.push_back(std::move(p));
        else
            t.rules.push_back(std::move(p));
    }

    void constraints(const Line& line)
    {
        auto [at, section, w] = line;
        if (section == "restrictions") {
            if (w.size() != 3 || w[1] != "-/-")
                fail(at, "expected Sort -/- [characters]");
            t.forbiddenFollow[resolve(at, w[0])] |= characterClass(w[2], at);
            return;
        }
        // {Expr.Times} > {Expr.Plus} names productions. Bare names are
        // Elite binding groups, shared independently of the production names.
        std::string previous;
        for (size_t i = 0; i < w.size(); ++i) {
            auto current = w[i];
            if (current == "{") {
                if (i + 2 >= w.size() || w[i + 2] != "}")
                    fail(at, "expected {Sort.Constructor}");
                auto dot = w[i + 1].rfind('.');
                if (dot == std::string::npos)
                    fail(at, "expected Sort.Constructor");
                current = resolve(at, w[i + 1].substr(0, dot)) + w[i + 1].substr(dot);
                if (!declarations.contains(current))
                    fail(at, "unknown constructor " + current);
                i += 2;
            }
            if (!previous.empty())
                edges[{previous, current}] = at;
            previous = current;
            if (i + 1 < w.size() && (w[++i] != ">" || i + 1 == w.size()))
                fail(at, "expected > and lower priority");
        }
    }

    void link(const std::string& root, std::string start)
    {
        auto at = modules.at(root)->header;
        if (start.empty()) {
            auto& starts = modules.at(root)->starts;
            if (starts.size() != 1)
                fail(at, "specify a single start symbol");
            start = starts.front();
            at = modules.at(root)->startDeclaration;
        }
        auto entry = resolve(at, start);
        auto space = ref(layout(entry.substr(0, entry.rfind('.'))));
        auxiliary("#accept", at, {ref("#root")});
        auxiliary("#root", at, {space, ref(entry), space});
        for (auto& [name, m] : modules) {
            auto l = layout(name);
            auxiliary(l, m->header, {});
            for (auto& line : m->lines) {
                if (line.section == "lex" || line.section == "syntax")
                    production(line);
            }
            if (std::ranges::any_of(m->lines, [](auto& line) {
                    return line.section == "lex" && line.words.front() == "LAYOUT";
                }))
                auxiliary(l, m->header, {ref(l), ref("#space." + name)});
        }
        for (auto& [name, m] : modules)
            for (auto& line : m->lines)
                if (line.section == "priorities" || line.section == "restrictions")
                    constraints(line);

        // Keep incomparable groups unrelated. Report the declarations on a
        // cycle instead of imposing an arbitrary total order.
        std::map<std::string, Words> graph;
        for (auto& [edge, loc] : edges)
            graph[edge.first].push_back(edge.second);
        Words path;
        std::set<std::string> done;
        auto visit = [&](auto& self, const std::string& group) -> void {
            if (done.contains(group))
                return;
            path.push_back(group);
            for (auto& next : graph[group]) {
                auto i = std::ranges::find(path, next);
                if (i != path.end()) {
                    std::string message = "priority cycle: ";
                    for (; i != path.end(); ++i) {
                        auto& loc = edges.at({*i, i + 1 == path.end() ? next : *(i + 1)});
                        message += *i + " (" + loc.describe() + ") > ";
                    }
                    fail(edges.at({group, next}), message + next);
                }
                self(self, next);
                t.tighter.emplace(group, next);
                for (auto& [a, b] : t.tighter)
                    if (a == next)
                        t.tighter.emplace(group, b);
            }
            path.pop_back();
            done.insert(group);
        };
        for (auto& [group, lower] : graph)
            visit(visit, group);
        t.build();
    }
};
} // namespace

std::string Grammar::loadSource(SourceView source)
{
    if (source.name.empty())
        throw std::invalid_argument("missing grammar source name");
    auto parsed = std::make_shared<Module>(readModule(source));
    const auto& header = parsed->header;
    auto [it, inserted] = modules.emplace(header.module, parsed);
    if (!inserted)
        fail(header, "duplicate module, first declared at " + it->second->header.describe());
    return header.module;
}

std::string Grammar::loadFile(const std::filesystem::path& path)
{
    if (path.extension() != ".e") throw std::invalid_argument("expected .e syntax source: " + path.string());
    std::ifstream file(path, std::ios::binary);
    if (!file)
        throw std::runtime_error("cannot open grammar " + path.string());
    std::ostringstream contents;
    contents << file.rdbuf();
    if (contents.bad() || file.bad())
        throw std::runtime_error("cannot read grammar " + path.string());
    return loadSource({path.string(), contents.str()});
}

std::vector<std::string> Grammar::extensionImports(const std::string& name) const
{
    const auto& module = *modules.at(name);
    // These directives change the entire parse table, even for unrelated scopes.
    for (const auto& line : module.lines) {
        if (line.section == "restrictions" || line.section == "priorities" ||
            std::ranges::find(line.words, "reject") != line.words.end())
            fail(line.at, "global grammar constraints cannot be scoped; use an existing priority group");
    }
    std::vector<std::string> result;
    for (const auto& [dep, origin] : module.imports) result.push_back(dep);
    return result;
}

Grammar::Parser Grammar::compile(const std::string& module, std::string start, AstBindings bindings) const
{
    auto table = std::make_shared<Table>();
    Linker linker{*table, {}, {}, {}, {}};
    auto load = [&](auto& self, const std::string& name) -> void {
        if (linker.modules.contains(name))
            return;
        if (!modules.contains(name))
            throw std::invalid_argument("unknown module " + name);
        auto& scope = linker.visible[name];
        scope.insert(name);
        const auto& m = modules.at(name);
        for (const auto& [dep, origin] : m->imports) {
            if (!modules.contains(dep))
                fail(origin, "unknown module " + dep);
            if (linker.visible.contains(dep) && !linker.modules.contains(dep))
                fail(origin, "import cycle through " + dep);
            self(self, dep);
            auto& imported = linker.visible.at(dep);
            scope.insert(imported.begin(), imported.end());
        }
        linker.modules.emplace(name, m.get());
    };
    load(load, module);
    linker.link(module, std::move(start));
    Parser parser;
    parser.imploder = std::make_shared<Imploder>(*table->productions, std::move(bindings));
    parser.table = std::move(table);
    return parser;
}
} // namespace Elite::Sdf

#include "Elite/IR/Binary.h"
#include "IR/Schema.h"
#include <bit>
#include <algorithm>
#include <tuple>
#include <unordered_map>
#include <unordered_set>

namespace Elite::IR::Binary {
namespace {
constexpr std::string_view magic = "EIR1";
constexpr size_t maxDepth = 256, maxEntries = 1'000'000, maxBytes = 128 << 20;
[[noreturn]] void invalid(const std::string& message) {
    throw std::invalid_argument("Typed IR: " + message);
}

// Both directions derive the constructor fields from the traversal schema.
// Package tags are names, never the ordinal of NodeKind.
#define ELITE_IR_NODE(T, ...) auto fields(const T& x) { return std::tie(__VA_ARGS__); }
#include "IR/Nodes.def"
#undef ELITE_IR_NODE

struct Writer {
    const Symbol& root;
    const Dependencies& dependencies;
    std::string out{magic};
    std::unordered_map<const IRNode*, uint32_t> ids;
    size_t depth = 0, budget = maxEntries;

    void number(uint64_t n, size_t width = 4) {
        for (size_t i = 0; i < width; ++i, n >>= 8) out.push_back(char(n & 255));
    }
    void text(std::string_view s) {
        if (s.size() > maxBytes) invalid("string too large");
        number(s.size());
        out.append(s);
    }
    template<class T> void put(const T& v) {
        if constexpr (std::is_base_of_v<IRNode, T>) link(&v);
        else if constexpr (std::is_pointer_v<T>) link(v);
        else if constexpr (std::is_same_v<T, std::string>) text(v);
        else if constexpr (std::is_same_v<T, double>) number(std::bit_cast<uint64_t>(v), 8);
        else if constexpr (std::is_enum_v<T> || std::is_integral_v<T>) number(uint64_t(v), sizeof(T) > 4 ? 8 : 4);
        else if constexpr (std::is_same_v<T, Case> || std::is_same_v<T, MatchArm>) write(v.pattern, v.body);
        else if constexpr (std::is_same_v<T, Parameter>) write(v.name, v.mode, v.type, v.fallback);
        else if constexpr (std::is_same_v<T, Binding>) write(v.name, v.symbol, v.exported, v.comptime, v.parameters);
        else {
            if (v.size() > budget) invalid("too many elements");
            budget -= v.size();
            number(v.size());
            for (const auto& element : v) put(element);
        }
    }
    template<class... T> void write(const T&... v) { (put(v), ...); }

    void link(const IRNode* n) {
        if (!n) return number(0);
        auto [it, fresh] = ids.emplace(n, ids.size() + 1);
        number(it->second);
        if (!fresh) return;
        if (++depth > maxDepth || ids.size() > maxEntries) invalid("graph limit exceeded");
        write(n->origin.line, n->origin.column);
        if (auto s = dynamic_cast<const Symbol*>(n)) symbol(*s);
        else if (auto t = dynamic_cast<const Type*>(n)) type(*t);
        else if (auto ref = dynamic_cast<const FunctionRefExpr*>(n); ref && &ref->type != &ref->function.signature) {
            // A C callback has a raw pointer type distinct from the callee's signature.
            text("CFunctionRef");
            write(ref->function, ref->type);
        }
        else if (dynamic_cast<const OperationDescriptor*>(n)) throw Unsupported("host operation");
        else {
            text(nodeName(kindOf(*n)));
            describe(*n, [&](const auto&, const auto&... members) { write(members...); });
        }
        --depth;
    }

    void symbol(const Symbol& s) {
        if (&s == &root) return text("Self");
        if (dynamic_cast<const ModuleSymbol*>(&s)) {
            for (auto& [name, dep] : dependencies)
                if (&dep->symbol == &s) { text("Import"); return text(name); }
            throw Unsupported("unbound dependency " + s.name);
        }
        if (auto fn = dynamic_cast<const FunctionSymbol*>(&s)) {
            if (fn->owner != &root && dynamic_cast<const ModuleSymbol*>(fn->owner)) {
                // A generated specialization missing from the published dependency
                // must be recreated by translating the caller's syntax.
                bool available = false;
                for (const auto& [key, dep] : dependencies) {
                    if (&dep->symbol != fn->owner) continue;
                    for (auto d : dep->members)
                        if (auto f = dynamic_cast<const FunctionDecl*>(d); f && &f->function == fn && f->isPublic)
                            available = true;
                }
                if (!available) throw Unsupported("unpublished dependency " + fn->name);
            }
            if (!fn->builtin.empty()) {
                text("Builtin");
                text(fn->builtin);
            } else text("Function");
            return write(s.owner, s.name, fn->signature, dynamic_cast<const LambdaScope*>(&fn->frame));
        }
#define VARIABLE(T) if (auto p = dynamic_cast<const T*>(&s)) { text(#T); return write(s.owner, s.name, p->type, p->writable); }
        VARIABLE(LocalSymbol)
        VARIABLE(ParameterSymbol)
        VARIABLE(FieldSymbol)
        VARIABLE(GlobalSymbol)
#undef VARIABLE
#define SYMBOL(T) if (typeid(s) == typeid(T)) { text(#T); return write(s.owner, s.name); }
        SYMBOL(TypeSymbol)
        SYMBOL(TypeParameterSymbol)
        SYMBOL(LabelSymbol)
        SYMBOL(LambdaScope)
#undef SYMBOL
        throw Unsupported("symbol " + s.name);
    }

    void type(const Type& t) {
        switch (t.kind) {
#define PRIMITIVE(K) case TypeKind::K: return text(#K)
        PRIMITIVE(Void); PRIMITIVE(Bool); PRIMITIVE(String); PRIMITIVE(Dynamic); PRIMITIVE(RuntimeType);
#undef PRIMITIVE
        default: break;
        }
#define TYPE(T, ...) if (auto p = dynamic_cast<const T*>(&t)) { text(#T); return write(__VA_ARGS__); }
        TYPE(IntegerType, p->bits, p->isSigned)
        TYPE(FloatType, p->bits)
        TYPE(PointerType, p->element, p->writable)
        TYPE(ReferenceType, p->element, p->writable)
        TYPE(SliceType, p->element, p->writable)
        TYPE(HeapArrayType, p->element, uint64_t(p->rank))
        TYPE(ArrayType, p->element, p->shape)
        TYPE(TupleType, p->elements)
        TYPE(FunctionType, p->parameters, p->result, p->convention)
        TYPE(StructType, p->symbol)
        TYPE(EnumType, p->symbol, p->variants, p->underlying, p->values)
        TYPE(TypeParameter, p->symbol)
#undef TYPE
        throw Unsupported("type");
    }
};

struct Input {
    std::string_view bytes;
    size_t budget = maxEntries;
    explicit Input(std::string_view data) : bytes(data) {
        if (data.size() > maxBytes || !bytes.starts_with(magic)) invalid("invalid header");
        bytes.remove_prefix(magic.size());
    }
    uint64_t number(size_t width = 4) {
        if (bytes.size() < width) invalid("truncated integer");
        uint64_t n = 0;
        for (size_t i = 0; i < width; ++i)
            n |= uint64_t(static_cast<unsigned char>(bytes[i])) << (8 * i);
        bytes.remove_prefix(width);
        return n;
    }
    std::string text() {
        auto size = number();
        if (size > bytes.size()) invalid("truncated string");
        std::string value(bytes.substr(0, size));
        bytes.remove_prefix(size);
        return value;
    }
    size_t count() {
        auto n = number();
        if (n > budget || n > bytes.size() / 4) invalid("invalid element count");
        budget -= n;
        return n;
    }
    std::vector<std::string> dependencies() {
        std::vector<std::string> result;
        for (auto n = count(); n; --n) result.push_back(text());
        return result;
    }
};

struct Reader : Input {
    IRContext& ctx;
    TypeContext types;
    const ModuleSymbol& self;
    const Dependencies& deps;
    std::vector<const IRNode*> nodes{nullptr};
    size_t depth = 0;

    Reader(std::string_view bytes, IRContext& c, const ModuleSymbol& root, const Dependencies& deps)
        : Input(bytes), ctx(c), types(c), self(root), deps(deps) { c.check(root); }

    template<class T> const T* link() {
        auto id = number();
        if (!id) return nullptr;
        if (id > nodes.size()) invalid("forward reference");
        if (id == nodes.size()) {
            if (++depth > maxDepth || id > maxEntries) invalid("graph limit exceeded");
            nodes.push_back(nullptr);
            Origin o;
            o.file = self.name;
            o.line = number();
            o.column = number();
            const auto& node = readNode(text(), o);
            nodes[id] = &node;
            --depth;
        }
        auto value = dynamic_cast<const T*>(nodes[id]);
        if (!value) invalid("cyclic or mistyped reference");
        return value;
    }

    // Recursive reads need a known return type before the body is instantiated.
    template<class T>
    std::conditional_t<std::is_base_of_v<IRNode, T>, const T&, T> get() {
        if constexpr (std::is_base_of_v<IRNode, T>) {
            auto p = link<T>();
            if (!p) invalid("missing node");
            return *p;
        } else if constexpr (std::is_pointer_v<T>) return link<std::remove_pointer_t<T>>();
        else if constexpr (std::is_same_v<T, std::string>) return text();
        else if constexpr (std::is_same_v<T, double>) return std::bit_cast<double>(number(8));
        else if constexpr (std::is_same_v<T, bool>) {
            auto v = number();
            if (v > 1) invalid("invalid boolean");
            return bool(v);
        } else if constexpr (std::is_enum_v<T> || std::is_integral_v<T>) {
            auto n = number(sizeof(T) > 4 ? 8 : 4);
            if constexpr (std::is_enum_v<T>) {
                if (n > enumMax<T>()) invalid("invalid operation");
            }
            return static_cast<T>(n);
        } else if constexpr (std::is_same_v<T, Case> || std::is_same_v<T, MatchArm>)
            return T{link<ValueExpr>(), get<std::remove_cvref_t<decltype(T::body)>>()};
        else if constexpr (std::is_same_v<T, Parameter>)
            return Parameter{text(), text(), &get<Type>(), link<ValueExpr>()};
        else if constexpr (std::is_same_v<T, Binding>)
            return Binding{text(), &get<Symbol>(), get<bool>(), get<bool>(), get<std::vector<Parameter>>()};
        else {
            T v;
            for (auto n = count(); n; --n) {
                using Element = typename T::value_type;
                auto item = get<Element>();
                if constexpr (std::is_pointer_v<Element>) if (!item) invalid("null list element");
                v.push_back(std::move(item));
            }
            return v;
        }
    }

    template<class T> static constexpr unsigned enumMax() {
        if constexpr (std::is_same_v<T, UnaryOp>) return unsigned(UnaryOp::Length);
        if constexpr (std::is_same_v<T, BinaryOp>) return unsigned(BinaryOp::ShiftRight);
        if constexpr (std::is_same_v<T, CompareOp>) return unsigned(CompareOp::GreaterEqual);
        if constexpr (std::is_same_v<T, LogicalOp>) return unsigned(LogicalOp::Or);
        if constexpr (std::is_same_v<T, Conversion>) return unsigned(Conversion::Interface);
        if constexpr (std::is_same_v<T, PointerOp>) return unsigned(PointerOp::Difference);
        if constexpr (std::is_same_v<T, WhileStmt::Test>) return unsigned(WhileStmt::Test::DoUntil);
        return unsigned(Convention::CVariadic);
    }

    // Braced initialization forces reads in wire order. Constructor arguments
    // alone would have unspecified evaluation order.
    template<class T, class... Args>
    const T& construct(Origin o, std::tuple<Args...>*) {
        auto args = std::tuple<decltype(get<std::remove_cvref_t<Args>>())...>{
            get<std::remove_cvref_t<Args>>()...};
        return std::apply([&](auto&&... values) -> const T& {
            return ctx.create<T>(std::move(o), std::forward<decltype(values)>(values)...);
        }, std::move(args));
    }
    const Module* dependency(const Symbol* owner) const {
        if (!owner || owner == &self || !dynamic_cast<const ModuleSymbol*>(owner)) return nullptr;
        for (auto& [name, dep] : deps) if (owner == &dep->symbol) return dep;
        invalid("unresolved module");
    }
    const Declaration& lookup(const Module& dep, const std::string& name) {
        for (auto d : dep.members) if (d->symbol.name == name) return *d;
        invalid("unresolved symbol " + name);
    }
    const IRNode& readNode(const std::string& tag, const Origin& o);
};

const IRNode& Reader::readNode(const std::string& tag, const Origin& o) {
    if (tag == "Self") return self;
    if (tag == "Import") {
        auto key = text();
        auto it = deps.find(key);
        if (it == deps.end()) invalid("missing import " + key);
        return it->second->symbol;
    }
    if (tag == "CFunctionRef") {
        const auto& fn = get<FunctionSymbol>();
        return ctx.create<FunctionRefExpr>(o, fn, get<FunctionType>());
    }
    if (tag == "Function" || tag == "Builtin") {
        auto builtin = tag == "Builtin" ? text() : std::string{};
        auto owner = link<Symbol>();
        auto name = text();
        auto& sig = get<FunctionType>();
        auto scope = link<LambdaScope>();
        if (auto dep = dependency(owner)) {
            auto fn = dynamic_cast<const FunctionDecl*>(&lookup(*dep, name));
            if (!fn || !fn->isPublic) invalid("unavailable function " + name);
            const auto& current = fn->function.signature;
            // Runtime generic parameters are independently allocated in the two images.
            auto same = [](const Type* a, const Type* b) {
                return a == b || (a->kind == TypeKind::Parameter && b->kind == TypeKind::Parameter);
            };
            if (fn->function.builtin != builtin || current.convention != sig.convention || !same(&current.result, &sig.result) ||
                !std::equal(current.parameters.begin(), current.parameters.end(),
                            sig.parameters.begin(), sig.parameters.end(), same))
                invalid("incompatible function " + name);
            return fn->function;
        }
        return ctx.create<FunctionSymbol>(o, name, sig, owner, scope, SymbolScope{}, builtin);
    }
#define VARIABLE(T) if (tag == #T) { \
    auto owner = link<Symbol>(); auto name = text(); auto& type = get<Type>(); auto mut = get<bool>(); \
    if (auto record = dynamic_cast<const TypeSymbol*>(owner); record && dependency(record->owner)) { \
        auto& f = ctx.definition(*record).field(name); \
        if (&type != &f.type || f.writable != mut) invalid("incompatible field " + name); \
        return f; \
    } \
    return ctx.create<T>(o, name, type, mut, owner); }
    VARIABLE(LocalSymbol)
    VARIABLE(ParameterSymbol)
    VARIABLE(FieldSymbol)
    VARIABLE(GlobalSymbol)
#undef VARIABLE
#define SYMBOL(T) if (tag == #T) { auto owner = link<Symbol>(); auto name = text(); \
    if (auto dep = dependency(owner)) return lookup(*dep, name).symbol; \
    return ctx.create<T>(o, name, owner); }
    SYMBOL(TypeSymbol)
    SYMBOL(LabelSymbol)
    SYMBOL(LambdaScope)
#undef SYMBOL
    // A generic binder is local to its signature, never a module export.
    if (tag == "TypeParameterSymbol") {
        auto owner = link<Symbol>();
        return ctx.create<TypeParameterSymbol>(o, text(), owner);
    }
#define PRIMITIVE(K) if (tag == #K) return types.primitive(TypeKind::K)
    PRIMITIVE(Void); PRIMITIVE(Bool); PRIMITIVE(String); PRIMITIVE(Dynamic); PRIMITIVE(RuntimeType);
#undef PRIMITIVE
    if (tag == "IntegerType") {
        unsigned bits = number();
        if (!bits || bits > 64) invalid("unsupported integer width");
        return types.integer(bits, get<bool>());
    }
    if (tag == "FloatType") return types.floating(number());
    if (tag == "PointerType") { auto& t = get<Type>(); return types.pointer(t, get<bool>()); }
    if (tag == "ReferenceType") { auto& t = get<Type>(); return types.reference(t, get<bool>()); }
    if (tag == "SliceType") { auto& t = get<Type>(); return types.slice(t, get<bool>()); }
    if (tag == "HeapArrayType") { auto& t = get<Type>(); return types.heapArray(t, number(8)); }
    if (tag == "ArrayType") { auto& t = get<Type>(); return types.array(t, get<Shape>()); }
    if (tag == "TupleType") return types.tuple(get<Types>());
    if (tag == "FunctionType") {
        auto args = get<Types>();
        auto& result = get<Type>();
        return types.function(std::move(args), result, get<Convention>());
    }
    if (tag == "StructType") return types.record(get<TypeSymbol>());
    if (tag == "TypeParameter") return ctx.create<TypeParameter>(o, get<TypeSymbol>());
    if (tag == "EnumType") {
        auto& s = get<TypeSymbol>();
        auto names = get<std::vector<std::string>>();
        auto& base = get<IntegerType>();
        auto values = get<Shape>();
        if (auto dep = dependency(s.owner)) {
            auto e = dynamic_cast<const EnumDecl*>(&lookup(*dep, s.name));
            if (!e || e->type.variants != names || e->type.values != values || &e->type.underlying != &base)
                invalid("incompatible enum " + s.name);
            return e->type;
        }
        return ctx.create<EnumType>(o, s, std::move(names), base, std::move(values));
    }
#define ELITE_IR_NODE(T, ...) if (tag == #T) return construct<T>(o, static_cast<decltype(fields(std::declval<const T&>()))*>(nullptr));
#include "IR/Nodes.def"
#undef ELITE_IR_NODE
    invalid("unknown node " + tag);
}
}

std::string encode(const Image& image, const Dependencies& dependencies) {
    if (!image.runtime) invalid("missing module");
    for (auto& [key, module] : dependencies)
        if (!module || &module->context != &image.runtime->context) invalid("invalid dependency " + key);
    Writer writer{image.runtime->symbol, dependencies};
    writer.write(image.imports, image.runtime, image.compileTime, image.bindings, image.nextGenerated);
    if (writer.out.size() > maxBytes) invalid("image too large");
    return std::move(writer.out);
}

std::vector<std::string> imports(std::string_view bytes) {
    return Input(bytes).dependencies();
}

Image decode(std::string_view bytes, IRContext& ctx, const ModuleSymbol& destination, const Dependencies& deps) {
    for (auto& [key, module] : deps)
        if (!module || &module->context != &ctx) invalid("invalid dependency " + key);
    Reader reader(bytes, ctx, destination, deps);
    Image image;
    image.imports = reader.dependencies();
    image.runtime = &reader.get<Module>();
    if (&image.runtime->symbol != &destination) invalid("wrong module identity");
    image.compileTime = reader.get<std::vector<const FunctionDecl*>>();
    image.bindings = reader.get<std::vector<Binding>>();
    image.nextGenerated = reader.number();
    if (!reader.bytes.empty()) invalid("trailing data");
    std::unordered_set<const Symbol*> runtime, host;
    TypeContext types(ctx);
    std::unordered_set<const Symbol*> publicFunctions;
    for (auto d : image.runtime->members) {
        if (!runtime.insert(&d->symbol).second) invalid("duplicate definition");
        if (auto record = dynamic_cast<const StructDecl*>(d)) types.define(*record);
        if (auto fn = dynamic_cast<const FunctionDecl*>(d); fn && fn->isPublic)
            publicFunctions.insert(&fn->symbol);
    }
    for (auto fn : image.compileTime) {
        if (fn->symbol.owner != &destination || !fn->body || !host.insert(&fn->symbol).second ||
            runtime.contains(&fn->symbol)) invalid("invalid compile-time definition");
        if (fn->isPublic) publicFunctions.insert(&fn->symbol);
        verify(*fn);
    }
    for (auto& b : image.bindings) {
        if (!(b.comptime ? host : runtime).contains(b.symbol)) invalid("unbound export " + b.name);
        Types args;
        for (auto& p : b.parameters) {
            if (p.fallback && &p.fallback->type != p.type) invalid("invalid default argument");
            if (!p.mode.empty() && p.mode != "ref" && p.mode != "mut ref") invalid("invalid borrow mode");
            args.push_back(p.type);
        }
        if (auto fn = dynamic_cast<const FunctionSymbol*>(b.symbol)) {
            if (b.exported && !publicFunctions.contains(fn)) invalid("private export " + b.name);
            if (args != fn->signature.parameters) invalid("incompatible parameters " + b.name);
        } else if (auto s = dynamic_cast<const TypeSymbol*>(b.symbol)) {
            const auto& record = ctx.definition(*s);
            Types fields;
            if (!record.isUnion) for (auto field : record.fields) fields.push_back(&field->type);
            if (args != fields) invalid("incompatible constructor " + b.name);
        } else invalid("invalid binding");
    }
    verify(*image.runtime);
    return image;
}
}

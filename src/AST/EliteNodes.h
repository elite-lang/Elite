#pragma once

#include "Syntax.h"

namespace Elite {
namespace AST {

class Expr : public Syntax {
public:
    explicit Expr(NodeRef n) : Syntax(std::move(n)) { requireCategory("Elite.Expr"); }
};

class Stmt : public Syntax {
public:
    explicit Stmt(NodeRef n) : Syntax(std::move(n)) { requireCategory("Elite.Stmt"); }
};

class Decl : public Stmt {
public:
    explicit Decl(NodeRef n) : Stmt(std::move(n)) { requireCategory("Elite.Decl"); }
};

class TypeExpr : public Syntax {
public:
    explicit TypeExpr(NodeRef n) : Syntax(std::move(n)) { requireCategory("Elite.TypeExpr"); }
};

namespace detail {

// Concrete kinds require exact matches. Categories remain open to DSLs.
template<class T> struct Target {
    static const char* name() { return T::kindName(); }
    static Match match() { return Match::ExactKind; }
};

#define ELITE_CATEGORY(T, ...)                                      \
    template<> struct Target<T> {                                   \
        static const char* name() { return "Elite." #T; }           \
        static Match match() { return Match::Category; }            \
        static std::vector<std::string> groups() { return {__VA_ARGS__}; } \
    };
ELITE_CATEGORY(Syntax, "Elite.Syntax")
ELITE_CATEGORY(Expr, "Elite.Expr", "Elite.Syntax")
ELITE_CATEGORY(Stmt, "Elite.Stmt", "Elite.Syntax")
ELITE_CATEGORY(Decl, "Elite.Decl", "Elite.Stmt", "Elite.Syntax")
ELITE_CATEGORY(TypeExpr, "Elite.TypeExpr", "Elite.Syntax")
#undef ELITE_CATEGORY

template<class T, Count C> struct Codec {
    static_assert(C == Count::Many || C == Count::OneOrMore, "Expected a list");
    using Data = std::vector<T>;
    static Slot encode(const Data& items) { return pack(items); }
    static Data read(const Node& n, const char* key) {
        Data items;
        for (const auto& v : n.get(key)) items.emplace_back(v.asChild());
        return items;
    }
};

template<class T> struct Codec<T, Count::Optional> {
    using Data = OptionalChild<T>;
    static Slot encode(const Data& item) { return item.slot(); }
    static Data read(const Node& n, const char* key) { return Data::read(n.get(key)); }
};

template<class T> struct Codec<T, Count::One> {
    using Data = T;
    static Slot encode(const T& item) { return {Value(item.node())}; }
    static T read(const Node& n, const char* key) { return T(n.one(key).asChild()); }
};

template<class T, Count C> struct Member : Codec<T, C> {
    static Field field(const char* key) {
        return {key, Type::Child, Target<T>::name(), C, Target<T>::match()};
    }
};

template<class T, Type Tag> struct Scalar {
    using Data = T;
    static Slot encode(const T& item) { return {Value(item)}; }
    static Field field(const char* key) {
        return {key, Tag, Tag == Type::Reference ? "Elite.Symbol" : ""};
    }
};

template<> struct Member<std::string, Count::One> : Scalar<std::string, Type::Text> {
    static Data read(const Node& n, const char* key) { return n.one(key).asText(); }
};
template<> struct Member<std::int64_t, Count::One> : Scalar<std::int64_t, Type::Integer> {
    static Data read(const Node& n, const char* key) { return n.one(key).asInteger(); }
};
template<> struct Member<Reference, Count::One> : Scalar<Reference, Type::Reference> {
    static Data read(const Node& n, const char* key) { return n.one(key).asReference(); }
};

} // namespace detail

// Expand each field list for schema, constructor parameters, storage and accessors.
#define ELITE_MEMBER(T, C) detail::Member<T, Count::C>
#define ELITE_SPEC(key, suffix, T, C) ELITE_MEMBER(T, C)::field(#key),
#define ELITE_PARAM(key, suffix, T, C) , const ELITE_MEMBER(T, C)::Data& key
#define ELITE_SLOT(key, suffix, T, C) ELITE_MEMBER(T, C)::encode(key),
#define ELITE_ACCESS(key, suffix, T, C)                                      \
    ELITE_MEMBER(T, C)::Data key() const {                                   \
        return ELITE_MEMBER(T, C)::read(*node(), #key);                      \
    }                                                                        \
    Self with##suffix(const Registry& r, const ELITE_MEMBER(T, C)::Data& v) const { \
        return Self(r.replace(*node(), #key, ELITE_MEMBER(T, C)::encode(v))); \
    }

// Apply a field tuple list to each of the four operations below.
#define ELITE_MAP1(F, A) F A
#define ELITE_MAP2(F, A, ...) F A ELITE_MAP1(F, __VA_ARGS__)
#define ELITE_MAP3(F, A, ...) F A ELITE_MAP2(F, __VA_ARGS__)
#define ELITE_MAP4(F, A, ...) F A ELITE_MAP3(F, __VA_ARGS__)
#define ELITE_MAP5(F, A, ...) F A ELITE_MAP4(F, __VA_ARGS__)
#define ELITE_PICK(_1, _2, _3, _4, _5, M, ...) M
#define ELITE_MAP(F, ...) \
    ELITE_PICK(__VA_ARGS__, ELITE_MAP5, ELITE_MAP4, ELITE_MAP3, ELITE_MAP2, ELITE_MAP1, unused)(F, __VA_ARGS__)
#define ELITE_NONE(F, ...)
#define ELITE_EMPTY(K, Base) ELITE_CLASS(K, Base, ELITE_NONE, unused)
#define ELITE_NODE(K, Base, ...) ELITE_CLASS(K, Base, ELITE_MAP, __VA_ARGS__)
#define ELITE_CLASS(K, Base, Apply, ...)                                          \
class K final : public Base {                                                \
    using Self = K;                                                          \
public:                                                                      \
    static const char* kindName() { return "Elite." #K; }                     \
    static Schema schema() {                                                 \
        return {kindName(), detail::Target<Base>::groups(), {Apply(ELITE_SPEC, __VA_ARGS__)}}; \
    }                                                                        \
    explicit K(NodeRef n) : Base(std::move(n)) {                             \
        if (!is<K>()) throw std::invalid_argument("Expected Elite." #K);      \
    }                                                                        \
    explicit K(const Registry& r Apply(ELITE_PARAM, __VA_ARGS__))                        \
        : K(r.make(kindName(), {Apply(ELITE_SLOT, __VA_ARGS__)})) {}                     \
    Apply(ELITE_ACCESS, __VA_ARGS__)                                                     \
};

#include "EliteNodes.def"
#undef ELITE_CLASS
#undef ELITE_NONE
#undef ELITE_MAP
#undef ELITE_PICK
#undef ELITE_MAP1
#undef ELITE_MAP2
#undef ELITE_MAP3
#undef ELITE_MAP4
#undef ELITE_MAP5
#undef ELITE_NODE
#undef ELITE_EMPTY
#undef ELITE_ACCESS
#undef ELITE_SLOT
#undef ELITE_PARAM
#undef ELITE_SPEC
#undef ELITE_MEMBER

inline void registerEliteNodes(Registry& r) {
    for (auto group : {"Elite.Syntax", "Elite.Expr", "Elite.Stmt", "Elite.Decl", "Elite.TypeExpr"})
        r.category(group);
#define ELITE_NODE(K, Base, ...) r.define(K::schema());
#define ELITE_EMPTY(K, Base) r.define(K::schema());
#include "EliteNodes.def"
#undef ELITE_NODE
#undef ELITE_EMPTY
}

}
}

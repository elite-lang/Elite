#pragma once
#include "Declaration.h"
#include <functional>

namespace Elite::IR {

// Structural edges only. Symbols, types and operation descriptors are metadata.
// Order follows constructor arguments, including patterns and edge cleanups.
using Visit = std::function<void(const IRNode&)>;
void forEachChild(const IRNode&, const Visit&);
enum class WalkOrder { PreOrder, PostOrder };
// Visits each occurrence, including shared nodes reached via distinct edges.
void walk(const IRNode&, const Visit&, WalkOrder = WalkOrder::PreOrder);

// Bottom-up, once per original node. Return the argument for no change.
// Replacement subtrees are not revisited. Expressions preserve type and category.
using Rewrite = std::function<const IRNode&(const IRNode&)>;
const IRNode& rewrite(IRContext&, const IRNode&, const Rewrite&);

struct TypeGuard {
    const Type* concrete = nullptr;
    bool whenTrue = false;
};
TypeGuard typeGuard(const ValueExpr& condition, const ParameterSymbol& descriptor);

// Throws invalid_argument on invalid semantic IR. Control targets are checked
// when a containing function is available.
void verify(const IRNode&);
}

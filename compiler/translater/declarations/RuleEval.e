import compiler.ir.typed.Module;
import compiler.translater.typed.Frame;
import compiler.translater.declarations.Reflection;
import compiler.translater.declarations.SemanticContext;
import compiler.translater.declarations.MetaLayout;
import std.strings;
import compiler.ast.Tree;
import compiler.ast.Catalog;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.typesystem.types.Types;
import compiler.typesystem.inference.Shapes;

// Constraints are syntax references, not precomputed booleans. Each invocation
// may use a different receiver (for example, a projected field type).

specialize RuleLocals = std.Map(String, RuleValue);
struct RuleFrame {
    let scope: Scope;
    let locals: RuleLocals;
    let test: Fn(Int, String, Bool);
    let depth: Int;
    let budget: NodeRefs;
    let specialization: String;
    let site: Int;
    let base: Int;
}

@private func invalid(f: RuleFrame, id: Int, message: String) -> RuleValue {
    reject(f.scope, id, message);
    return RuleValue("error", "", 0);
}

@private func truth(value: Bool) -> RuleValue {
    if (value) { return RuleValue("Bool", "", 1); }
    return RuleValue("Bool", "", 0);
}

@private func fieldAt(f: RuleFrame, id: Int, ty: String, index: Int, key: String) -> String {
    let s = f.scope;
    let t = s.analysis.tree;
    let layout = layoutForType(s, id, ty);
    let body = layout.body;
    let fields = astNode(t, body);
    for (let i = 0; i < fields.count; i++) {
        let field = astAt(t, body, i);
        if (i != index && (index >= 0 || declName(t, field.child) != key)) { continue; }
        return recordField(t, layout, field.child);
    }
    if (index >= 0) { reject(s, id, "Field index out of bounds"); }
    return "";
}

// The same nominal key must be used in annotations and calls.
@private func argumentIdentity(value: RuleValue) -> String {
    if (value.kind != "Int" && value.kind != "Bool" && value.kind != "String" && value.kind != "Type") { return ""; }
    return ":" + value.kind + ":" + toString(value.number) + ":" + toString(view(value.text).size()) + ":" + value.text;
}

@private func factoryResult(f: RuleFrame, fn: Int) -> RuleValue {
    let a = f.scope.analysis;
    let t = a.tree;
    let body = childOf(t, fn, "body");
    let value = expression(f, body);
    if (value.kind == "Type" && declName(t, astAt(t, body, 0).child) == "$data") {
        // Value-parameter record declarations are parsed into a factory
        // returning a synthetic local record. Reflect only the type arguments.
        let parts = makeTypeParts();
        let params = parameters(t, fn);
        for (let i = 0; i < params.size(); i++) {
            let param = params.getOr(i, 0);
            if (annotation(t, param, "type") != "Type") { continue; }
            let arg = f.locals.getOr(declName(t, param), RuleValue("", "", 0));
            parts.push(arg.text);
        }
        a.meta.arguments.put(value.text, parts);
    }
    return value;
}

// Immutable operand pairs live in the same arena as folded aggregate values.
// A negative number distinguishes a domain handle from a concrete type.
@private func domainNode(f: RuleFrame, op: String, x: RuleValue, y: RuleValue) -> RuleValue {
    let objects = f.scope.analysis.meta.objects;
    let pair = makeFolded();
    pair.put(0, x);
    pair.put(1, y);
    objects.push(pair);
    return RuleValue("Type", op, -objects.size());
}

@private func memberOf(f: RuleFrame, id: Int, domain: RuleValue, ty: String, depth: Int) -> RuleValue {
    let steps = f.budget.getOr(0, 0);
    if (depth > 256 || steps >= 100000) { return invalid(f, id, "Type domain evaluation limit"); }
    f.budget.put(0, steps+1);
    if (domain.number == 0) { return truth(domain.text == ty); }
    if (builtinDomain(domain.text)) { return truth(satisfies(domain.text, ty)); }
    let pair = f.scope.analysis.meta.objects.getOr(-domain.number-1, makeFolded());
    let left = memberOf(f, id, pair.getOr(0, RuleValue("", "", 0)), ty, depth+1);
    if (left.kind == "error") { return left; }
    if (domain.text == "~") { return truth(left.number == 0); }
    if (domain.text == "|" && left.number != 0) { return left; }
    if (domain.text != "|" && left.number == 0) { return left; }
    let right = memberOf(f, id, pair.getOr(1, RuleValue("", "", 0)), ty, depth+1);
    if (domain.text == "-" && right.kind == "Bool") { return truth(right.number == 0); }
    return right;
}

func guardsMatch(s: Scope, params: Symbols, bound: TypeArgs) -> Bool {
    let t = s.analysis.tree;
    for (let i = 0; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        if (annotation(t, param, "type") != "Type") { continue; }
        let ty = childOf(t, param, "type");
        let node = astNode(t, ty);
        if (node.count < 3) { continue; }
        let last = astAt(t, ty, node.count-1).child;
        if (kindOf(t, last) != "ValueArgument") { continue; }
        let locals = makeRuleLocals();
        for (let j = 0; j < bound.size(); j++) {
            let key = bound.keyOr(j, "");
            locals.put(key, RuleValue("Type", bound.getOr(key, ""), 0));
        }
        for (let j = 0; j < s.analysis.constants.size(); j++) {
            let decl = s.analysis.constants.getOr(j, 0);
            if (fileOf(t, decl) != fileOf(t, param)) { continue; }
            let name = declName(t, decl);
            if (!locals.contains(name) && s.analysis.meta.folded.contains(decl)) {
                locals.put(name, s.analysis.meta.folded.getOr(decl, RuleValue("", "", 0)));
            }
        }
        let frame = RuleFrame(s, locals, (n: Int, name: String) => false, 1, makeNodeRefs(), "", 0, 0);
        let expr = childOf(t, last, "expression");
        let result = expression(frame, expr);
        if (result.kind != "Bool") { reject(s, expr, "Expected compile-time Bool in where"); return false; }
        if (result.number == 0) { return false; }
    }
    return true;
}

func domainAccepts(s: Scope, id: Int, decl: Int, ty: String) -> Bool {
    let value = s.analysis.meta.folded.getOr(decl, RuleValue("", "", 0));
    if (value.kind != "Type") { reject(s, id, "Expected a Type domain"); return false; }
    let frame = RuleFrame(s, makeRuleLocals(), (n: Int, t: String) => false, 0, makeNodeRefs(), "", 0, 0);
    let result = memberOf(frame, id, value, ty, 0);
    return result.kind == "Bool" && result.number != 0;
}

// Numeric identities plus explicit leaves and one unmentioned nonnumeric
// identity partition the universe for the built-in domain algebra.
@private func emptyDomain(f: RuleFrame, id: Int, domain: RuleValue) -> RuleValue {
    let samples = makeTypeParts();
    let scalars = ["Int8", "UInt8", "Int16", "UInt16", "Int", "UInt32", "Int64", "UInt64", "Float32", "Float", ""];
    for (let i = 0; i < len(scalars); i++) { samples.push(scalars[i]); }
    let seen = makeAssigned();
    let pending = makeSymbols();
    if (domain.number == 0) { return truth(false); }
    if (!builtinDomain(domain.text)) { pending.push(-domain.number-1); }
    for (let i = 0; i < pending.size(); i++) {
        let index = pending.getOr(i, 0);
        if (seen.contains(index)) { continue; }
        seen.add(index);
        let pair = f.scope.analysis.meta.objects.getOr(index, makeFolded());
        for (let j = 0; j < 2; j++) {
            let child = pair.getOr(j, RuleValue("", "", 0));
            if (child.number == 0) { samples.push(child.text); }
            else if (!builtinDomain(child.text)) { pending.push(-child.number-1); }
        }
    }
    for (let i = 0; i < samples.size(); i++) {
        let result = memberOf(f, id, domain, samples.getOr(i, ""), 0);
        if (result.kind == "error") { return result; }
        if (result.number != 0) { return truth(false); }
    }
    return truth(true);
}

// A leading Type and optional Int parameters can be determined by later
// scalar or fixed-array operands. Never reinterpret defaults as omitted slots.
func dependentPrefix(a: Analysis, fn: Int, params: Symbols) -> Int {
    let t = a.tree;
    if (!a.names.metadata.contains(fn) || params.size() < 2 || !hasModifier(t, fn, "comptime")) { return 0; }
    let first = params.getOr(0, 0);
    if (annotation(t, first, "type") != "Type") { return 0; }
    let key = declName(t, first);
    let lengths = makeAssigned();
    let prefix = 1;
    let found = false;
    for (let i = 0; i < params.size(); i++) {
        let p = params.getOr(i, 0);
        if (childOf(t, p, "defaultValue") != 0) { return 0; }
        if (i == 0) { continue; }
        let pattern = childOf(t, p, "type");
        if (kindOf(t, pattern) == "NamedType" && textOf(t, pattern, "name") == key) {
            found = true;
        } else if (kindOf(t, pattern) == "ArrayType" && annotation(t, pattern, "element") == key) {
            let size = childOf(t, pattern, "size");
            if (kindOf(t, size) != "Identifier") { return 0; }
            let matched = false;
            for (let j = 1; j < prefix; j++) {
                if (declName(t, params.getOr(j, 0)) == textOf(t, size, "name")) {
                    lengths.add(j);
                    matched = true;
                }
            }
            if (!matched) { return 0; }
            found = true;
        } else if (!found && annotation(t, p, "type") == "Int") { prefix++; }
        else { return 0; }
    }
    if (!found || lengths.size() != prefix-1) { return 0; }
    return prefix;
}

@private func bindEvidence(f: RuleFrame, id: Int, locals: RuleLocals, key: String, value: RuleValue) -> Bool {
    let prior = locals.getOr(key, value);
    if (prior.kind != value.kind || prior.text != value.text || prior.number != value.number) {
        if (value.kind == "Type") { reject(f.scope, id, "Conflicting types for " + key); }
        else { reject(f.scope, id, "Conflicting lengths for " + key); }
        return false;
    }
    locals.put(key, value);
    return true;
}

@private func invoke(f: RuleFrame, id: Int) -> RuleValue {
    let a = f.scope.analysis;
    let t = a.tree;
    let callee = childOf(t, id, "callee");
    let name = callName(t, callee);
    let call = astNode(t, id);
    let count = call.count - 1;
    let selected = a.bindings.getOr(childOf(t, id, "callee"), 0);
    if (kindOf(t, callee) == "MemberExpr" && textOf(t, childOf(t, callee, "member"), "name") == "append") {
        let base = expression(f, childOf(t, callee, "object"));
        if (base.kind != "Fields" || count != 2) { return invalid(f, id, "Expected Fields.append(name, type)"); }
        let label = expression(f, childOf(t, id, "arguments"));
        let ty = expression(f, astGet(t, id, "arguments", 1).child);
        if (label.kind != "String" || ty.kind != "Type") { return invalid(f, id, "Invalid field descriptor"); }
        let list = a.meta.lists.getOr(base.number, makeMetaFields()).clone();
        list.push(MetaField(label.text, ty.text, true));
        a.meta.lists.push(list);
        return RuleValue("Fields", "", a.meta.lists.size()-1);
    }
    // Type annotations can evaluate calls before the surrounding body binds them.
    if (selected == 0) {
        let callees = matchingFunctions(f.scope, name);
        for (let i = 0; i < callees.size(); i++) {
            let fn = callees.getOr(i, 0);
            if (!matchesFunction(f.scope, fn, name)) { continue; }
            let formals = parameters(t, fn);
            let missing = formals.size() - count;
            if (missing < 0 || missing > dependentPrefix(a, fn, formals)) { continue; }
            if (f.depth > 0 && fileOf(t, fn) != fileOf(t, id)) { continue; }
            if (f.depth > 0 && !a.names.metadata.contains(fn)) { continue; }
            if (annotation(t, fn, "result") == "Constraint") { continue; }
            if (selected != 0) { return invalid(f, id, "Ambiguous compile-time call"); }
            selected = fn;
        }
    }
    if (selected != 0 && hasModifier(t, selected, "runtime")) {
        return invalid(f, id, "Cannot execute @runtime function at compile time: " + name);
    }
    if (f.site != 0 && selected != 0 && childOf(t, selected, "body") == 0 && (name == "semanticInt" || name == "semanticText" || name == "semanticBuild")) {
        let x = expression(f, astGet(t, id, "arguments", 0).child);
        let y = expression(f, astGet(t, id, "arguments", 1).child);
        let z = RuleValue("Int", "", 0);
        if (count == 3) { z = expression(f, astGet(t, id, "arguments", 2).child); }
        return querySemantic(a, f.site, f.base, name, x, y, z);
    }
    if (selected == 0) { selected = recordFor(f.scope, name); }
    if (kindOf(t, selected) == "StructDecl") {
        let body = childOf(t, selected, "body");
        if (astNode(t, body).count != count) { return invalid(f, id, "Wrong field count"); }
        let values = makeFolded();
        for (let i = 0; i < count; i++) {
            let field = astAt(t, body, i).child;
            let value = expression(f, astGet(t, id, "arguments", i).child);
            if (value.kind != annotation(t, field, "type")) { return invalid(f, id, "Field type mismatch"); }
            values.put(field, value);
        }
        a.meta.objects.push(values);
        return RuleValue(declName(t, selected), "record", a.meta.objects.size()-1);
    }
    if (kindOf(t, selected) == "FunctionDecl") {
        // Each invocation has independent locals and shares the step budget.
        let params = parameters(t, selected);
        let locals = makeRuleLocals();
        let used = 0;
        let identity = "";
        let prefix = dependentPrefix(a, selected, params);
        let skipped = 0;
        if (prefix > 0) {
            skipped = params.size() - count;
            if (skipped < 0 || skipped > prefix) { return invalid(f, id, "Wrong argument count"); }
        }
        for (let i = skipped; i < params.size(); i++) {
            let p = params.getOr(i, 0);
            if (annotation(t, p, "type") == "Type" && !a.names.metadata.contains(selected)) { continue; }
            let item = astGet(t, id, "arguments", used);
            if (item.child == 0) { return invalid(f, id, "Expected constant argument"); }
            let value = expression(f, item.child);
            if (value.kind == "error") { return value; }
            if (prefix > 0 && i < prefix && annotation(t, p, "type") != value.kind) {
                return invalid(f, item.child, "Invalid compile-time argument");
            }
            if (prefix > 0 && i >= prefix) {
                let pattern = childOf(t, p, "type");
                let actual = value.kind;
                if (kindOf(t, pattern) == "ArrayType") {
                    let n = fixedLength(arrayShape(actual));
                    if (arrayElement(actual) == "" || n < 0 || axes(arrayShape(actual)).size() != 1) {
                        return invalid(f, item.child, "Expected fixed array argument");
                    }
                    let key = textOf(t, childOf(t, pattern, "size"), "name");
                    if (!bindEvidence(f, item.child, locals, key, RuleValue("Int", "", n))) { return RuleValue("error", "", 0); }
                    actual = arrayElement(actual);
                }
                let key = declName(t, params.getOr(0, 0));
                if (!bindEvidence(f, item.child, locals, key, RuleValue("Type", actual, 0))) { return RuleValue("error", "", 0); }
            }
            locals.put(declName(t, p), value);
            identity = identity + argumentIdentity(value);
            used++;
        }
        let body = childOf(t, selected, "body");
        let block = astNode(t, body);
        if (count != used || block.count == 0 || f.depth >= 32) {
            return invalid(f, id, "Unsupported compile-time call");
        }
        let inner = RuleFrame(f.scope, locals, f.test, f.depth + 1, f.budget, identity, f.site, f.base);
        let result = factoryResult(inner, selected);
        if (prefix > 0 && result.kind != "error" && result.kind != annotation(t, selected, "result")) {
            return invalid(f, id, "Compile-time result type mismatch");
        }
        return result;
    }
    let arg = childOf(t, id, "arguments");
    if (selected == 0 && catalogResult(name) != "") {
        let query = makeCatalogArgs();
        for (let i = 0; i < count; i++) {
            let value = expression(f, astGet(t, id, "arguments", i).child);
            if (value.kind == "error") { return value; }
            query.push(CatalogArg(value.kind, value.text, value.number));
        }
        let result = catalogQuery(name, query);
        if (result.error != "") { return invalid(f, id, result.error); }
        return RuleValue(result.kind, result.text, result.number);
    }
    if (name == "Fn" && count > 0) {
        let parts = makeTypeParts();
        for (let i = 0; i < count; i++) {
            let part = expression(f, astGet(t, id, "arguments", i).child);
            if (part.kind != "Type") { return invalid(f, id, "Expected function signature type"); }
            parts.push(part.text);
        }
        return RuleValue("Type", appliedName(parts, "Fn"), 0);
    }
    if (name == "eval" && count == 1) { return expression(f, arg); }
    if (name == "fields" && count == 0) { return describeFields(f.scope, id, ""); }
    if (name == "typeOf" && count == 1 && a.types.contains(arg)) {
        return RuleValue("Type", a.types.getOr(arg, ""), 0);
    }
    if (name == "recordOf" && count > 0 && count % 2 == 0) {
        let fields = makeMetaFields();
        for (let i = 0; i < count; i += 2) {
            let label = expression(f, astGet(t, id, "arguments", i).child);
            let ty = expression(f, astGet(t, id, "arguments", i+1).child);
            if (label.kind != "String" || ty.kind != "Type") { return invalid(f, id, "Invalid record field"); }
            fields.push(MetaField(label.text, ty.text, true));
        }
        return generatedType(f.scope, id, fields);
    }
    let x = expression(f, arg);
    if (x.kind == "error") { return x; }
    if (name == "isEmptyType" && count == 1 && x.kind == "Type") { return emptyDomain(f, id, x); }
    if (name == "isSubsetType" && count == 2 && x.kind == "Type") {
        let upper = expression(f, astGet(t, id, "arguments", 1).child);
        if (upper.kind != "Type") { return invalid(f, id, "Expected a Type domain"); }
        return emptyDomain(f, id, domainNode(f, "-", x, upper));
    }
    if (name == "containsType" && count == 2) {
        let candidate = expression(f, astGet(t, id, "arguments", 1).child);
        if (x.kind != "Type" || candidate.kind != "Type" || candidate.number < 0) {
            return invalid(f, id, "containsType expects a domain and a concrete Type");
        }
        return memberOf(f, id, x, candidate.text, 0);
    }
    if (x.kind == "Type" && x.number < 0) { return invalid(f, id, "Expected a concrete Type"); }
    if (count == 1 && selected == 0) {
        if (name == "eval") { return x; }
        if (name == "UInt64" && x.kind == "Int") { return unsignedConstant(a, UInt64(x.number)); }
        if (name == "Float32" && x.kind == "Int") { return floatConstant(a, Float32(x.number)); }
    }
    if (name == "len" && count == 1) {
        if (x.kind == "String") { return RuleValue("Int", "", len(x.text)); }
        if (arrayElement(x.kind) != "") { return RuleValue("Int", "", a.meta.objects.getOr(x.number, makeFolded()).size()); }
    }
    if (name == "recordOf" && count == 1 && x.kind == "Fields") {
        return generatedType(f.scope, id, a.meta.lists.getOr(x.number, makeMetaFields()));
    }
    let rule = f.locals.getOr(name, RuleValue("", "", 0));
    if (rule.kind == "Constraint" && count == 1 && x.kind == "Type") {
        let test = f.test;
        return truth(test(rule.number, x.text));
    }
    if (x.kind == "Constraint" && count == 1) {
        // Only helpers defined in the predicate's module may forward rules.
        let helpers = namedFunctions(a, name);
        for (let i = 0; i < helpers.size(); i++) {
            let fn = helpers.getOr(i, 0);
            if (fileOf(t, fn) != fileOf(t, id) || declName(t, fn) != name || !hasModifier(t, fn, "comptime")) { continue; }
            let params = parameters(t, fn);
            let p = params.getOr(0, 0);
            if (params.size() != 1 || annotation(t, p, "type") != "Constraint" || annotation(t, fn, "result") != "Constraint") { continue; }
            if (f.depth >= 32) { return invalid(f, id, "Constraint recursion limit"); }
            let locals = makeRuleLocals();
            locals.put(declName(t, p), x);
            let nested = RuleFrame(f.scope, locals, f.test, f.depth + 1, f.budget, f.specialization, f.site, f.base);
            let forwarded = expression(nested, childOf(t, fn, "body"));
            if (forwarded.kind == "Constraint") { return forwarded; }
            return invalid(f, id, "Expected Constraint result");
        }
    }
    if (x.kind != "Type") { return invalid(f, id, "Expected reflected type"); }
    if (name == "fields" && count == 1) { return describeFields(f.scope, id, x.text); }
    if (name == "fieldCount" && count == 1) {
        let layout = layoutForType(f.scope, id, x.text);
        if (layout.body == 0) { return invalid(f, id, "fieldCount expects a struct type"); }
        return RuleValue("Int", "", astNode(t, layout.body).count);
    }
    if (name == "arrayOf" && count >= 2) {
        let ty = x.text;
        for (let i = count-1; i > 0; i--) {
            let dim = expression(f, astGet(t, id, "arguments", i).child);
            if (dim.kind != "Int" || dim.number < 0 || ty == "Void") { return invalid(f, id, "Invalid array length"); }
            ty = "[" + ty + ";" + toString(dim.number) + "]";
        }
        return RuleValue("Type", ty, 0);
    }
    if (count == 1) {
        let ty = x.text;
        let bits = numericWidth(ty);
        if (name == "sizeOf" || name == "alignOf") {
            let layout = metaLayout(f.scope, id, ty, -1);
            if (name == "sizeOf") { return RuleValue("Int", "", layout.size); }
            return RuleValue("Int", "", layout.alignment);
        }
        if (name == "typeName") {
            if (ty == "Int") { ty = "Int32"; }
            if (ty == "Float") { ty = "Float64"; }
            return RuleValue("String", ty, 0);
        }
        if (name == "bitWidth") {
            if (bits == 0) { return invalid(f, id, "bitWidth expects a numeric type"); }
            return RuleValue("Int", "", bits);
        }
        if (name == "isInteger") { return truth(bits > 0 && !floating(ty)); }
        if (name == "isFloat") { return truth(floating(ty)); }
        if (name == "isSigned") { return truth(bits > 0 && !floating(ty) && !unsignedInteger(ty)); }
        if (name == "isArray") { return truth(arrayElement(ty) != ""); }
        if (name == "isPointer") { return truth(pointerBase(ty) != ""); }
        if (name == "isFunction") { return truth(familyName(ty) == "Fn"); }
        if (name == "isStruct") { let layout = layoutForType(f.scope, id, ty); return truth(layout.body != 0); }
        if (name == "isUnion" || name == "isEnum") { return truth(false); }
    }
    if (name == "typeArgumentCount" || name == "typeArgument") {
        let parts = makeTypeParts();
        let family = familyName(x.text);
        if (family != "" && genericRecord(f.scope, family) > 0) {
            parts = typeParts(x.text);
        } else {
            parts = a.meta.arguments.getOr(x.text, parts);
            // Named specializations keep their arguments on the declaration.
            let record = recordFor(f.scope, x.text);
            if (kindOf(t, record) == "RecordSpecialization") {
                let spec = astNode(t, record);
                for (let i = 0; i < spec.count; i++) {
                    let item = astAt(t, record, i);
                    if (item.field == "arguments") { parts.push(typeSyntax(t, item.child)); }
                }
            }
        }
        if (name == "typeArgumentCount" && count == 1) { return RuleValue("Int", "", parts.size()); }
        if (name == "typeArgument" && count == 2) {
            let index = astGet(t, id, "arguments", 1);
            let n = expression(f, index.child);
            if (n.kind != "Int" || n.number < 0 || n.number >= parts.size()) {
                return invalid(f, id, "Type argument index out of bounds");
            }
            return RuleValue("Type", parts.getOr(n.number, ""), 0);
        }
    }
    if (count == 2 || count == 3) {
        let second = astGet(t, id, "arguments", 1);
        let y = expression(f, second.child);
        if (name == "sameType" && count == 2 && y.kind == "Type") { return truth(x.text == y.text); }
        if (name == "hasMethod" && y.kind == "String") {
            let signature = methodSignature(f.scope, x.text, y.text);
            if (count == 2) { return truth(signature != ""); }
            let third = astGet(t, id, "arguments", 2);
            let expected = expression(f, third.child);
            if (expected.kind == "Type") { return truth(signature == expected.text); }
        }
        if (name == "hasField" && y.kind == "String") {
            let field = fieldAt(f, id, x.text, -1, y.text);
            if (count == 2) { return truth(field != ""); }
            let third = astGet(t, id, "arguments", 2);
            let expected = expression(f, third.child);
            if (expected.kind == "Type") { return truth(field == expected.text); }
        }
    }
    return invalid(f, id, "Unsupported reflection call: " + name);
}

@private func arrayIndex(f: RuleFrame, id: Int, value: RuleValue) -> Int {
    let t = f.scope.analysis.tree;
    let ty = value.kind;
    let node = astNode(t, id);
    let offset = 0;
    let count = f.scope.analysis.meta.objects.getOr(value.number, makeFolded()).size();
    let dims = axes(arrayShape(ty));
    let rectangular = dims.size() > 1;
    if (rectangular && node.count != 2 && node.count-1 != dims.size()) {
        reject(f.scope, id, "Invalid array rank"); return -1;
    }
    for (let i = 0; i < node.count-1; i++) {
        let key = expression(f, astGet(t, id, "indices", i).child);
        let element = arrayElement(ty);
        if (element == "") { reject(f.scope, id, "Invalid array rank"); return -1; }
        let n = fixedLength(arrayShape(ty));
        if (rectangular) { n = fixedLength(dims.getOr(i, "")); }
        if (node.count == 2 && arrayElement(f.scope.analysis.types.getOr(id, "")) == "") { n = count; }
        if (key.kind != "Int" || key.number < 0 || key.number >= n) {
            reject(f.scope, id, "Array index out of bounds"); return -1;
        }
        offset = offset * n + key.number;
        if (!rectangular) { ty = element; }
    }
    return offset;
}

// The arena flattens array literals. A partial subscript on a nested array
// returns a snapshot of one row; rectangular linear indices remain scalar.
@private func arrayItem(f: RuleFrame, id: Int, parent: RuleValue, index: Int) -> RuleValue {
    let a = f.scope.analysis;
    let values = a.meta.objects.getOr(parent.number, makeFolded());
    let ty = a.types.getOr(id, "");
    if (index < 0) { return RuleValue("error", "", 0); }
    if (arrayElement(ty) == "") { return values.getOr(index, RuleValue("error", "", 0)); }
    let width = 1;
    let rest = ty;
    while (arrayElement(rest) != "") {
        let extent = fixedLength(arrayShape(rest));
        if (extent < 0 || Int64(width)*Int64(extent) > Int64(values.size())) {
            return invalid(f, id, "Invalid compile-time array row");
        }
        width *= extent;
        rest = arrayElement(rest);
    }
    if (width > 0 && index >= values.size()/width) { return invalid(f, id, "Array index out of bounds"); }
    let row = makeFolded();
    for (let i = 0; i < width; i++) { row.put(i, values.getOr(index*width+i, RuleValue("", "", 0))); }
    a.meta.objects.push(row);
    return RuleValue(ty, "array", a.meta.objects.size()-1);
}

@private func unsignedConstant(a: Analysis, value: UInt64) -> RuleValue {
    a.meta.unsigneds.push(value);
    return RuleValue("UInt64", "", a.meta.unsigneds.size()-1);
}

@private func floatConstant(a: Analysis, value: Float32) -> RuleValue {
    a.meta.floats.push(value);
    return RuleValue("Float32", "", a.meta.floats.size()-1);
}

// Do these operations at the source width. Widening the operands to a
// common value loses unsigned wraparound or intermediate Float32 rounding.
@private func widthOperation(f: RuleFrame, id: Int, op: String, x: RuleValue, y: RuleValue) -> RuleValue {
    let a = f.scope.analysis;
    if (x.kind == "UInt64") {
        let l = a.meta.unsigneds.getOr(x.number, UInt64(0));
        let r = a.meta.unsigneds.getOr(y.number, UInt64(0));
        if (op == "==") { return truth(l == r); }
        if (op == "!=") { return truth(l != r); }
        if (op == "<") { return truth(l < r); }
        if (op == ">") { return truth(l > r); }
        if (op == "<=") { return truth(l <= r); }
        if (op == ">=") { return truth(l >= r); }
        if (op == "+") { return unsignedConstant(a, l+r); }
        if (op == "-") { return unsignedConstant(a, l-r); }
        if (op == "*") { return unsignedConstant(a, l*r); }
        if ((op == "/" || op == "%") && r == UInt64(0)) { return invalid(f, id, "Compile-time evaluation: division by zero"); }
        if (op == "/") { return unsignedConstant(a, l/r); }
        if (op == "%") { return unsignedConstant(a, l%r); }
        if (op == "&") { return unsignedConstant(a, l & r); }
        if (op == "|") { return unsignedConstant(a, l | r); }
        if (op == "^") { return unsignedConstant(a, l ^ r); }
        if ((op == "<<" || op == ">>") && r >= UInt64(64)) { return invalid(f, id, "Invalid shift count"); }
        if (op == "<<") { return unsignedConstant(a, l << r); }
        if (op == ">>") { return unsignedConstant(a, l >> r); }
    } else {
        let l = a.meta.floats.getOr(x.number, Float32(0));
        let r = a.meta.floats.getOr(y.number, Float32(0));
        if (op == "==") { return truth(l == r); }
        if (op == "!=") { return truth(l != r); }
        if (op == "<") { return truth(l < r); }
        if (op == ">") { return truth(l > r); }
        if (op == "<=") { return truth(l <= r); }
        if (op == ">=") { return truth(l >= r); }
        if (op == "+") { return floatConstant(a, l+r); }
        if (op == "-") { return floatConstant(a, l-r); }
        if (op == "*") { return floatConstant(a, l*r); }
        if (op == "/") { return floatConstant(a, l/r); }
    }
    return invalid(f, id, "Unsupported constant operator: " + op);
}

@private func arithmetic(f: RuleFrame, id: Int, op: String, x: RuleValue, y: RuleValue) -> RuleValue {
    if ((op == "/" || op == "%") && y.number == 0) {
        return invalid(f, id, "Compile-time evaluation: division by zero");
    }
    if (op == "+") { return RuleValue("Int", "", x.number + y.number); }
    if (op == "-") { return RuleValue("Int", "", x.number - y.number); }
    if (op == "*") { return RuleValue("Int", "", x.number * y.number); }
    if (op == "&") { return RuleValue("Int", "", x.number & y.number); }
    if (op == "|") { return RuleValue("Int", "", x.number | y.number); }
    if (op == "^") { return RuleValue("Int", "", x.number ^ y.number); }
    if (op == "<<" || op == ">>") {
        if (y.number < 0 || y.number >= 32) { return invalid(f, id, "Invalid shift count"); }
        if (op == "<<") { return RuleValue("Int", "", x.number << y.number); }
        return RuleValue("Int", "", x.number >> y.number);
    }
    if (op == "/" || op == "%") {
        if (x.number == -2147483647 - 1 && y.number == -1) { return invalid(f, id, "Integer division overflow"); }
        if (op == "/") { return RuleValue("Int", "", x.number / y.number); }
        return RuleValue("Int", "", x.number % y.number);
    }
    return invalid(f, id, "Unsupported compile-time operator: " + op);
}

// The subject and each selected arm share the evaluator's existing step
// budget. An unselected arm must never run, even for constant expressions.
// A single runtime body can use a static layout if every direct call
// supplies the same compile-time integer. Do not choose a layout for
// ambiguous names, escaping functions or different specializations.
@private func sharedIntegerArgument(a: Analysis, param: Int) -> RuleValue {
    let t = a.tree;
    let unknown = RuleValue("", "", 0);
    let owner = 0;
    let index = 0;
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        let params = parameters(t, fn);
        for (let j = 0; j < params.size(); j++) {
            if (params.getOr(j, 0) == param) { owner = fn; index = j; }
        }
    }
    if (owner == 0) { return unknown; }
    let name = declName(t, owner);
    let pending = a.constants.clone();
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (fn != owner && declName(t, fn) == name) { return unknown; }
        pending.push(fn);
    }
    let result = unknown;
    while (pending.size() > 0) {
        let last = pending.size()-1;
        let site = pending.getOr(last, 0);
        pending.removeAt(last);
        let node = astNode(t, site);
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, site, i);
            if (item.tag != "Child") { continue; }
            if (kindOf(t, item.child) != "Identifier" || textOf(t, item.child, "name") != name) {
                pending.push(item.child);
                continue;
            }
            if (site == owner && item.field == "name") { continue; }
            if (node.kind != "CallExpr" || item.field != "callee" || fileOf(t, site) != fileOf(t, owner)) {
                return unknown;
            }
            let arg = demandArgument(t, site, param, index);
            let n = constantInt(t, arg, a.bindings, a.types);
            if (!n.ok || (result.kind != "" && n.value != result.number)) { return unknown; }
            result = RuleValue("Int", "", n.value);
        }
    }
    return result;
}

@private func enumConstant(f: RuleFrame, id: Int) -> RuleValue {
    let t = f.scope.analysis.tree;
    let a = f.scope.analysis;
    let object = childOf(t, id, "object");
    if (kindOf(t, object) != "Identifier") { return RuleValue("", "", 0); }
    let member = textOf(t, childOf(t, id, "member"), "name");
    let bound = a.bindings.getOr(id, 0);
    if (bound == 0) { bound = a.bindings.getOr(childOf(t, id, "member"), 0); }
    if (bound != 0 && kindOf(t, bound) == "EnumCase" && a.names.numbers.contains(bound)) {
        let ty = a.types.getOr(id, "");
        if (ty == "") { ty = "Int"; }
        return RuleValue(ty, "", Int(a.names.numbers.getOr(bound, Int64(0))));
    }
    let family = textOf(t, object, "name");
    let record = 0;
    for (let i = 0; i < a.records.size(); i++) {
        let decl = a.records.getOr(i, 0);
        if (kindOf(t, decl) == "EnumDecl" && declName(t, decl) == family && visibleDecl(f.scope, decl)) {
            record = decl;
            break;
        }
    }
    if (record == 0) {
        if ((family == "Platform" && (member == "Linux" || member == "Windows" || member == "MacOS")) ||
            (family == "Arch" && (member == "X86_64" || member == "X86" || member == "ARM" || member == "ARM64" || member == "RV32" || member == "RV64")) ||
            (family == "BuildMode" && (member == "Debug" || member == "Release")) ||
            (family == "ABI" && (member == "SysV" || member == "MSVC" || member == "Darwin" || member == "GNU" || member == "Musl" || member == "EABI")) ||
            (family == "Endian" && (member == "Little" || member == "Big"))) {
            return RuleValue(family, member, 0);
        }
        return RuleValue("", "", 0);
    }
    let previous = Int64(0);
    let first = true;
    let node = astNode(t, record);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, record, i);
        if (item.field != "variants") { continue; }
        let variant = item.child;
        let value = Int64(0);
        let init = childOf(t, variant, "initializer");
        if (init == 0) {
            if (!first) { value = previous + Int64(1); }
        } else {
            let negative = kindOf(t, init) == "UnaryExpr" && textOf(t, init, "op") == "-";
            if (negative) { init = childOf(t, init, "operand"); }
            if (kindOf(t, init) != "IntLiteral") { return RuleValue("", "", 0); }
            value = astGet(t, init, "value").number;
            if (negative) { value = -value; }
        }
        if (declName(t, variant) == member) {
            return RuleValue(family, "", Int(value));
        }
        previous = value;
        first = false;
    }
    return RuleValue("", "", 0);
}

// These operations need lexical bindings, a layout, or a live type-domain
// query. Their operands may be syntax references (e.g. unevaluated typeOf).
@private func intrinsic(f: RuleFrame, v: Value, input: RuleValue) -> RuleValue {
    let id = v.source;
    let t = f.scope.analysis.tree;
    let kind = v.op[5:];
    let a = f.scope.analysis;
    let steps = f.budget.getOr(0, 0);
    if (steps >= 100000) { return invalid(f, id, "Compile-time evaluation limit exceeded"); }
    f.budget.put(0, steps+1);
    if (kind == "MemberExpr") {
        let variant = a.bindings.getOr(id, 0);
        if (kindOf(t, variant) == "EnumCase") {
            // Keep the declaration identity so a 64-bit discriminant never
            // needs to fit into the evaluator's Int slot.
            return RuleValue(a.types.getOr(id, ""), "enum", variant);
        }
    }
    if (kind == "CallExpr" && a.names.numbers.contains(id)) {
        return RuleValue(a.types.getOr(id, ""), "", Int(a.names.numbers.getOr(id, Int64(0))));
    }
    if (kind == "Identifier") {
        let name = textOf(t, id, "name");
        if (f.locals.contains(name)) { return f.locals.getOr(name, RuleValue("", "", 0)); }
        let decl = a.bindings.getOr(id, 0);
        if (decl == 0 && f.depth == 0) { decl = constantDecl(f.scope, name); }
        if (a.meta.folded.contains(decl)) { return a.meta.folded.getOr(decl, RuleValue("", "", 0)); }
        if (kindOf(t, decl) == "Parameter" && hasModifier(t, decl, "comptime") && annotation(t, decl, "type") == "Int") {
            let shared = sharedIntegerArgument(a, decl);
            if (shared.kind == "Int") { return shared; }
        }
        if (kindOf(t, decl) == "ConstDecl" && f.depth < 32) {
            // Evaluate the initializer in its lexical scope, without importing
            // equally named arguments from the caller's frame.
            let inner = RuleFrame(f.scope, makeRuleLocals(), f.test, f.depth+1, f.budget, "", f.site, f.base);
            let value = expression(inner, childOf(t, decl, "initializer"));
            if (value.kind != "error") { a.meta.folded.put(decl, value); }
            return value;
        }
        if (decl != 0) { return invalid(f, id, "Compile-time evaluation: cannot access runtime storage"); }
        let ty = substitute(f.scope, canonicalType(name));
        if (knownType(f.scope, ty)) { return RuleValue("Type", ty, 0); }
        if (builtinDomain(name)) { return RuleValue("Type", name, -1); }
        return invalid(f, id, "Compile-time evaluation: cannot access runtime storage");
    }
    if (kind == "ListNode") {
        let node = astNode(t, id);
        let values = makeFolded();
        let element = "";
        for (let i = 0; i < node.count; i++) {
            let value = expression(f, astAt(t, id, i).child);
            if (value.kind == "error") { return value; }
            if (element != "" && element != value.kind) { return invalid(f, id, "Array element type mismatch"); }
            element = value.kind;
            if (arrayElement(element) == "") { values.put(values.size(), value); }
            else {
                let row = a.meta.objects.getOr(value.number, makeFolded());
                for (let j = 0; j < row.size(); j++) { values.put(values.size(), row.getOr(j, RuleValue("", "", 0))); }
            }
        }
        a.meta.objects.push(values);
        let ty = "[" + element + ";" + toString(node.count) + "]";
        let checked = a.types.getOr(id, "");
        if (axes(arrayShape(checked)).size() > 1 && fixedLength(arrayShape(checked)) == values.size()) {
            ty = checked;
        }
        return RuleValue(ty, "array", a.meta.objects.size()-1);
    }
    if (kind == "CallExpr") { return invoke(f, id); }
    if (kind == "SliceExpr") {
        let source = input;
        if (source.kind != "String") { return invalid(f, id, "Expected a compile-time string"); }
        let lower = childOf(t, id, "lower");
        let upper = childOf(t, id, "upper");
        let lo = RuleValue("Int", "", 0);
        let hi = RuleValue("Int", "", len(source.text));
        if (lower != 0) { lo = expression(f, lower); }
        if (upper != 0) { hi = expression(f, upper); }
        if (lo.kind != "Int" || hi.kind != "Int" || lo.number < 0 || lo.number > hi.number || hi.number > len(source.text)) {
            return invalid(f, id, "Compile-time string range out of bounds");
        }
        return RuleValue("String", source.text[lo.number:hi.number], 0);
    }
    let prefix = kind == "UnaryExpr" && (textOf(t, id, "op") == "++" || textOf(t, id, "op") == "--");
    if (kind == "AssignExpr" || kind == "PostfixExpr" || prefix) {
        let target = childOf(t, id, "target");
        if (kind != "AssignExpr") { target = childOf(t, id, "operand"); }
        let path = makeSymbols();
        let root = target;
        while (kindOf(t, root) == "IndexExpr" || kindOf(t, root) == "MemberExpr") {
            path.push(root);
            root = childOf(t, root, "object");
        }
        let name = textOf(t, root, "name");
        let old = f.locals.getOr(name, RuleValue("", "", 0));
        let chain = makeFolded();
        let keys = makeSymbols();
        for (let i = path.size()-1; i >= 0; i--) {
            let site = path.getOr(i, 0);
            let key = a.bindings.getOr(childOf(t, site, "member"), 0);
            if (kindOf(t, site) == "IndexExpr") { key = arrayIndex(f, site, old); }
            let values = a.meta.objects.getOr(old.number, makeFolded());
            if (!values.contains(key)) { return invalid(f, site, "Invalid compile-time place"); }
            chain.put(keys.size(), old);
            keys.push(key);
            if (kindOf(t, site) == "IndexExpr") { old = arrayItem(f, site, old, key); }
            else { old = values.getOr(key, RuleValue("", "", 0)); }
        }
        let op = textOf(t, id, "op");
        if (old.kind == "") { return invalid(f, id, "Unknown compile-time local: " + name); }
        let value = RuleValue("Int", "", 1);
        if (kind == "AssignExpr") { value = expression(f, childOf(t, id, "value")); }
        if (old.kind != value.kind) { return invalid(f, id, "Compile-time assignment mismatch"); }
        if (op != "=") {
            if (old.kind != "Int") { return invalid(f, id, "Expected Int"); }
            if (op == "++") { value = arithmetic(f, id, "+", old, value); }
            else if (op == "--") { value = arithmetic(f, id, "-", old, value); }
            else if (endsWith(op, "=")) { value = arithmetic(f, id, op[0:view(op).size()-1], old, value); }
            else { return invalid(f, id, "Unsupported compile-time assignment"); }
            if (value.kind == "error") { return value; }
        }
        // Immutable aggregate snapshots preserve value semantics on copies.
        let updated = value;
        for (let i = keys.size()-1; i >= 0; i--) {
            let parent = chain.getOr(i, RuleValue("", "", 0));
            let copy = a.meta.objects.getOr(parent.number, makeFolded()).clone();
            let index = keys.getOr(i, 0);
            if (arrayElement(parent.kind) != "" && arrayElement(updated.kind) != "") {
                let row = a.meta.objects.getOr(updated.number, makeFolded());
                for (let j = 0; j < row.size(); j++) {
                    copy.put(index*row.size()+j, row.getOr(j, RuleValue("", "", 0)));
                }
            } else { copy.put(index, updated); }
            a.meta.objects.push(copy);
            updated = RuleValue(parent.kind, parent.text, a.meta.objects.size()-1);
        }
        f.locals.put(name, updated);
        if (kind == "PostfixExpr") { return old; }
        return value;
    }
    if (kind == "IndexExpr") {
        let fields = input;
        if (arrayElement(fields.kind) != "") {
            let index = arrayIndex(f, id, fields);
            return arrayItem(f, id, fields, index);
        }
        let index = expression(f, childOf(t, id, "indices"));
        if (fields.kind == "Fields" && index.kind == "Int") {
            let list = a.meta.lists.getOr(fields.number, makeMetaFields());
            if (index.number < 0 || index.number >= list.size()) { return invalid(f, id, "Field index out of bounds"); }
            return RuleValue("Field", toString(fields.number), index.number);
        }
    }
    if (kind == "MemberExpr") {
        let folded = enumConstant(f, id);
        if (folded.kind != "") { return folded; }
        let base = expression(f, childOf(t, id, "object"));
        let key = textOf(t, childOf(t, id, "member"), "name");
        if (base.text == "record" && recordFor(f.scope, base.kind) != 0) {
            let values = a.meta.objects.getOr(base.number, makeFolded());
            for (let i = 0; i < values.size(); i++) {
                let field = values.keyOr(i, 0);
                if (declName(t, field) == key) { return values.getOr(field, RuleValue("", "", 0)); }
            }
        }
        if (base.text == "array" && key == "length") {
            let n = parseInt(axes(arrayShape(base.kind)).getOr(0, ""));
            if (n.ok) { return RuleValue("Int", "", n.value); }
        }
        if (base.kind == "Fields" && key == "length") {
            return RuleValue("Int", "", a.meta.lists.getOr(base.number, makeMetaFields()).size());
        }
        if (base.kind == "Field") {
            let list = parseInt(base.text).value;
            let field = a.meta.lists.getOr(list, makeMetaFields()).getOr(base.number, MetaField("", "", false));
            if (key == "type") { return RuleValue("Type", field.ty, 0); }
            if (key == "name") { return RuleValue("String", field.name, 0); }
            if (key == "writable") { return truth(field.writable); }
            if (key == "offset") {
                let owner = a.meta.owners.getOr(list, "");
                if (owner == "") { return invalid(f, id, "Field offset requires a record layout"); }
                return RuleValue("Int", "", metaLayout(f.scope, id, owner, base.number).offset);
            }
        }
    }
    return invalid(f, id, "Unsupported predicate expression: " + kind);
}

// Resolve inside the current call and iteration. Never cache dependent
// annotations on the shared source nodes of a generator.
@private func localFieldType(f: RuleFrame, id: Int) -> String {
    let t = f.scope.analysis.tree;
    if (kindOf(t, id) == "ArrayType") {
        let element = localFieldType(f, childOf(t, id, "element"));
        let count = expression(f, childOf(t, id, "size"));
        if (element == "" || count.kind != "Int" || count.number < 0) { return ""; }
        return "[" + element + ";" + toString(count.number) + "]";
    }
    let name = typeSyntax(t, id);
    if (f.locals.contains(name)) {
        let value = f.locals.getOr(name, RuleValue("", "", 0));
        if (value.kind == "Type") { return value.text; }
        return "";
    }
    if (knownType(f.scope, name)) { return name; }
    return "";
}

@private func localRecord(f: RuleFrame, id: Int) -> RuleValue {
    let t = f.scope.analysis.tree;
    let body = childOf(t, id, "body");
    let fields = makeMetaFields();
    let block = astNode(t, body);
    for (let i = 0; i < block.count; i++) {
        let member = astAt(t, body, i).child;
        if (kindOf(t, member) != "VarDecl") {
            return invalid(f, member, "Expected a plain generated record field");
        }
        let ty = localFieldType(f, childOf(t, member, "type"));
        if (ty == "") { return invalid(f, member, "Invalid generated field type"); }
        let init = childOf(t, member, "initializer");
        if (init != 0) {
            if (!endsWith(kindOf(t, init), "Literal") || expression(f, init).kind != ty) {
                return invalid(f, init, "Expected matching literal field default");
            }
            noteType(f.scope.analysis, init, ty);
        }
        fields.push(MetaField(declName(t, member), ty, true));
    }
    return generatedType(f.scope, id, fields, id, f.specialization);
}

// Metadata functions run before runtime types have been laid out. Their IR
// uses a tagged descriptor type, Bool for tests, and Void for effects.
@private func metaEmit(m: TypedModule, site: Int, op: String, args: IRIds, ty: Int = 1) -> Int {
    m.values.push(Value(op, ty, site, 0, 0, 0, args));
    return m.values.size();
}

@private func metaScope(m: TypedModule, site: Int, inner: Int) -> Int {
    let args = makeIRIds();
    args.push(metaEmit(m, site, "meta.enter", makeIRIds(), 3));
    args.push(inner);
    args.push(metaEmit(m, site, "meta.leave", makeIRIds(), 3));
    return metaEmit(m, site, "scope", args, 3);
}

@private func lowerRule(t: AstTree, m: TypedModule, id: Int) -> Int {
    let node = astNode(t, id);
    let kind = node.kind;
    let args = makeIRIds();
    if (kind == "Block") {
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.tag == "Child") { args.push(lowerRule(t, m, item.child)); }
        }
        return metaScope(m, id, metaEmit(m, id, "block", args, 3));
    }
    if (kind == "ReturnStmt") {
        args.push(lowerRule(t, m, childOf(t, id, "value")));
        return metaEmit(m, id, "return", args, 3);
    }
    if (kind == "BreakStmt" || kind == "ContinueStmt") { return metaEmit(m, id, kind, args, 3); }
    if (kind == "ExprStmt") { return lowerRule(t, m, childOf(t, id, "expression")); }
    if (kind == "VarDecl" || kind == "ConstDecl") {
        args.push(lowerRule(t, m, childOf(t, id, "initializer")));
        return metaEmit(m, id, "meta.bind", args, 3);
    }
    if (kind == "StructDecl") { return metaEmit(m, id, "meta.record", args, 3); }
    if (kind == "IfStmt" || kind == "IfExpr") {
        args.push(lowerRule(t, m, childOf(t, id, "condition")));
        if (kind == "IfExpr") {
            args.push(lowerRule(t, m, childOf(t, id, "thenValue")));
            args.push(lowerRule(t, m, childOf(t, id, "elseValue")));
            return metaEmit(m, id, "select", args);
        }
        args.push(lowerRule(t, m, childOf(t, id, "thenBranch")));
        let other = childOf(t, id, "elseBranch");
        if (other != 0) { args.push(lowerRule(t, m, other)); }
        return metaEmit(m, id, kind, args, 3);
    }
    if (kind == "MatchStmt" || kind == "MatchExpr") {
        args.push(lowerRule(t, m, childOf(t, id, "subject")));
        for (let i = 0; i < node.count; i++) {
            let arm = astAt(t, id, i);
            if (arm.field != "arms") { continue; }
            let pattern = childOf(t, arm.child, "pattern");
            let wild = kindOf(t, pattern) == "Identifier" && textOf(t, pattern, "name") == "_";
            if (!wild) { args.push(lowerRule(t, m, pattern)); }
            let result = childOf(t, arm.child, "result");
            if (kind == "MatchStmt") { result = childOf(t, arm.child, "body"); }
            args.push(lowerRule(t, m, result));
            if (wild) { break; }
        }
        if (args.size() % 2 != 0) { args.push(metaEmit(m, id, "meta.unmatched", makeIRIds())); }
        if (kind == "MatchStmt") { return metaEmit(m, id, "match", args, 3); }
        return metaEmit(m, id, "match", args);
    }
    if (kind == "ForEachStmt") {
        let pack = makeIRIds();
        pack.push(lowerRule(t, m, childOf(t, id, "iterable")));
        args.push(metaEmit(m, id, "meta.pack", pack, 3));
        args.push(metaEmit(m, id, "meta.next", makeIRIds(), 2));
        args.push(lowerRule(t, m, childOf(t, id, "body")));
        args.push(metaEmit(m, id, "block", makeIRIds(), 3));
        return metaScope(m, id, metaEmit(m, id, "ForStmt", args, 3));
    }
    if (kind == "ForStmt" || kind == "WhileStmt" || kind == "DoWhileStmt" || kind == "DoUntilStmt") {
        let post = kind == "DoWhileStmt" || kind == "DoUntilStmt";
        if (kind == "ForStmt") { args.push(lowerRule(t, m, childOf(t, id, "init"))); }
        let test = lowerRule(t, m, childOf(t, id, "condition"));
        if (!post) { args.push(test); }
        args.push(lowerRule(t, m, childOf(t, id, "body")));
        if (post) { args.push(test); }
        if (kind == "ForStmt") { args.push(lowerRule(t, m, childOf(t, id, "step"))); }
        let loop = metaEmit(m, id, kind, args, 3);
        if (kind == "ForStmt") { return metaScope(m, id, loop); }
        return loop;
    }
    if (kind == "BlockExpr") { return lowerRule(t, m, childOf(t, id, "result")); }
    if (kind == "BinaryExpr") {
        let token = textOf(t, id, "op");
        args.push(lowerRule(t, m, childOf(t, id, "left")));
        if (token == "||") { args.push(metaEmit(m, id, "meta.true", makeIRIds(), 2)); }
        args.push(lowerRule(t, m, childOf(t, id, "right")));
        if (token == "&&") { args.push(metaEmit(m, id, "meta.false", makeIRIds(), 2)); }
        if (token == "&&" || token == "||") { return metaEmit(m, id, "select", args, 2); }
        return metaEmit(m, id, "meta.binary", args);
    }
    if (kind == "UnaryExpr" && textOf(t, id, "op") != "++" && textOf(t, id, "op") != "--") {
        args.push(lowerRule(t, m, childOf(t, id, "operand")));
        return metaEmit(m, id, "meta.unary", args);
    }
    if (kind == "StringLiteral") {
        m.strings.push(textOf(t, id, "value"));
        m.values.push(Value("string", 5, id, 0, 0, Int64(m.strings.size()-1), args));
        return m.values.size();
    }
    if (kind == "IntLiteral" || kind == "BoolLiteral") {
        let value = astGet(t, id, "value");
        let ty = 4;
        if (kind == "BoolLiteral") { ty = 2; }
        if (fitsLiteral(value.number, "Int")) {
            m.values.push(Value("literal", ty, id, 0, 0, value.number, args));
            return m.values.size();
        }
    }
    if (kind == "IndexExpr" || kind == "SliceExpr") {
        args.push(lowerRule(t, m, childOf(t, id, "object")));
    }
    // Calls and enum projections may inspect an operand without evaluating
    // it. Keep the original site for binding and the reflection protocol.
    return metaEmit(m, id, "meta." + kind, args);
}

// Allocate typed slots for a partially initialized compile-time aggregate.
// Definite assignment checks each read before the interpreter runs.
@private func emptyStorage(f: RuleFrame, site: Int, ty: String, depth: Int) -> RuleValue {
    let a = f.scope.analysis;
    let t = a.tree;
    if (depth > 32) { return invalid(f, site, "Aggregate nesting limit"); }
    if (scalarType(ty)) { return RuleValue(ty, "", 0); }
    let values = makeFolded();
    let count = trackedLength(ty);
    if (count > 0) {
        let item = emptyStorage(f, site, arrayElement(ty), depth + 1);
        for (let i = 0; i < count; i++) { values.put(i, item); }
        a.meta.objects.push(values);
        return RuleValue(ty, "array", a.meta.objects.size()-1);
    }
    let record = recordFor(f.scope, ty);
    if (kindOf(t, record) != "StructDecl") { return invalid(f, site, "Unsupported compile-time storage"); }
    let body = childOf(t, record, "body");
    let fields = astNode(t, body);
    for (let i = 0; i < fields.count; i++) {
        let field = astAt(t, body, i).child;
        values.put(field, emptyStorage(f, site, annotation(t, field, "type"), depth + 1));
    }
    a.meta.objects.push(values);
    return RuleValue(ty, "record", a.meta.objects.size()-1);
}

specialize RuleScopes = std.SharedVector(RuleLocals);

@private func ruleOperation(f: RuleFrame, scopes: RuleScopes, v: Value, x: RuleValue, y: RuleValue) -> RuleValue {
    let id = v.source;
    let t = f.scope.analysis.tree;
    let empty = RuleValue("", "", 0);
    if (v.op == "meta.enter") { scopes.push(makeRuleLocals()); return empty; }
    if (v.op == "meta.leave") {
        let saved = scopes.getOr(scopes.size()-1, makeRuleLocals());
        for (let i = 0; i < saved.size(); i++) {
            let key = saved.keyOr(i, "");
            if (key == "$pack" || key == "$index") { continue; }
            let prior = saved.getOr(key, empty);
            if (prior.kind == "") { f.locals.erase(key); }
            else { f.locals.put(key, prior); }
        }
        scopes.removeAt(scopes.size()-1);
        return empty;
    }
    if (v.op == "meta.unmatched") { return invalid(f, id, "No matching compile-time pattern"); }
    if (v.op == "meta.true" || v.op == "meta.false") { return truth(v.op == "meta.true"); }
    if (v.op == "meta.bind" || v.op == "meta.record" || v.op == "meta.pack") {
        let key = declName(t, id);
        let saved = scopes.getOr(scopes.size()-1, makeRuleLocals());
        if (!saved.contains(key)) { saved.put(key, f.locals.getOr(key, empty)); }
        let value = x;
        if (v.op == "meta.pack") {
            if (x.kind != "Constraint[]") { return invalid(f, id, "Expected constraint list"); }
            let owner = f.scope.analysis.rules.getOr(x.number, ReflectedRule("", 0));
            let params = parameters(t, owner.fn);
            saved.put("$pack", x);
            saved.put("$index", RuleValue("Int", "", params.size()-1));
            return empty;
        }
        if (v.op == "meta.record") { value = localRecord(f, id); }
        else {
            let ty = annotation(t, id, "type");
            if (childOf(t, id, "initializer") == 0) { value = emptyStorage(f, id, ty, 0); }
            // The evaluator stores rectangular literals as nested rows in a flat arena.
            if (ty != value.kind && value.text == "array" && kindOf(t, childOf(t, id, "type")) == "RectArrayType") {
                let dims = axes(arrayShape(ty));
                ty = arrayElement(ty);
                for (let i = dims.size()-1; i >= 0; i--) {
                    ty = "[" + ty + ";" + dims.getOr(i, "") + "]";
                }
            }
            if (ty != "" && ty != value.kind) { return invalid(f, id, "Predicate initializer mismatch"); }

        }
        f.locals.put(key, value);
        return empty;
    }
    if (v.op == "meta.next") {
        let saved = scopes.getOr(scopes.size()-1, makeRuleLocals());
        let pack = saved.getOr("$pack", empty);
        let idx = saved.getOr("$index", empty);
        let node = astNode(t, pack.number);
        if (idx.number >= node.count) { return truth(false); }
        let item = astAt(t, pack.number, idx.number);
        saved.put("$index", RuleValue("Int", "", idx.number + 1));
        f.locals.put(declName(t, id), RuleValue("Constraint", "", item.child));
        return truth(true);
    }
    if (v.op == "meta.unary") {
        let op = textOf(t, id, "op");
        if (op == "~" && x.kind == "Type") { return domainNode(f, op, x, x); }
        if (op == "!" && x.kind == "Bool") { return truth(x.number == 0); }
        if (op == "-" && x.kind == "Int") { return RuleValue("Int", "", -x.number); }
        return invalid(f, id, "Unsupported predicate unary operator");
    }
    if (v.op == "meta.binary") {
        let op = textOf(t, id, "op");
        if (x.kind == "Type" && y.kind == "Type" && (op == "&" || op == "|" || op == "-")) {
            return domainNode(f, op, x, y);
        }
        if (x.kind == "String" && y.kind == "String" && op == "+") { return RuleValue("String", x.text + y.text, 0); }
        if ((x.kind == "UInt64" || x.kind == "Float32") && x.kind == y.kind) {
            return widthOperation(f, id, op, x, y);
        }
        if (x.kind == "Int" && y.kind == "Int") {
            if (op == "<") { return truth(x.number < y.number); }
            if (op == ">") { return truth(x.number > y.number); }
            if (op == "<=") { return truth(x.number <= y.number); }
            if (op == ">=") { return truth(x.number >= y.number); }
            if (op != "==" && op != "!=") { return arithmetic(f, id, op, x, y); }
        }
        if (x.kind == y.kind && (op == "==" || op == "!=")) {
            return truth((x.text == y.text && x.number == y.number) == (op == "=="));
        }

        return invalid(f, id, "Unsupported predicate binary operator");
    }
    return intrinsic(f, v, x);
}

@private func expression(f: RuleFrame, id: Int) -> RuleValue {
    let m = typedModule();
    m.types.push(TypeInfo("meta", "RuleValue", 0, 0, 0, makeIRFields()));
    m.types.push(TypeInfo("scalar", "Bool", 0, 0, 0, makeIRFields()));
    m.types.push(TypeInfo("scalar", "Void", 0, 0, 0, makeIRFields()));
    m.types.push(TypeInfo("scalar", "Int", 0, 0, 0, makeIRFields()));
    m.types.push(TypeInfo("scalar", "String", 0, 0, 0, makeIRFields()));
    let root = lowerRule(f.scope.analysis.tree, m, id);
    let scopes = makeRuleScopes();
    return runMetadata(f.scope.analysis, m, root, (v: Value, x: RuleValue, y: RuleValue) => ruleOperation(f, scopes, v, x, y));
}

func runRule(s: Scope, id: Int, fn: Int, ty: String, test: Fn(Int, String, Bool)) -> Bool {
    let t = s.analysis.tree;
    let params = parameters(t, fn);
    let locals = makeRuleLocals();
    locals.put(declName(t, params.getOr(0, 0)), RuleValue("Type", ty, 0));
    for (let i = 1; i < params.size(); i++) {
        let p = params.getOr(i, 0);
        let arg = astAt(t, id, i);
        let kind = annotation(t, p, "type");
        let text = textOf(t, arg.child, "name");
        let index = arg.child;
        if (kind == "Type") { text = canonicalType(text); }
        if (kind == "Constraint[]") { index = id; }
        locals.put(declName(t, p), RuleValue(kind, text, index));
    }
    let frame = RuleFrame(s, locals, test, 0, makeNodeRefs(), "", 0, 0);
    let result = expression(frame, childOf(t, fn, "body"));
    if (result.kind != "Bool") { reject(s, id, "Expected Bool from type predicate"); return false; }
    return result.number != 0;
}

func evaluateConstant(s: Scope, id: Int) -> RuleValue {
    let frame = RuleFrame(s, makeRuleLocals(), (n: Int, ty: String) => false, 0, makeNodeRefs(), "", 0, 0);
    return expression(frame, id);
}

func evaluateFunction(s: Scope, fn: Int, first: Int, second: Int, hasSecond: Bool) -> RuleValue {
    let t = s.analysis.tree;
    let params = parameters(t, fn);
    let locals = makeRuleLocals();
    if (params.size() > 0) { locals.put(declName(t, params.getOr(0, 0)), RuleValue("Int", "", first)); }
    if (hasSecond && params.size() > 1) { locals.put(declName(t, params.getOr(1, 0)), RuleValue("Int", "", second)); }
    let frame = RuleFrame(s, locals, (n: Int, ty: String) => false, 0, makeNodeRefs(), "", 0, 0);
    return expression(frame, childOf(t, fn, "body"));
}

func checkConstant(s: Scope, id: Int) -> Void {
    let value = evaluateConstant(s, id);
    s.analysis.meta.folded.put(id, value);
    if (value.kind != "Int" && value.kind != "Bool" && value.kind != "String" && recordFor(s, value.kind) == 0 && arrayElement(value.kind) == "") {
        reject(s, id, "Expected scalar compile-time value");
    }
}

@private func constantDecl(s: Scope, name: String) -> Int {
    let a = s.analysis;
    let local = localId(s, name, 0);
    if (local != 0) { return local; }
    for (let i = 0; i < a.constants.size(); i++) {
        let id = a.constants.getOr(i, 0);
        if (visibleDecl(s, id) && declName(a.tree, id) == name) { return id; }
    }
    return 0;
}

func constantType(s: Scope, name: String) -> String {
    if (s.analysis.meta.folded.size() == 0) { return ""; }
    let decl = constantDecl(s, name);
    let value = s.analysis.meta.folded.getOr(decl, RuleValue("", "", 0));
    if (value.kind == "Type") { return value.text; }
    return "";
}

// Resolve concrete type syntax once per source occurrence, without changing
// the parser's spelling or reusing a generic specialization's local bindings.
func resolveAnnotations(s: Scope, root: Int) -> Void {
    astWalk(s.analysis.tree, root, (id: Int) => resolveAnnotationsAt(s, id));
}

@private func resolveAnnotationsAt(s: Scope, id: Int) -> Bool {
    let a = s.analysis;
    let t = a.tree;
    let kind = kindOf(t, id);
    if (kind == "NamedType") {
        let alias = constantType(s, textOf(t, id, "name"));
        if (alias != "") { t.resolved.put(id, alias); }
    }
    if (kind == "ApplyType") {
        let name = textOf(t, id, "name");
        if (name == "Type" || name == "Fn" || genericRecord(s, name) > 0) { return true; }
        let generators = matchingFunctions(s, name);
        for (let i = 0; i < generators.size(); i++) {
            let fn = generators.getOr(i, 0);
            if (!matchesFunction(s, fn, name) || annotation(t, fn, "result") != "Type") { continue; }
            let params = parameters(t, fn);
            let node = astNode(t, id);
            if (node.count != params.size()+1) { continue; }
            let locals = makeRuleLocals();
            let identity = "";
            for (let j = 0; j < params.size(); j++) {
                let arg = astGet(t, id, "arguments", j).child;
                resolveAnnotations(s, arg);
                let ty = typeSyntax(t, arg);
                let param = params.getOr(j, 0);
                let formal = annotation(t, param, "type");
                let value = RuleValue("Type", ty, 0);
                if (formal == "Int" && kindOf(t, arg) == "NamedType") {
                    let n = parseInt(textOf(t, arg, "name"));
                    if (!n.ok) { reject(s, arg, "Expected integer argument"); return false; }
                    value = RuleValue("Int", "", n.value);
                } else if (formal != "Type" || !knownType(s, ty)) {
                    reject(s, arg, "Expected type argument"); return false;
                }
                identity = identity + argumentIdentity(value);
                locals.put(declName(t, param), value);
            }
            let frame = RuleFrame(s, locals, (n: Int, ty: String) => false, 0, makeNodeRefs(), identity, 0, 0);
            let result = factoryResult(frame, fn);
            if (result.kind != "Type") { reject(s, id, "Expected Type result"); return false; }
            t.resolved.put(id, result.text);
            break;
        }
    }
    if (kind == "ArrayType" && !a.meta.deferred.contains(id)) {
        let extent = childOf(t, id, "size");
        if (kindOf(t, extent) != "IntLiteral" && extent != 0) {
            let folded = constantInt(t, extent, a.bindings, a.types);
            let length = folded.value;
            if (!folded.ok || folded.value < 0) {
                let before = a.issues.size();
                let n = evaluateConstant(s, extent);
                if (n.kind != "Int" || n.number < 0) {
                    if (a.issues.size() == before) { reject(s, extent, "Expected a non-negative fixed array length"); }
                    return false;
                }
                length = n.number;
            }
            let element = childOf(t, id, "element");
            resolveAnnotations(s, element);
            t.resolved.put(id, "[" + typeSyntax(t, element) + ";" + toString(length) + "]");
        }
    }
    return true;
}

// Walk after binding, so builtin shadowing and typeOf use the selected
// declarations. Metadata functions are evaluated only when invoked.
func foldBody(s: Scope, body: Int) -> Void {
    astWalk(s.analysis.tree, body, (id: Int) => foldBodyAt(s, id));
}

@private func foldBodyAt(s: Scope, id: Int) -> Bool {
    let a = s.analysis;
    // Reflected properties were resolved against the bound definition.
    if (a.meta.ir.values.contains(id) || a.meta.ir.nodes.contains(id)) { return true; }
    let t = a.tree;
    let kind = kindOf(t, id);
    let ty = a.types.getOr(id, "");
    if (kind == "CallExpr" && callName(t, childOf(t, id, "callee")) == "typeOf" &&
        a.bindings.getOr(childOf(t, id, "callee"), 0) == 0) {
        let target = a.bindings.getOr(childOf(t, id, "arguments"), 0);
        if (target != 0) { a.meta.typeOnly.add(target); }
    }
    if (kind == "Identifier") {
        let decl = a.bindings.getOr(id, 0);
        if (kindOf(t, decl) == "ConstDecl" && !a.meta.folded.contains(decl) &&
            (recordFor(s, ty) != 0 || arrayElement(ty) != "" || kindOf(t, childOf(t, decl, "initializer")) == "CallExpr")) {
            // Local constants may reference runtime storage. Only force
            // file-level initializers, which must be closed expressions.
            for (let i = 0; i < a.constants.size(); i++) {
                if (a.constants.getOr(i, 0) == decl) {
                    checkConstant(s, id);
                    break;
                }
            }
        }
        if (a.meta.folded.contains(decl)) { a.meta.folded.put(id, a.meta.folded.getOr(decl, RuleValue("", "", 0))); }
    }
    if (kind == "AssignExpr") {
        let target = childOf(t, id, "target");
        if (a.meta.folded.contains(a.bindings.getOr(target, 0))) {
            reject(s, target, "Not writable: " + textOf(t, target, "name")); return false;
        }
    }
    if ((kind == "VarDecl" || kind == "ConstDecl") && metadataType(s, ty, makeAssigned())) {
        // Typed IR handles belong to the IR builder, not the source interpreter.
        if (metadataType(s, ty, makeAssigned(), true) || a.meta.ir.nodes.contains(childOf(t, id, "initializer"))) { return true; }
        let init = childOf(t, id, "initializer");
        if (init != 0) { a.meta.folded.put(id, evaluateConstant(s, init)); }
    }
    if (kind == "MemberExpr") {
        // Project runtime data out of a compile-time record before lowering.
        // Further subscripts may be dynamic and remain in the runtime tree.
        let base = a.types.getOr(childOf(t, id, "object"), "");
        if (a.names.metadata.contains(recordFor(s, base))) {
            a.meta.folded.put(id, evaluateConstant(s, id));
        }
    }
    if (ty == "Int" || ty == "Bool" || ty == "String") {
        let fold = false;
        if (kind == "CallExpr") {
            let callee = childOf(t, id, "callee");
            let target = a.bindings.getOr(callee, 0);
            fold = a.names.metadata.contains(target) || (target == 0 && reflectionResult(callName(t, callee)) != "");
        }
        if (kind == "MemberExpr") {
            let base = a.types.getOr(childOf(t, id, "object"), "");
            fold = base == "Fields" || base == "Field";
        }
        if (fold) { a.meta.folded.put(id, evaluateConstant(s, id)); }
    }
    return a.issues.size() == 0;
}

// Follow runtime calls only. The interpreter already owns all locals of a
// constant initializer or eval(), including mutation between successive calls.
@private func liveCalls(a: Analysis, root: Int, calls: Symbols, demands: Symbols, seen: Assigned) -> Void {
    let t = a.tree;
    let pending = makeSymbols();
    pending.push(root);
    while (pending.size() > 0) {
        let last = pending.size()-1;
        let id = pending.getOr(last, 0);
        pending.removeAt(last);
        if (seen.contains(id) || a.meta.folded.contains(id)) { continue; }
        seen.add(id);
        if (a.names.literalDemands.contains(id)) { demands.push(id); }
        let node = astNode(t, id);
        if (node.kind == "CallExpr") {
            let fn = a.bindings.getOr(childOf(t, id, "callee"), 0);
            if (kindOf(t, fn) == "FunctionDecl") {
                calls.push(id);
                pending.push(childOf(t, fn, "body"));
            }
        }
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.tag == "Child") { pending.push(item.child); }
        }
    }
}

// Closed demands are actually evaluated here. Open ones have to be pure;
// keep their expressions in the shared body and require constant operands
// at *every* reachable caller, including callers in another module.
@private func demandScalar(a: Analysis, id: Int, required: Assigned) -> Bool {
    let t = a.tree;
    let kind = kindOf(t, id);
    if (a.meta.folded.contains(id)) { return true; }
    if (kind == "Identifier") {
        let decl = a.bindings.getOr(id, 0);
        if (kindOf(t, decl) == "Parameter") { required.add(decl); return false; }
        if (kindOf(t, decl) == "ConstDecl") { return true; }
    } else if (kind == "BinaryExpr") {
        let left = demandScalar(a, childOf(t, id, "left"), required);
        let right = demandScalar(a, childOf(t, id, "right"), required);
        return left && right;
    } else if (kind == "UnaryExpr" && (textOf(t, id, "op") == "-" || textOf(t, id, "op") == "!")) {
        return demandScalar(a, childOf(t, id, "operand"), required);
    } else if (endsWith(kind, "Literal") || kind == "CallExpr") { return true; }
    report(a, id, "Compile-time evaluation: cannot access runtime storage");
    return false;
}

@private func demandArgument(t: AstTree, id: Int, param: Int, index: Int) -> Int {
    let node = astNode(t, id);
    let slot = 0;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.field != "arguments") { continue; }
        if (kindOf(t, item.child) == "NamedArg") {
            if (textOf(t, item.child, "name") == declName(t, param)) { return childOf(t, item.child, "value"); }
        } else if (slot == index) { return item.child; }
        slot++;
    }
    return childOf(t, param, "defaultValue");
}

func checkLiteralDemands(a: Analysis) -> Void {
    if (a.names.literalDemands.size() == 0) { return; }
    let t = a.tree;
    let calls = makeSymbols();
    let demands = makeSymbols();
    let seen = makeAssigned();
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (declName(t, fn) == "main") { liveCalls(a, childOf(t, fn, "body"), calls, demands, seen); }
    }
    let required = makeAssigned();
    let done = makeAssigned();
    for (let i = 0; i < demands.size() && a.issues.size() == 0; i++) {
        let site = demands.getOr(i, 0);
        if (done.contains(site)) { continue; }
        done.add(site);
        let count = required.size();
        if (demandScalar(a, site, required)) {
            let unit = fileOf(t, site);
            let s = Scope(a, unit, a.imports.getOr(unit, makeAssigned()), makeSymbols(), makeAssigned(), "",
                false, true, loopPaths(false), makeTypeArgs(), makeNodeTypes());
            checkConstant(s, site);
        }
        if (count == required.size()) { continue; }
        for (let j = 0; j < calls.size(); j++) {
            let call = calls.getOr(j, 0);
            let fn = a.bindings.getOr(childOf(t, call, "callee"), 0);
            let params = parameters(t, fn);
            for (let k = 0; k < params.size(); k++) {
                let param = params.getOr(k, 0);
                if (required.contains(param)) { demands.push(demandArgument(t, call, param, k)); }
            }
        }
    }
}

// Run an imported predicate in the provider's scope, with immutable facts.
func evaluateNodeCheck(s: Scope, fn: Int, kind: String, ty: String) -> RuleValue {
    let t = s.analysis.tree;
    let args = parameters(t, fn);
    let locals = makeRuleLocals();
    locals.put(declName(t, args.getOr(0, 0)), RuleValue("String", kind, 0));
    locals.put(declName(t, args.getOr(1, 0)), RuleValue("String", ty, 0));
    let frame = RuleFrame(s, locals, (n: Int, name: String) => false, 0, makeNodeRefs(), "", 0, 0);
    return expression(frame, childOf(t, fn, "body"));
}

func evaluateContextRule(s: Scope, fn: Int, site: Int, base: Int) -> RuleValue {
    let t = s.analysis.tree;
    let locals = makeRuleLocals();
    let node = site;
    if (node < 0) { node = -node; }
    locals.put(declName(t, parameters(t, fn).getOr(0, 0)), RuleValue("Int", "", node));
    let frame = RuleFrame(s, locals, (n: Int, name: String) => false, 0, makeNodeRefs(), "", site, base);
    return expression(frame, childOf(t, fn, "body"));
}

// Convert the decidable portion of a generic signature to a domain. An
// unknown result deliberately keeps the overload tie intact.
@private func signatureDomain(f: RuleFrame, id: Int) -> RuleValue {
    let a = f.scope.analysis;
    let t = a.tree;
    let node = astNode(t, id);
    let name = textOf(t, id, "name");
    let unknown = RuleValue("", "", 0);
    if (node.kind == "NamedType") {
        let binding = a.rules.getOr(id, ReflectedRule("", 0));
        if (binding.kind == "domain") { return a.meta.folded.getOr(binding.fn, unknown); }
        if (name == "Type") { return RuleValue("Type", "Any", -1); }
        if (builtinDomain(name)) { return RuleValue("Type", name, -1); }
        if (scalarType(canonicalType(name)) || binding.kind == "singleton") {
            return RuleValue("Type", canonicalType(name), 0);
        }
        return unknown;
    }
    if (node.kind != "ApplyType" || (name != "Type" && name != "AllOf" && name != "AnyOf" && name != "Not")) {
        return unknown;
    }
    let result = unknown;
    for (let i = 1; i < node.count; i++) {
        let operand = signatureDomain(f, astAt(t, id, i).child);
        if (operand.kind != "Type") { return unknown; }
        if (name == "Not") { return domainNode(f, "~", operand, operand); }
        if (i == 1) { result = operand; }
        else if (name == "AnyOf") { result = domainNode(f, "|", result, operand); }
        else { result = domainNode(f, "&", result, operand); }
    }
    return result;
}

func narrowestDomain(s: Scope, choices: Symbols) -> Int {
    let a = s.analysis;
    let t = a.tree;
    let frame = RuleFrame(s, makeRuleLocals(), (n: Int, ty: String) => false, 0, makeNodeRefs(), "", 0, 0);
    let domains = makeFolded();
    let none = RuleValue("", "", 0);
    for (let i = 0; i < choices.size(); i++) {
        let fn = choices.getOr(i, 0);
        let params = parameters(t, fn);
        let first = params.getOr(0, 0);
        if (first == 0 || annotation(t, first, "type") != "Type") { return 0; }
        if (a.names.metadata.contains(fn)) {
            if (dependentPrefix(a, fn, params) == 0) { return 0; }
        } else {
            for (let j = 1; j < params.size(); j++) {
                if (annotation(t, params.getOr(j, 0), "type") != declName(t, first)) { return 0; }
            }
        }
        let domain = signatureDomain(frame, childOf(t, first, "type"));
        if (domain.kind != "Type") { return 0; }
        domains.put(i, domain);
    }
    for (let i = 0; i < choices.size(); i++) {
        let x = domains.getOr(i, none);
        let wins = true;
        for (let j = 0; j < choices.size(); j++) {
            if (i == j) { continue; }
            let y = domains.getOr(j, none);
            let subset = emptyDomain(frame, choices.getOr(i, 0), domainNode(frame, "-", x, y));
            if (subset.number == 0) { wins = false; break; }
            let reverse = emptyDomain(frame, choices.getOr(i, 0), domainNode(frame, "-", y, x));
            if (reverse.kind != "Bool" || reverse.number != 0) { wins = false; break; }
        }
        if (wins) { return choices.getOr(i, 0); }
    }
    return 0;
}

import compiler.lr.sema.Model;
import compiler.lr.sema.Types;
import compiler.ast.Tree;
import std.strings;

struct Signature {
    let decl: Declaration;
    let variables: TypeNames;
    let constraints: TypeNames;
    let params: AstIds;
    let types: TypeNames;
    let result: String;
}

// Type(A, B) and Type(AllOf(A, B)) share one conjunction.
// Keep AnyOf and Not intact so that their operands retain their scope.
@private func addConjunct(m: SemanticModel, id: Int, parts: TypeNames) -> Void {
    if (scalar(m, id, "name") == "AllOf") {
        for (let i = 0; child(m, id, "arguments", i) > 0; i++) {
            addConjunct(m, child(m, id, "arguments", i), parts);
        }
        return;
    }
    let text = constraintText(m, id);
    for (let i = 0; i < parts.size(); i++) {
        if (parts.getOr(i, "") == text) { report(m, id, "Duplicate generic constraint"); return; }
    }
    parts.push(text);
}

func signature(m: SemanticModel, d: Declaration) -> Signature {
    let vars = makeSubstitutions();
    let names = makeTypeNames();
    let rules = makeTypeNames();
    let params = makeAstIds();
    let types = makeTypeNames();
    let c = contextFor(m, d, vars, "", 0);
    if (kindOf(m, d.id) == "GenericStructDecl") {
        let family = qualified(d.space, d.name) + "(";
        for (let i = 0; child(m, d.id, "parameters", i) > 0; i++) {
            let name = scalar(m, child(m, d.id, "parameters", i), "name");
            names.push(name);
            rules.push("Type");
            let variable = "$" + toString(i + 1);
            vars.put(name, variable);
            if (i > 0) { family = family + ","; }
            family = family + variable;
        }
        let body = child(m, d.id, "body");
        for (let i = 0; child(m, body, "statements", i) > 0; i++) {
            let field = child(m, body, "statements", i);
            if (kindOf(m, field) != "VarDecl") { report(m, field, "Expected record field"); break; }
            params.push(field);
            types.push(typeOfSyntax(c, child(m, field, "type")));
        }
        return Signature(d, names, rules, params, types, family + ")");
    }
    for (let i = 0; child(m, d.id, "parameters", i) > 0; i++) {
        let p = child(m, d.id, "parameters", i);
        let name = declName(m, p);
        let type = child(m, p, "type");
        if (scalar(m, type, "name") == "Type") {
            let constraint = "Type";
            if (kindOf(m, type) == "ApplyType") {
                constraint = "AllOf(";
                let parts = makeTypeNames();
                for (let j = 0; child(m, type, "arguments", j) > 0; j++) {
                    let rule = child(m, type, "arguments", j);
                    validateConstraint(m, rule);
                    addConjunct(m, rule, parts);
                }
                for (let j = 0; j < parts.size(); j++) {
                    if (j > 0) { constraint = constraint + ","; }
                    constraint = constraint + parts.getOr(j, "");
                }
                constraint = constraint + ")";
            }
            names.push(name);
            rules.push(constraint);
            vars.put(name, "$" + toString(names.size()));
        } else {
            params.push(p);
            types.push(typeOfSyntax(c, type));
        }
    }
    let result = typeOfSyntax(c, child(m, d.id, "result"));
    return Signature(d, names, rules, params, types, result);
}

func functionType(s: Signature, vars: Substitutions) -> String {
    let text = "Fn(";
    for (let i = 0; i < s.types.size(); i++) {
        text = text + substitute(s.types.getOr(i, ""), vars) + ",";
    }
    return text + substitute(s.result, vars) + ")";
}

func parameterTypes(s: Signature, vars: Substitutions) -> Substitutions {
    let result = makeSubstitutions();
    for (let i = 0; i < s.variables.size(); i++) {
        result.put(s.variables.getOr(i, ""), vars.getOr("$" + toString(i + 1), ""));
    }
    return result;
}

func validateDeclarations(m: SemanticModel) -> Void {
    let keys = makeCheckedBodies();
    let kinds = makeSubstitutions();
    for (let i = 0; i < m.declarations.size(); i++) {
        let d = declAt(m.declarations, i);
        let kind = kindOf(m, d.id);
        let key = toString(d.file) + ":" + qualified(d.space, d.name);
        if (kinds.contains(key) && kinds.getOr(key, "") != kind) {
            report(m, d.id, "Conflicting namespace or declaration: " + d.name);
            return;
        }
        kinds.put(key, kind);
        if (kind == "NamespaceDecl") { continue; }
        if (kind == "FunctionDecl") {
            let s = signature(m, d);
            m.types.put(d.id, functionType(s, makeSubstitutions()));
            let generic = s.variables.size() > 0;
            for (let j = 0; j < s.constraints.size(); j++) {
                key = key + ":" + s.constraints.getOr(j, "");
            }
            for (let j = 0; j < s.types.size(); j++) { key = key + "/" + s.types.getOr(j, ""); }
            for (let j = 0; j < s.variables.size(); j++) {
                let pattern = "$" + toString(j + 1);
                let all = view(key + "/" + s.result);
                if (all.find(pattern) < 0) { report(m, d.id, "Cannot infer unused type parameter"); return; }
            }
            if (!keys.add(key)) {
                if (generic) { report(m, d.id, "Duplicate generic signature: " + d.name); }
                else { report(m, d.id, "Duplicate overload: " + d.name); }
                return;
            }
        } else if (!keys.add(key)) { report(m, d.id, "Duplicate declaration: " + d.name); return; }
    }
}

struct Match {
    let score: Int;
    let vars: Substitutions;
    let args: AstIds;
    let error: String;
}

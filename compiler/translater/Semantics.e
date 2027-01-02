import compiler.ast.Tree;
import compiler.translater.declarations.Scope;
import compiler.translater.declarations.RuleEval;
import compiler.translater.declarations.SemanticContext;
import compiler.typesystem.inference.Shapes;
import compiler.ir.typed.Model;
import compiler.translater.ownership.Check;
import compiler.source;
import std.strings;
import std.fs;

struct SemanticCheck {
    let clients: Assigned;
    let providers: Assigned;
    let run: Fn(Analysis, Void);
}
specialize SemanticChecks = std.Map(String, SemanticCheck);

struct SemanticRegistry {
    let checks: SemanticChecks;
    let ownershipPackages: NodeTypes;
}

func registeredChecks(a: Analysis) -> SemanticRegistry {
    let checks = makeSemanticChecks();
    checks.put("ownership", SemanticCheck(a.owners, a.providers, (model: Analysis) => { checkOwnership(model); }));
    return SemanticRegistry(checks, makeNodeTypes());
}

func registerProvider(registry: SemanticRegistry, client: Int, provider: Int, path: String, qualifier: String, generators: QualifierList) -> String {
    let checks = registry.checks;
    let packagePath = parentPath(path);
    let source = loadSource(path);
    if (!source.ok) { return "cannot read " + path; }
    let text = view(source.text);
    let start = 0;
    while (start < text.size()) {
        let end = text.find("\n", start);
        if (end < 0) { end = text.size(); }
        let line = text.subview(start, end).trim();
        start = end + 1;
        if (!line.startsWith("bind semantic ")) { continue; }
        let directive = line.subview(14, line.size()).trim();
        let name = directive.toString();
        let rewrite = name == "rewrite" || (directive.startsWith("rewrite") && isSpace(directive.byteAt(7)));
        let generate = name == "generate" || (directive.startsWith("generate") && isSpace(directive.byteAt(8)));
        if (generate || rewrite || name == "check" || (directive.startsWith("check") && isSpace(directive.byteAt(5)))) {
            let prefix = "check";
            if (rewrite) { prefix = "rewrite"; }
            if (generate) { prefix = "generate"; }
            let token = directive.subview(len(prefix), directive.size()).trim();
            let error = path + ": unsupported semantic capability " + prefix;
            if (token.size() == 0 || !isIdentStart(token.byteAt(0))) { return error; }
            for (let j = 1; j < token.size(); j++) {
                if (!isIdentContinue(token.byteAt(j))) { return error; }
            }
            let predicate = token.toString();
            if (generate) {
                let qualified = qualifier + "." + predicate;
                let pos = 0;
                while (pos < generators.size() && compare(generators.getOr(pos, ""), qualified) < 0) { pos++; }
                if (generators.getOr(pos, "") != qualified) {
                    let j = generators.size();
                    generators.push(qualified);
                    while (j > pos) { generators.set(j, generators.getOr(j - 1, "")); j--; }
                    generators.set(pos, qualified);
                }
                continue;
            }
            // Several grammars and source units may describe the same package.
            name = prefix + "/" + packagePath + "/" + predicate;
            if (!checks.contains(name)) {
                let clients = makeAssigned();
                let providers = makeAssigned();
                let run: Fn(Analysis, Void) = (model: Analysis) => {
                    checkNodes(model, clients, providers, predicate, rewrite);
                };
                checks.put(name, SemanticCheck(clients, providers, run));
            }
        } else if (name == "ownership") {
            if (registry.ownershipPackages.getOr(client, packagePath) != packagePath) {
                return path + ": Conflicting ownership providers";
            }
            registry.ownershipPackages.put(client, packagePath);
        } else { return path + ": unsupported semantic capability " + name; }
        let policy = checks.getOr(name, emptyCheck());
        policy.clients.add(client);
        policy.providers.add(provider);
    }
    return "";
}

@private func indexParents(a: Analysis, id: Int) -> Void {
    let node = astNode(a.tree, id);
    for (let i = 0; i < node.count; i++) {
        let child = astAt(a.tree, id, i).child;
        if (child != 0 && !a.meta.parents.contains(child)) {
            a.meta.parents.put(child, id);
            indexParents(a, child);
        }
    }
}

func runChecks(a: Analysis, registry: SemanticRegistry, roots: NodeRefs) -> Void {
    if (registry.checks.size() > 1) {
        for (let i = 0; i < roots.size(); i++) {
            let file = roots.keyOr(i, 0);
            let root = roots.getOr(file, 0);
            a.meta.roots.put(file, root);
            indexParents(a, root);
        }
    }
    let checks = registry.checks;
    // Built-in ownership precedes package predicates. Directory enumeration
    // and hash-table iteration must not select the first diagnostic.
    let order = makeQualifierList();
    order.push("ownership");
    for (let i = 0; i < checks.size(); i++) {
        let key = checks.keyOr(i, "");
        if (key == "ownership") { continue; }
        let j = order.size();
        order.push(key);
        while (j > 1 && compare(order.getOr(j - 1, ""), key) > 0) {
            order.set(j, order.getOr(j - 1, ""));
            j--;
        }
        order.set(j, key);
    }
    for (let i = 0; i < order.size(); i++) {
        let policy = checks.getOr(order.getOr(i, ""), emptyCheck());
        if (policy.providers.size() > 0) { let execute = policy.run; execute(a); }
        if (a.issues.size() > 0) { return; }
    }
}

@private func emptyCheck() -> SemanticCheck {
    return SemanticCheck(makeAssigned(), makeAssigned(), (model: Analysis) => {});
}

@private func inspectNode(s: Scope, fn: Int, id: Int, contextual: Bool, rewrite: Bool) -> Void {
    let a = s.analysis;
    if (id == 0 || a.issues.size() > 0) { return; }
    let node = astNode(a.tree, id);
    let result = RuleValue("", "", 0);
    let base = a.meta.operations.size();
    if (contextual) {
        let site = -id;
        if (rewrite) { site = id; }
        result = evaluateContextRule(s, fn, site, base);
    } else { result = evaluateNodeCheck(s, fn, node.kind, a.types.getOr(id, "")); }
    if (a.issues.size() > 0) { return; }
    if (rewrite) {
        if (result.kind != "Int") { report(a, id, "semantic rewrite did not return Int"); return; }
        if (result.number != id) {
            let uses = inputUses(a, id, base, result.number);
            if (uses < 0) { return; }
            if (uses == 0 && node.kind != "IntLiteral" && node.kind != "BoolLiteral") {
                report(a, id, "Dropped semantic IR input"); return;
            }
            if (node.category != "Expr") { report(a, id, "Expected semantic IR value"); return; }
            if (a.meta.edits.contains(id)) { report(a, id, "Conflicting semantic rewrites"); return; }
            a.meta.edits.put(id, base - result.number);
        }
    } else {
        if (result.kind != "Bool") { report(a, id, "semantic predicate did not return Bool"); return; }
        if (result.number == 0) { report(a, id, declName(a.tree, fn) + " rejected " + node.kind); return; }
    }
    for (let i = 0; i < node.count; i++) { inspectNode(s, fn, astAt(a.tree, id, i).child, contextual, rewrite); }
}

@private func checkNodes(a: Analysis, clients: Assigned, providers: Assigned, name: String, rewrite: Bool) -> Void {
    let fn = 0;
    let site = 0;
    for (let i = 0; i < a.functions.size(); i++) {
        let candidate = a.functions.getOr(i, 0);
        let file = fileOf(a.tree, candidate);
        if (clients.contains(file)) { site = candidate; }
        if (!providers.contains(file) || declName(a.tree, candidate) != name) { continue; }
        if (fn != 0) { report(a, candidate, "ambiguous semantic predicate " + name); return; }
        fn = candidate;
    }
    if (fn == 0) { report(a, site, "missing semantic predicate " + name); return; }
    let params = parameters(a.tree, fn);
    let contextual = params.size() == 1 && annotation(a.tree, params.getOr(0, 0), "type") == "Int";
    if (contextual && !hasModifier(a.tree, fn, "comptime")) {
        report(a, fn, "Contextual semantic rule requires @comptime: " + name);
        return;
    }
    let legacy = params.size() == 2 && annotation(a.tree, params.getOr(0, 0), "type") == "String" &&
        annotation(a.tree, params.getOr(1, 0), "type") == "String";
    let expected = "Bool";
    let signature = "(String, String) -> Bool or (Int) -> Bool";
    if (rewrite) { expected = "Int"; signature = "(Int) -> Int"; }
    if (privateDecl(a, fn) || (!contextual && (!legacy || rewrite)) || annotation(a.tree, fn, "result") != expected) {
        report(a, fn, "expected public " + name + signature);
        return;
    }
    if (contextual) {
        a.names.metadata.add(fn);
        for (let i = 0; i < a.functions.size(); i++) {
            let helper = a.functions.getOr(i, 0);
            let key = declName(a.tree, helper);
            if (childOf(a.tree, helper, "body") == 0 && (key == "semanticInt" || key == "semanticText" || key == "semanticBuild")) {
                a.names.metadata.add(helper);
            }
        }
    }
    let file = fileOf(a.tree, fn);
    let scope = Scope(a, file, a.imports.getOr(file, makeAssigned()), makeSymbols(), makeAssigned(), expected, false, true, loopPaths(false), makeTypeArgs(), makeNodeTypes());
    for (let i = 0; i < a.functions.size(); i++) {
        let client = a.functions.getOr(i, 0);
        if (clients.contains(fileOf(a.tree, client)) && !a.names.metadata.contains(client)) {
            inspectNode(scope, fn, childOf(a.tree, client, "body"), contextual, rewrite);
        }
    }
}

// Use the declaration expander so generated types are in scope before any
// client signature is resolved. Qualifiers pin each rule to its provider.
func requestGenerators(t: AstTree, root: Int, generators: QualifierList) -> AstResult {
    if (generators.size() == 0) { return AstResult(root, ""); }
    let node = astNode(t, root);
    let fields = makeAstValues();
    for (let i = 0; i < node.count; i++) { fields.push(astAt(t, root, i)); }
    for (let i = 0; i < generators.size(); i++) {
        let names = makeAstValues();
        names.push(astText("name", generators.getOr(i, "")));
        let name = astMake(t, "Identifier", node.span, names);
        if (name.error != "") { return name; }
        let args = makeAstValues();
        args.push(astText("scope", "module"));
        args.push(astChild("callee", name.id));
        let request = astMake(t, "ExpansionDecl", node.span, args);
        if (request.error != "") { return request; }
        fields.push(astChild("statements", request.id));
    }
    return astRebuild(t, root, fields);
}

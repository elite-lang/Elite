import compiler.ast.Tree;
import compiler.translater.declarations.Scope;
import compiler.translater.declarations.RuleEval;
import compiler.typesystem.inference.Shapes;
import compiler.ir.typed.Model;
import compiler.translater.ownership.Check;
import compiler.source;
import std.strings;

struct SemanticCheck {
    let clients: Assigned;
    let providers: Assigned;
    let run: Fn(Analysis, Void);
}
specialize SemanticChecks = std.Map(String, SemanticCheck);

func registeredChecks(a: Analysis) -> SemanticChecks {
    let checks = makeSemanticChecks();
    checks.put("ownership", SemanticCheck(a.owners, a.providers, (model: Analysis) => { checkOwnership(model); }));
    return checks;
}

func registerProvider(checks: SemanticChecks, client: Int, provider: Int, path: String) -> String {
    let source = loadSource(path);
    if (!source.ok) { return "cannot read " + path; }
    let text = view(source.text);
    let start = 0;
    while (start < text.size()) {
        let end = text.find("\n", start);
        if (end < 0) { end = text.size(); }
        let line = text.subview(start, end).trim();
        start = end + 1;
        if (!line.startsWith("//")) { continue; }
        line = line.subview(2, line.size()).trim();
        if (!line.startsWith("@semantic")) { continue; }
        let name = line.subview(9, line.size()).trim().toString();
        if (startsWith(name, "check ")) {
            let predicate = name[6:len(name)];
            name = path + ":" + predicate;
            if (!checks.contains(name)) {
                let clients = makeAssigned();
                let providers = makeAssigned();
                let run: Fn(Analysis, Void) = (model: Analysis) => {
                    checkNodes(model, clients, providers, predicate);
                };
                checks.put(name, SemanticCheck(clients, providers, run));
            }
        }
        if (!checks.contains(name)) { return path + ": unsupported semantic capability " + name; }
        let policy = checks.getOr(name, emptyCheck());
        policy.clients.add(client);
        policy.providers.add(provider);
    }
    return "";
}

func runChecks(a: Analysis, checks: SemanticChecks) -> Void {
    for (let i = 0; i < checks.size(); i++) {
        let name = checks.keyOr(i, "");
        let policy = checks.getOr(name, emptyCheck());
        if (policy.providers.size() > 0) { let execute = policy.run; execute(a); }
        if (a.issues.size() > 0) { return; }
    }
}

@private func emptyCheck() -> SemanticCheck {
    return SemanticCheck(makeAssigned(), makeAssigned(), (model: Analysis) => {});
}

@private func inspectNode(s: Scope, fn: Int, id: Int) -> Void {
    let a = s.analysis;
    if (id == 0 || a.issues.size() > 0) { return; }
    let node = astNode(a.tree, id);
    let result = evaluateNodeCheck(s, fn, node.kind, a.types.getOr(id, ""));
    if (result.kind != "Bool") { report(a, id, "semantic predicate did not return Bool"); return; }
    if (result.number == 0) {
        report(a, id, declName(a.tree, fn) + " rejected " + node.kind);
        return;
    }
    for (let i = 0; i < node.count; i++) { inspectNode(s, fn, astAt(a.tree, id, i).child); }
}

@private func checkNodes(a: Analysis, clients: Assigned, providers: Assigned, name: String) -> Void {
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
    if (privateDecl(a, fn) || params.size() != 2 || annotation(a.tree, fn, "result") != "Bool" ||
        annotation(a.tree, params.getOr(0, 0), "type") != "String" ||
        annotation(a.tree, params.getOr(1, 0), "type") != "String") {
        report(a, fn, "expected public " + name + "(String, String) -> Bool");
        return;
    }
    let file = fileOf(a.tree, fn);
    let scope = Scope(a, file, a.imports.getOr(file, makeAssigned()), makeSymbols(), makeAssigned(), "Bool", false, true, loopPaths(false), makeTypeArgs(), makeNodeTypes());
    for (let i = 0; i < a.functions.size(); i++) {
        let client = a.functions.getOr(i, 0);
        if (clients.contains(fileOf(a.tree, client)) && !a.names.metadata.contains(client)) {
            inspectNode(scope, fn, childOf(a.tree, client, "body"));
        }
    }
}

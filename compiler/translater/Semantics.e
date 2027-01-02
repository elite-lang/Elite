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

import compiler.ast.Print;
import std.process;
import compiler.translater.declarations.RuleEval;
import compiler.translater.declarations.Reflection;
import compiler.typesystem.types.Types;
import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.package.Templates;
import compiler.package.Sources;
import compiler.parser.implode;
import compiler.parser.sglr;
import compiler.source;
import compiler.translater.declarations.Scope;
import std.strings;

specialize TemplateDecls = std.Map(String, Int);
specialize TemplateTypes = std.Map(String, Int);
specialize TemplateNames = std.Map(String, String);
specialize ActiveTemplates = std.Set(String);
specialize EmittedDecls = std.SharedVector(Int);
specialize EnclosingStack = std.SharedVector(TemplateTypes);

struct ExpandState {
    let analysis: Analysis;
    let grammar: LR;
    let bindings: Bindings;
    let files: SourceFiles;
    let templates: TemplateDecls;
    let anonymous: TemplateNames;
    let factories: ActiveTemplates;
    let active: ActiveTemplates;
    let needed: SourceNames;
    let emitted: EmittedDecls;
    let errors: SourceNames;
    let serials: Symbols;
    let enclosing: EnclosingStack;
    let root: Int;
    let selected: Symbols;
    let locals: Symbols;
    let iterations: Symbols;
}

@private func currentEnclosing(state: ExpandState) -> TemplateTypes {
    if (state.enclosing.size() == 0) { return makeTemplateTypes(); }
    return state.enclosing.getOr(state.enclosing.size() - 1, makeTemplateTypes());
}

@private func errorOf(state: ExpandState) -> String {
    if (state.errors.size() == 0) { return ""; }
    return state.errors.getOr(0, "");
}

@private func fail(state: ExpandState, message: String) -> Int {
    if (state.errors.size() == 0) { state.errors.push(message); }
    return 0;
}

@private func nextSerial(state: ExpandState) -> Int {
    let n = state.serials.size();
    state.serials.push(0);
    return n;
}

@private func renameKey(key: String, instance: String) -> String {
    if (endsWith(key, "Self")) { return key[0:len(key) - 4] + instance; }
    if (startsWith(key, "shared__")) { return "$" + key[8:len(key)]; }
    let pos = find(view(key), "__");
    if (pos >= 0) { return key[0:pos] + instance + "$" + key[pos + 2:len(key)]; }
    return key;
}

// Native bootstrap builds specialize these values when building the compiler.
// Cross compilation will supply target settings separately from the host.
@private func nativeSetting(path: String) -> String {
    if (path == "target.os" || path == "host.os") {
        @comptime match host.os {
            Platform.Windows => { return "Platform.Windows"; },
            Platform.MacOS => { return "Platform.MacOS"; },
            Platform.Linux => { return "Platform.Linux"; }
        }
    }
    if (path == "target.arch" || path == "host.arch") {
        @comptime match host.arch {
            Arch.X86_64 => { return "Arch.X86_64"; },
            Arch.ARM64 => { return "Arch.ARM64"; },
            Arch.X86 => { return "Arch.X86"; },
            Arch.RV32 => { return "Arch.RV32"; },
            Arch.RV64 => { return "Arch.RV64"; },
            Arch.ARM => { return "Arch.ARM"; }
        }
    }
    if (path == "target.endian" || path == "host.endian") {
        @comptime if (host.endian == Endian.Little) { return "Endian.Little"; } else { return "Endian.Big"; }
    }
    if (path == "target.pointerWidth" || path == "host.pointerWidth") {
        @comptime if (host.pointerWidth == 64) { return "64"; } else { return "32"; }
    }
    return "";
}

@private func setting(key: String, fallback: String) -> String {
    let item = getEnv(key);
    if (!item.ok || item.value == "") { return fallback; }
    return item.value;
}

@private func configured(path: String) -> String {
    if (path == "build.mode" || path == "build.debug") {
        let mode = setting("ELITE_BUILD_MODE", "Release");
        if (path == "build.debug") {
            if (mode == "Debug") { return "true"; }
            if (mode == "Release") { return "false"; }
        }
        return "BuildMode." + mode;
    }
    if (path == "target.os") {
        let os = nativeSetting("host.os");
        return "Platform." + setting("ELITE_TARGET_OS", os[9:len(os)]);
    }
    if (path == "target.arch") {
        let arch = nativeSetting("host.arch");
        return "Arch." + setting("ELITE_TARGET_ARCH", arch[5:len(arch)]);
    }
    if (path == "target.endian") {
        let order = nativeSetting("host.endian");
        return "Endian." + setting("ELITE_TARGET_ENDIAN", order[7:len(order)]);
    }
    if (path == "target.pointerWidth") {
        let arch = configured("target.arch");
        let width = "64";
        if (arch == "Arch.X86" || arch == "Arch.ARM" || arch == "Arch.RV32") { width = "32"; }
        return setting("ELITE_TARGET_POINTER_WIDTH", width);
    }
    if (path == "host.abi" || path == "target.abi") {
        let os = nativeSetting("host.os");
        if (path == "target.abi") { os = configured("target.os"); }
        let abi = "SysV";
        if (os == "Platform.Windows") { abi = "MSVC"; }
        if (os == "Platform.MacOS") { abi = "Darwin"; }
        if (path == "target.abi") { abi = setting("ELITE_TARGET_ABI", abi); }
        return "ABI." + abi;
    }
    return nativeSetting(path);
}

@private func cloneTree(state: ExpandState, id: Int, span: AstSpan, types: TemplateTypes, instance: String, field: String = "") -> Int {
    let t = state.analysis.tree;
    if (id == 0) { return 0; }
    let node = astNode(t, id);
    if (node.kind == "CallExpr" && instance == "" && pathOf(t, childOf(t, id, "callee")) == "build.features.contains") {
        let arg = childOf(t, id, "arguments");
        if (node.count != 2 || kindOf(t, arg) != "StringLiteral") { return fail(state, "Expected a feature name literal"); }
        let feature = textOf(t, arg, "value");
        if (feature == "" || contains(feature, ",")) { return fail(state, "Invalid feature name"); }
        let features = "," + setting("ELITE_BUILD_FEATURES", "") + ",";
        if (contains(features, "," + feature + ",")) { return namedValue(state, "true", span); }
        return namedValue(state, "false", span);
    }
    if (node.kind == "MemberExpr" && instance == "") {
        let setting = configured(pathOf(t, id));
        if (setting != "") { return namedValue(state, setting, span); }
    }
    if (node.kind == "Identifier" && field != "name" && field != "member" && field != "modifiers") {
        let typeKey = textOf(t, id, "name");
        if (types.contains(typeKey) && kindOf(t, types.getOr(typeKey, 0)) == "NamedType") {
            return namedValue(state, textOf(t, types.getOr(typeKey, 0), "name"), span);
        }
        let key = "$value$" + typeKey;
        if (types.contains(key)) {
            let bound = types.getOr(key, 0);
            if (bound < 0) { return fail(state, "Runtime binding in template argument: " + textOf(t, id, "name")); }
            return bound;
        }
    }
    if (node.kind == "NamedType") {
        let name = textOf(t, id, "name");
        if (types.contains(name)) { return cloneTree(state, types.getOr(name, 0), span, makeTemplateTypes(), ""); }
    }
    let fields = makeAstValues();
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.tag == "Child") {
            let nested = types;
            if (item.field == "body" && (node.kind == "ComptimeFor" || node.kind == "ForEachStmt")) {
                nested = types.clone();
                nested.erase("$value$" + declName(t, id));
            }
            if (item.field == "body" && (node.kind == "LambdaExpr" || node.kind == "FunctionDecl")) {
                nested = types.clone();
                let params = parameters(t, id);
                for (let j = 0; j < params.size(); j++) {
                    nested.erase("$value$" + declName(t, params.getOr(j, 0)));
                }
            }
            let child = cloneTree(state, item.child, span, nested, instance, item.field);
            if (child == 0 && item.child != 0) { return 0; }
            item = astChild(item.field, child);
        } else if (item.tag == "Text" && item.field == "name" && instance != "") {
            item = astText(item.field, renameKey(item.text, instance));
        }
        if (!fields.push(item)) { fail(state, "Cannot instantiate template"); return 0; }
    }
    let made = astMake(t, node.kind, span, fields);
    if (made.error != "") { fail(state, made.error); return 0; }
    if (node.kind == "IndexExpr") { return projectTuple(state, made.id); }
    return made.id;
}

@private func pathOf(t: AstTree, id: Int) -> String {
    if (kindOf(t, id) == "Identifier") { return textOf(t, id, "name"); }
    if (kindOf(t, id) != "MemberExpr") { return ""; }
    let prefix = pathOf(t, childOf(t, id, "object"));
    if (prefix == "") { return ""; }
    return prefix + "." + textOf(t, childOf(t, id, "member"), "name");
}

@private func knownTemplate(state: ExpandState, path: String) -> Bool {
    if (startsWith(path, "std.")) { return knownStandardTemplate(path[4:len(path)]); }
    return state.templates.contains(path);
}

@private func parseTemplate(state: ExpandState, path: String, source: String) -> Int {
    let file = indexSource(path, source);
    let fileId = addSource(state.files, file);
    if (fileId == 0) { return fail(state, "Cannot register template: " + path); }
    let parsed = parseScoped(state.grammar, file.text, 0, makeSyntaxScopes());
    if (parsed.roots.size() == 0) { return fail(state, path + ": unexpected input"); }
    let result = implode(state.analysis.tree, parsed, file.text, fileId, state.bindings);
    if (result.error != "") { return fail(state, path + ": " + result.error); }
    let program = astNode(state.analysis.tree, result.id);
    if (program.count != 1 || kindOf(state.analysis.tree, astAt(state.analysis.tree, result.id, 0).child) != "TemplateDecl") {
        return fail(state, path + " requires one template declaration");
    }
    let decl = astAt(state.analysis.tree, result.id, 0).child;
    state.analysis.templates.put(path, decl);
    return decl;
}

@private func lookupTemplate(state: ExpandState, path: String) -> Int {
    if (state.templates.contains(path)) {
        let found = state.templates.getOr(path, 0);
        if (found < 0) { return fail(state, "Ambiguous template: " + path); }
        return found;
    }
    if (state.analysis.templates.contains(path)) { return state.analysis.templates.getOr(path, 0); }
    if (!startsWith(path, "std.") || !knownStandardTemplate(path[4:len(path)])) {
        return fail(state, path + " is not a standard template");
    }
    return parseTemplate(state, path, standardTemplate(path[4:len(path)]));
}

@private func noteImport(state: ExpandState, path: String) -> Void {
    for (let i = 0; i < state.needed.size(); i++) {
        if (state.needed.getOr(i, "") == path) { return; }
    }
    state.needed.push(path);
}

@private func providerOf(path: String) -> String {
    if (path == "std.HashMap" || path == "std.HashSet") { return "std.hash"; }
    if (path == "std.Arena") { return "std.memory"; }
    return "";
}

// Capture the lexical environment at the application, before emitted functions
// move to module scope. A negative entry denotes a runtime-only binding.
@private func freezeValue(state: ExpandState, id: Int) -> Int {
    let t = state.analysis.tree;
    let bindings = makeTemplateTypes();
    for (let i = 0; i < state.locals.size(); i++) {
        let decl = state.locals.getOr(i, 0);
        let key = "$value$" + declName(t, decl);
        if (kindOf(t, decl) == "ConstDecl") {
            let init = childOf(t, decl, "initializer");
            bindings.put(key, cloneTree(state, init, astNode(t, init).span, bindings, ""));
        } else { bindings.put(key, -1); }
    }
    return cloneTree(state, id, astNode(t, id).span, bindings, "");
}

// Recover leading type and extent parameters from a fixed array value.
// The explicit and inferred spellings then share the same specialization key.
@private func arrayArguments(state: ExpandState, params: Symbols, args: Symbols, span: AstSpan) -> Symbols {
    let t = state.analysis.tree;
    let missing = params.size() - args.size();
    if (missing <= 0 || args.size() == 0) { return args; }
    let formal = childOf(t, params.getOr(missing, 0), "type");
    if (kindOf(t, formal) != "ArrayType") { return args; }
    let value = freezeValue(state, valueSyntax(state, args.getOr(0, 0), span));
    if (value == 0) { return args; }
    let actual = evaluateConstant(evaluationScope(state, value), value);
    if (arrayElement(actual.kind) == "") { return args; }
    let result = makeSymbols();
    for (let i = 0; i < missing; i++) {
        let key = declName(t, params.getOr(i, 0));
        let part = "";
        if (key == textOf(t, childOf(t, formal, "element"), "name")) { part = arrayElement(actual.kind); }
        if (key == textOf(t, childOf(t, formal, "size"), "name")) { part = arrayShape(actual.kind); }
        if (part == "") { return args; }
        result.push(typeArgument(state, namedValue(state, part, span)));
    }
    for (let i = 0; i < args.size(); i++) { result.push(args.getOr(i, 0)); }
    return result;
}

@private func application(state: ExpandState, app: Int, span: AstSpan) -> String {
    let t = state.analysis.tree;
    let path = textOf(t, app, "name");
    let args = makeSymbols();
    let node = astNode(t, app);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, app, i);
        if (item.field != "arguments") { continue; }
        let rewritten = rewriteNode(state, item.child);
        if (rewritten == 0) { return ""; }
        args.push(rewritten);
    }
    let params = makeSymbols();
    if (state.templates.contains(path)) {
        params = parameters(t, state.templates.getOr(path, 0));
        args = arrayArguments(state, params, args, span);
    }
    // Anonymous declarations are local to a file. Only standard templates
    // with primitive arguments have a file-independent identity here.
    let shared = startsWith(path, "std.");
    let key = path + "(";
    // Qualified and unqualified imports may refer to one declaration.
    if (state.templates.contains(path)) { key = toString(state.templates.getOr(path, 0)) + "("; }
    for (let i = 0; i < args.size(); i++) {
        if (i > 0) { key = key + ","; }
        let arg = args.getOr(i, 0);
        let part = typeSyntax(t, arg);
        if (kindOf(t, arg) == "ValueArgument" || contains(part, "<unsupported type>")) {
            shared = false;
            let frozen = freezeValue(state, arg);
            if (frozen == 0) { return ""; }
            part = astPrint(t, frozen);
        }
        if (params.size() == args.size()) {
            let formal = annotation(t, params.getOr(i, 0), "type");
            if (formal != "Type" || kindOf(t, arg) == "ApplyType") {
                let expr = freezeValue(state, valueSyntax(state, arg, span));
                if (expr == 0) { return ""; }
                let value = evaluateConstant(evaluationScope(state, expr), expr);
                if (formal == "Type" && value.kind == "Type" && scalarType(value.text)) {
                    part = value.text;
                    args.set(i, typeArgument(state, namedValue(state, part, span)));
                } else if (formal == "Int" && value.kind == "Int") {
                    part = toString(value.number);
                    args.set(i, typeArgument(state, namedValue(state, part, span)));
                } else if (formal == "Bool" && value.kind == "Bool") {
                    part = "false";
                    if (value.number != 0) { part = "true"; }
                } else if (formal == "String" && value.kind == "String") {
                    part = value.text;
                }
            }
        }
        if (!scalarType(part)) { shared = false; }
        key = key + toString(len(part)) + ":" + part;
    }
    key = key + ")";
    if (state.anonymous.contains(key)) { return state.anonymous.getOr(key, ""); }
    let name = "$template" + toString(fileOf(t, app)) + "_" + toString(nextSerial(state));
    state.anonymous.put(key, name);
    if (shared) { state.analysis.names.imports.put("template:" + name, key); }
    if (!expandInto(state, path, name, args, span)) { return ""; }
    return name;
}

@private func typeArgument(state: ExpandState, id: Int) -> Int {
    let t = state.analysis.tree;
    let kind = kindOf(t, id);
    if (kind == "IntLiteral") {
        let fields = makeAstValues();
        fields.push(astText("name", toString(Int(astGet(t, id, "value").number))));
        let made = astMake(t, "NamedType", astNode(t, id).span, fields);
        if (made.error != "") { fail(state, made.error); return 0; }
        return made.id;
    }
    if (kind == "CallExpr") {
        let fields = makeAstValues();
        fields.push(astText("name", pathOf(t, childOf(t, id, "callee"))));
        let node = astNode(t, id);
        for (let i = 0; i < node.count; i++) {
            let item = astAt(t, id, i);
            if (item.field != "arguments") { continue; }
            let arg = typeArgument(state, item.child);
            if (arg == 0) { return 0; }
            fields.push(astChild("arguments", arg));
        }
        let made = astMake(t, "ApplyType", astNode(t, id).span, fields);
        if (made.error != "") { fail(state, made.error); return 0; }
        return made.id;
    }
    let path = pathOf(t, id);
    if (path == "") {
        let fields = makeAstValues();
        fields.push(astChild("expression", id));
        return astMake(t, "ValueArgument", astNode(t, id).span, fields).id;
    }
    for (let i = state.locals.size() - 1; i >= 0; i--) {
        let decl = state.locals.getOr(i, 0);
        if (declName(t, decl) != path) { continue; }
        let init = childOf(t, decl, "initializer");
        let alias = canonicalType(textOf(t, init, "name"));
        if (kindOf(t, init) == "Identifier" && scalarType(alias)) { path = alias; }
        break;
    }
    let enclosing = currentEnclosing(state);
    if (enclosing.contains(path)) {
        return cloneTree(state, enclosing.getOr(path, 0), astNode(t, id).span, makeTemplateTypes(), "");
    }
    let fields = makeAstValues();
    fields.push(astText("name", path));
    let made = astMake(t, "NamedType", astNode(t, id).span, fields);
    if (made.error != "") { fail(state, made.error); return 0; }
    return made.id;
}

// Evaluate before registerUnit so discarded declarations cannot enter the
// program. The temporary analysis sees only unconditional declarations.
@private func branchExpression(state: ExpandState, id: Int) -> Int {
    return cloneTree(state, id, astNode(state.analysis.tree, id).span, currentEnclosing(state), "");
}

@private func evaluationScope(state: ExpandState, id: Int) -> Scope {
    let t = state.analysis.tree;
    let a = analysis(t);
    registerUnit(a, state.root);
    let scope = Scope(a, fileOf(t, id), makeAssigned(), state.locals, makeAssigned(), "",
                      false, true, loopPaths(false), makeTypeArgs(), makeNodeTypes());
    for (let i = 0; i < a.functions.size(); i++) { classifyMetadata(scope, a.functions.getOr(i, 0)); }
    return scope;
}

@private func selectBranch(state: ExpandState, id: Int) -> Int {
    let t = state.analysis.tree;
    let scope = evaluationScope(state, id);
    if (kindOf(t, id) == "ComptimeIf") {
        let condition = evaluateConstant(scope, branchExpression(state, childOf(t, id, "condition")));
        if (condition.kind != "Bool") { return fail(state, "@comptime if requires a compile-time Bool"); }
        if (condition.number != 0) { return childOf(t, id, "thenBranch"); }
        let other = childOf(t, id, "elseBranch");
        if (other != 0) { return other; }
        return astMake(t, "Block", astNode(t, id).span, makeAstValues()).id;
    }
    let value = evaluateConstant(scope, branchExpression(state, childOf(t, id, "subject")));
    if (value.kind == "error" || value.kind == "") { return fail(state, "Expected compile-time match subject"); }
    let node = astNode(t, id);
    for (let i = 0; i < node.count; i++) {
        let field = astAt(t, id, i);
        if (field.field != "arms") { continue; }
        let pattern = childOf(t, field.child, "pattern");
        if (pathOf(t, pattern) == "_") {
            if (i + 1 != node.count) { return fail(state, "Wildcard must be last"); }
            return childOf(t, field.child, "body");
        }
        let test = evaluateConstant(scope, branchExpression(state, pattern));
        if (test.kind != value.kind) { return fail(state, "Compile-time pattern type mismatch"); }
        if (test.text == value.text && test.number == value.number) { return childOf(t, field.child, "body"); }
    }
    return fail(state, "No matching compile-time arm");
}

@private func tupleCall(t: AstTree, id: Int) -> Bool {
    return kindOf(t, id) == "CallExpr" && pathOf(t, childOf(t, id, "callee")) == "Tuple";
}

@private func projectTuple(state: ExpandState, id: Int) -> Int {
    let t = state.analysis.tree;
    let object = childOf(t, id, "object");
    if (!tupleCall(t, object)) { return id; }
    let index = childOf(t, id, "indices");
    if (kindOf(t, index) != "IntLiteral" || astNode(t, id).count != 2) {
        return fail(state, "Expected constant tuple index");
    }
    let slot = Int(astGet(t, index, "value").number);
    if (slot < 0 || slot >= astNode(t, object).count - 1) { return fail(state, "Tuple index out of bounds"); }
    return astGet(t, object, "arguments", slot).child;
}

@private func unroll(state: ExpandState, id: Int, declarations: Bool) -> Int {
    let t = state.analysis.tree;
    let span = astNode(t, id).span;
    let iterable = branchExpression(state, childOf(t, id, "iterable"));
    let tuple = tupleCall(t, iterable);
    let count = astNode(t, iterable).count - 1;
    let scope = evaluationScope(state, id);
    let data = makeFolded();
    if (!tuple) {
        let value = evaluateConstant(scope, iterable);
        if (value.text != "array") { return fail(state, "Expected a compile-time array"); }
        data = scope.analysis.meta.objects.getOr(value.number, makeFolded());
        count = data.size();
    }
    let fields = makeAstValues();
    for (let i = 0; i < count; i++) {
        if (state.iterations.size() >= 100000) { return fail(state, "Compile-time iteration limit exceeded"); }
        state.iterations.push(id);
        let element = 0;
        if (tuple) { element = astGet(t, iterable, "arguments", i).child; }
        else if (kindOf(t, iterable) == "ListNode") { element = astAt(t, iterable, i).child; }
        else {
            let value = data.getOr(i, RuleValue("", "", 0));
            let literal = makeAstValues();
            if (value.kind == "String") {
                literal.push(astText("value", value.text));
                element = astMake(t, "StringLiteral", span, literal).id;
            } else if (value.kind == "Bool" || value.kind == "Int") {
                literal.push(astInteger("value", Int64(value.number)));
                element = astMake(t, value.kind + "Literal", span, literal).id;
            } else {
                literal.push(astChild("object", iterable));
                literal.push(astChild("indices", namedValue(state, toString(i), span)));
                element = astMake(t, "IndexExpr", span, literal).id;
            }
        }
        let values = makeTemplateTypes();
        values.put("$value$" + declName(t, id), element);
        let body = cloneTree(state, childOf(t, id, "body"), span, values, "");
        if (body == 0) { return 0; }
        if (declarations) {
            for (let j = 0; j < astNode(t, body).count; j++) { fields.push(astAt(t, body, j)); }
        } else { fields.push(astChild("statements", body)); }
    }
    let block = astMake(t, "Block", span, fields);
    if (block.error != "") { return fail(state, block.error); }
    return block.id;
}

@private func selectDecls(state: ExpandState, id: Int, out: Symbols) -> Bool {
    let t = state.analysis.tree;
    let kind = kindOf(t, id);
    if (kind != "ComptimeIf" && kind != "ComptimeMatch" && kind != "ComptimeFor") { return out.push(id); }
    let block = 0;
    if (kind == "ComptimeFor") { block = unroll(state, id, true); }
    else { block = selectBranch(state, id); }
    if (block == 0) { return false; }
    let node = astNode(t, block);
    for (let i = 0; i < node.count; i++) {
        let child = astAt(t, block, i).child;
        if (kindOf(t, child) == "ImportDecl") { noteImport(state, textOf(t, child, "path")); }
        if (!selectDecls(state, child, out)) { return false; }
    }
    return true;
}

@private func namedValue(state: ExpandState, name: String, span: AstSpan) -> Int {
    let t = state.analysis.tree;
    let n = parseInt(name);
    let fields = makeAstValues();
    if (name == "true" || name == "false") {
        let flag = 0;
        if (name == "true") { flag = 1; }
        fields.push(astInteger("value", Int64(flag)));
        return astMake(t, "BoolLiteral", span, fields).id;
    }
    if (n.ok) {
        fields.push(astInteger("value", Int64(n.value)));
        return astMake(t, "IntLiteral", span, fields).id;
    }
    let start = 0;
    let result = 0;
    for (let i = 0; i <= len(name); i++) {
        if (i < len(name) && view(name).byteAt(i) != 46) { continue; }
        let part = makeAstValues();
        part.push(astText("name", name[start:i]));
        let ident = astMake(t, "Identifier", span, part).id;
        if (result == 0) { result = ident; }
        else {
            let member = makeAstValues();
            member.push(astChild("object", result));
            member.push(astChild("member", ident));
            result = astMake(t, "MemberExpr", span, member).id;
        }
        start = i + 1;
    }
    return result;
}

@private func valueSyntax(state: ExpandState, arg: Int, span: AstSpan) -> Int {
    let t = state.analysis.tree;
    if (kindOf(t, arg) == "ValueArgument") { return childOf(t, arg, "expression"); }
    let name = textOf(t, arg, "name");
    let setting = configured(name);
    if (setting != "") { name = setting; }
    let result = namedValue(state, name, span);
    let fields = makeAstValues();
    if (kindOf(t, arg) != "ApplyType") { return result; }
    fields.push(astChild("callee", result));
    let node = astNode(t, arg);
    for (let i = 0; i < node.count; i++) {
        let part = astAt(t, arg, i);
        if (part.field == "arguments") { fields.push(astChild("arguments", valueSyntax(state, part.child, span))); }
    }
    return astMake(t, "CallExpr", span, fields).id;
}

@private func rewriteNode(state: ExpandState, id: Int) -> Int {
    let t = state.analysis.tree;
    if (id == 0 || errorOf(state) != "") { return id; }
    let node = astNode(t, id);
    if (node.kind == "ComptimeFor") { return rewriteNode(state, unroll(state, id, false)); }
    if (node.kind == "ComptimeIf" || node.kind == "ComptimeMatch") {
        return rewriteNode(state, selectBranch(state, id));
    }
    if (node.kind == "StructDecl" || node.kind == "NamespaceDecl") {
        let body = childOf(t, id, "body");
        let block = astNode(t, body);
        let changed = false;
        let declarations = makeSymbols();
        for (let i = 0; i < block.count; i++) {
            let child = astAt(t, body, i).child;
            let kind = kindOf(t, child);
            if (kind == "ComptimeIf" || kind == "ComptimeMatch" || kind == "ComptimeFor") { changed = true; }
            if (!selectDecls(state, child, declarations)) { return 0; }
        }
        if (changed) {
            let items = makeAstValues();
            for (let i = 0; i < declarations.size(); i++) { items.push(astChild("statements", declarations.getOr(i, 0))); }
            let updated = astMake(t, "Block", block.span, items);
            if (updated.error != "") { return fail(state, updated.error); }
            let fields = makeAstValues();
            let label = childOf(t, id, "name");
            if (label != 0) { fields.push(astChild("name", label)); }
            fields.push(astChild("body", updated.id));
            let result = astRebuild(t, id, fields);
            if (result.error != "") { return fail(state, result.error); }
            return rewriteNode(state, result.id);
        }
    }
    if (node.kind == "ApplyType" && knownTemplate(state, textOf(t, id, "name"))) {
        let name = application(state, id, node.span);
        if (name == "") { return 0; }
        let fields = makeAstValues();
        fields.push(astText("name", name));
        let made = astMake(t, "NamedType", node.span, fields);
        if (made.error != "") { fail(state, made.error); return 0; }
        return made.id;
    }
    if (node.kind == "CallExpr") {
        let callee = childOf(t, id, "callee");
        if (kindOf(t, callee) == "CallExpr") {
            let family = pathOf(t, childOf(t, callee, "callee"));
            if (knownTemplate(state, family)) {
                let app = typeArgument(state, callee);
                if (app == 0) { return 0; }
                let name = application(state, app, node.span);
                if (name == "") { return 0; }
                let factory = name;
                if (state.factories.contains(name)) { factory = "make" + name; }
                let identFields = makeAstValues();
                identFields.push(astText("name", factory));
                let ident = astMake(t, "Identifier", astNode(t, callee).span, identFields);
                if (ident.error != "") { fail(state, ident.error); return 0; }
                let fields = makeAstValues();
                fields.push(astChild("callee", ident.id));
                for (let i = 0; i < node.count; i++) {
                    let item = astAt(t, id, i);
                    if (item.field != "arguments") { continue; }
                    let arg = rewriteNode(state, item.child);
                    if (arg == 0 && item.child != 0) { return 0; }
                    fields.push(astChild("arguments", arg));
                }
                let made = astMake(t, "CallExpr", node.span, fields);
                if (made.error != "") { fail(state, made.error); return 0; }
                return made.id;
            }
        }
    }
    let saved = state.locals.size();
    if (node.kind == "FunctionDecl" || node.kind == "LambdaExpr") {
        let params = parameters(t, id);
        for (let i = 0; i < params.size(); i++) { state.locals.push(params.getOr(i, 0)); }
    }
    let fields = makeAstValues();
    let changed = false;
    for (let i = 0; i < node.count; i++) {
        let item = astAt(t, id, i);
        if (item.tag == "Child") {
            let child = rewriteNode(state, item.child);
            if (errorOf(state) != "") { return 0; }
            if (node.kind == "Block" && (kindOf(t, child) == "ConstDecl" || kindOf(t, child) == "VarDecl")) {
                state.locals.push(child);
            }
            if (child != item.child) {
                item = astChild(item.field, child);
                changed = true;
            }
        }
        if (!fields.push(item)) { fail(state, "Cannot rewrite template syntax"); return 0; }
    }
    while (state.locals.size() > saved) { state.locals.pop(); }
    if (!changed) { return id; }
    let made = astMake(t, node.kind, node.span, fields);
    if (made.error != "") { fail(state, made.error); return 0; }
    return made.id;
}

@private func collectEmit(state: ExpandState, id: Int) -> Bool {
    let t = state.analysis.tree;
    let kind = kindOf(t, id);
    if (kind == "StdSpecialization" || kind == "RecordSpecialization") {
        let path = textOf(t, childOf(t, id, "family"), "name");
        if (kind == "StdSpecialization" && !startsWith(path, "std.")) { path = "std." + path; }
        if (knownTemplate(state, path)) {
            let args = makeSymbols();
            let node = astNode(t, id);
            for (let i = 0; i < node.count; i++) {
                let item = astAt(t, id, i);
                if (item.field != "arguments") { continue; }
                let rewritten = rewriteNode(state, item.child);
                if (rewritten == 0) { return false; }
                args.push(rewritten);
            }
            return expandInto(state, path, declName(t, id), args, astNode(t, id).span);
        }
    }
    if (kind == "TemplateDecl") { return true; }
    let rewritten = rewriteNode(state, id);
    if (rewritten == 0 && errorOf(state) != "") { return false; }
    return state.emitted.push(rewritten);
}

// A named function contributes structural evidence for omitted leading types.
// Resolve against its declaration, without evaluating its runtime body.
@private func functionEvidence(state: ExpandState, pattern: String, arg: Int, bindings: TypeArgs) -> Bool {
    let t = state.analysis.tree;
    let name = textOf(t, arg, "name");
    let matched = 0;
    let candidates = 0;
    let chosen = makeTypeArgs();
    for (let i = 0; i < state.selected.size(); i++) {
        let fn = bareDecl(t, state.selected.getOr(i, 0));
        if (kindOf(t, fn) != "FunctionDecl" || declName(t, fn) != name) { continue; }
        candidates++;
        let parts = makeTypeParts();
        let generic = makeTypeArgs();
        let params = parameters(t, fn);
        for (let j = 0; j < params.size(); j++) {
            let param = params.getOr(j, 0);
            let ty = annotation(t, param, "type");
            if (ty == "Type") { generic.put(declName(t, param), ""); }
            else { parts.push(ty); }
        }
        parts.push(annotation(t, fn, "result"));
        let trial = bindings.clone();
        let actual = appliedName(parts, "Fn");
        if (generic.size() > 0) {
            if (!matchShape(generic, actual, applyTypes(trial, pattern))) { continue; }
        } else if (!matchShape(trial, pattern, actual)) { continue; }
        matched++;
        chosen = trial;
    }
    if (candidates == 0) { return true; }
    if (matched != 1) { fail(state, "Expected one matching function for " + name); return false; }
    for (let i = 0; i < chosen.size(); i++) {
        let key = chosen.keyOr(i, "");
        bindings.put(key, chosen.getOr(key, ""));
    }
    return true;
}

@private func validArgument(state: ExpandState, expected: String, value: Int) -> Bool {
    let t = state.analysis.tree;
    if (arrayElement(expected) != "" && kindOf(t, value) == "ListNode") {
        let node = astNode(t, value);
        if (node.count != fixedLength(arrayShape(expected))) { return false; }
        for (let i = 0; i < node.count; i++) {
            if (!validArgument(state, arrayElement(expected), astAt(t, value, i).child)) { return false; }
        }
        return true;
    }
    if (startsWith(expected, "Fn(")) { return true; }
    if (startsWith(expected, "Tuple(")) {
        let parts = typeParts(expected);
        if (!tupleCall(t, value) || parts.size() + 1 != astNode(t, value).count) { return false; }
        for (let i = 0; i < parts.size(); i++) {
            if (!validArgument(state, parts.getOr(i, ""), astGet(t, value, "arguments", i).child)) { return false; }
        }
        return true;
    }
    let actual = evaluateConstant(evaluationScope(state, value), value);
    if (actual.kind == "error" || actual.kind == "") { return false; }
    return actual.kind == expected || (actual.kind == "Int" && numericWidth(expected) > 0);
}

@private func expandInto(state: ExpandState, path: String, name: String, args: Symbols, span: AstSpan) -> Bool {
    let decl = lookupTemplate(state, path);
    if (decl == 0) { return false; }
    let t = state.analysis.tree;
    let params = parameters(t, decl);
    let missing = params.size() - args.size();
    if (missing < 0) { fail(state, path + " has wrong type argument count"); return false; }
    let evidence = makeTypeArgs();
    for (let i = 0; i < missing; i++) {
        let param = params.getOr(i, 0);
        if (annotation(t, param, "type") != "Type") { fail(state, "Cannot infer " + declName(t, param)); return false; }
        evidence.put(declName(t, param), "");
    }
    for (let i = missing; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        let formal = annotation(t, param, "type");
        let arg = args.getOr(i - missing, 0);
        if (formal == "Type") { evidence.put(declName(t, param), typeSyntax(t, arg)); }
        if (startsWith(formal, "Fn(") && !functionEvidence(state, formal, arg, evidence)) { return false; }
    }
    if (state.active.contains(path)) { fail(state, path + " has a cyclic template dependency"); return false; }
    let types = makeTemplateTypes();
    for (let i = 0; i < missing; i++) {
        let key = declName(t, params.getOr(i, 0));
        let actual = evidence.getOr(key, "");
        if (actual == "") { fail(state, "Cannot infer " + key); return false; }
        let fields = makeAstValues();
        fields.push(astText("name", actual));
        types.put(key, astMake(t, "NamedType", span, fields).id);
    }
    state.active.add(path);
    for (let i = missing; i < params.size(); i++) {
        let param = params.getOr(i, 0);
        let key = declName(t, param);
        if (annotation(t, param, "type") == "Type") { types.put(key, args.getOr(i - missing, 0)); }
        else {
            let value = valueSyntax(state, args.getOr(i - missing, 0), span);
            let syntax = cloneTree(state, childOf(t, param, "type"), span, types, "");
            let expected = applyTypes(evidence, typeSyntax(t, syntax));
            value = freezeValue(state, value);
            if (value == 0) { return false; }
            if (kindOf(t, value) == "LambdaExpr") {
                if (!startsWith(expected, "Fn(")) { fail(state, "Expected Fn parameter"); return false; }
                noteType(state.analysis, value, expected);
            } else if (!validArgument(state, expected, value)) {
                fail(state, "Expected a compile-time " + expected + " for " + key);
                return false;
            }
            types.put("$value$" + key, value);
        }
    }
    state.enclosing.push(types);
    let provider = providerOf(path);
    if (provider != "") { noteImport(state, provider); }
    let body = childOf(t, decl, "body");
    let node = astNode(t, body);
    let declarations = makeSymbols();
    for (let i = 0; i < node.count; i++) {
        if (!selectDecls(state, astAt(t, body, i).child, declarations)) {
            state.enclosing.pop(); state.active.erase(path); return false;
        }
    }
    // Match the host expander. Self and __ helpers keep legacy free overloads.
    let scoped = false;
    let hasDefault = false;
    if (!startsWith(path, "std.")) {
        for (let i = 0; i < declarations.size(); i++) {
            let item = bareDecl(t, declarations.getOr(i, 0));
            let kind = kindOf(t, item);
            if (kind != "StructDecl" && kind != "FunctionDecl") { continue; }
            let id = declName(t, item);
            if (id == "Self") { hasDefault = true; }
            if (kind != "StructDecl") { continue; }
            if (!endsWith(id, "Self") && find(view(id), "__") < 0) { scoped = true; }
        }
    }
    let members = makeAstValues();
    for (let i = 0; i < declarations.size(); i++) {
        let cloned = cloneTree(state, declarations.getOr(i, 0), span, types, name);
        if (cloned == 0) { state.enclosing.pop(); state.active.erase(path); return false; }
        if (kindOf(t, cloned) == "ImportDecl") { noteImport(state, textOf(t, cloned, "path")); }
        if (kindOf(t, cloned) == "FunctionDecl" && declName(t, cloned) == "make" + name) {
            state.factories.add(name);
        }
        let kind = kindOf(t, cloned);
        if (scoped && kind != "ImportDecl" && kind != "StdSpecialization" && kind != "RecordSpecialization") {
            let member = rewriteNode(state, cloned);
            if (member == 0) { state.enclosing.pop(); state.active.erase(path); return false; }
            members.push(astChild("statements", member));
            continue;
        }
        if (!collectEmit(state, cloned)) { state.enclosing.pop(); state.active.erase(path); return false; }
    }
    state.enclosing.pop();
    state.active.erase(path);
    if (scoped) {
        let block = astMake(t, "Block", span, members);
        if (block.error != "") { fail(state, block.error); return false; }
        let label = makeAstValues();
        let scopeName = name;
        if (hasDefault) { scopeName = "$instance$" + name; }
        label.push(astText("name", scopeName));
        let ident = astMake(t, "Identifier", span, label);
        if (ident.error != "") { fail(state, ident.error); return false; }
        let fields = makeAstValues();
        fields.push(astChild("name", ident.id));
        fields.push(astChild("body", block.id));
        let space = astMake(t, "NamespaceDecl", span, fields);
        if (space.error != "") { fail(state, space.error); return false; }
        return state.emitted.push(space.id);
    }
    return true;
}

func expandTemplates(a: Analysis, grammar: LR, bindings: Bindings, files: SourceFiles, root: Int, needed: SourceNames) -> AstResult {
    let state = ExpandState(a, grammar, bindings, files, makeTemplateDecls(), makeTemplateNames(),
                            makeActiveTemplates(), makeActiveTemplates(), needed, makeEmittedDecls(),
                            makeSourceNames(), makeSymbols(), makeEnclosingStack(), root, makeSymbols(), makeSymbols(), makeSymbols());
    let t = a.tree;
    let node = astNode(t, root);
    let declarations = state.selected;
    for (let i = 0; i < node.count; i++) {
        if (!selectDecls(state, astAt(t, root, i).child, declarations)) { return AstResult(0, errorOf(state)); }
    }
    // Dependencies are expanded in postorder. Only expose direct imports.
    let owner = toString(fileOf(t, root)) + ":";
    for (let i = 0; i < a.templates.size(); i++) {
        if (!startsWith(a.templates.keyOr(i, ""), "$export$")) { continue; }
        let decl = a.templates.valueOr(i, 0);
        let key = owner + toString(fileOf(t, decl));
        if (!a.names.imports.contains(key)) { continue; }
        let qualifier = a.names.imports.getOr(key, "");
        let name = declName(t, decl);
        if (qualifier != "") { state.templates.put(qualifier + "." + name, decl); }
        if (state.templates.contains(name)) { state.templates.put(name, -1); }
        else { state.templates.put(name, decl); }
    }
    for (let i = 0; i < declarations.size(); i++) {
        let raw = declarations.getOr(i, 0);
        let stmt = bareDecl(t, raw);
        if (kindOf(t, stmt) != "TemplateDecl") { continue; }
        let name = declName(t, stmt);
        state.templates.put(name, stmt);
        if (!privateDecl(a, raw)) { a.templates.put("$export$" + owner + name, stmt); }
    }
    for (let i = 0; i < declarations.size(); i++) {
        if (!collectEmit(state, declarations.getOr(i, 0))) { return AstResult(0, errorOf(state)); }
    }
    let fields = makeAstValues();
    for (let i = 0; i < state.emitted.size(); i++) {
        if (!fields.push(astChild("statements", state.emitted.getOr(i, 0)))) {
            return AstResult(0, "Cannot rebuild specialized program");
        }
    }
    return astMake(t, "Program", astNode(t, root).span, fields);
}

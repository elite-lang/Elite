// Logical views of source code. Syntax retains the original binding context.
struct NodeInfo {
    let syntax: Syntax;
    let kind: String;
    let line: Int;
    let column: Int;
}

struct FunctionInfo {
    let node: NodeInfo;
    let name: String;
    let parameterCount: Int;
    let result: Syntax;
    let hasBody: Bool;
}

struct ParameterInfo {
    let node: NodeInfo;
    let name: String;
    let annotation: Syntax;
    let hasDefault: Bool;
}

func describeNode(s: Syntax) -> NodeInfo {
    return NodeInfo(s, s.kind, s.line, s.column);
}

func describeFunction(s: Syntax) -> FunctionInfo {
    if (s.kind != "Elite.FunctionDecl") {
        return syntaxError("describeFunction expects a function declaration");
    }
    return FunctionInfo(describeNode(s), s.child("name").text("name"),
        s.fieldSize("parameters"), s.child("result"), s.fieldSize("body") != 0);
}

func parameterAt(fn: FunctionInfo, index: Int) -> ParameterInfo {
    let p = fn.node.syntax.child("parameters", index);
    return ParameterInfo(describeNode(p), p.child("name").text("name"),
        p.child("type"), p.fieldSize("defaultValue") != 0);
}

// Semantic views keep type identity separate from the printable name.
struct TypeInfo {
    let identity: Type;
    let name: String;
}

struct IntegerInfo {
    let base: TypeInfo;
    let bits: Int;
    let signed: Bool;
}

struct RecordInfo {
    let base: TypeInfo;
    let members: Fields;
}

struct FieldInfo {
    let descriptor: Field;
    let name: String;
    let valueType: TypeInfo;
    let writable: Bool;
}

func describeType(T: Type) -> TypeInfo {
    return TypeInfo(T, typeName(T));
}

func describeInteger(T: Type) -> IntegerInfo {
    if (!isInteger(T)) { return syntaxError("describeInteger expects an integer type"); }
    return IntegerInfo(describeType(T), bitWidth(T), isSigned(T));
}

func describeRecord(T: Type) -> RecordInfo {
    return RecordInfo(describeType(T), fields(T));
}

func fieldAt(r: RecordInfo, index: Int) -> FieldInfo {
    let f = r.members[index];
    return FieldInfo(f, f.name, describeType(f.type), f.writable);
}

struct CallInfo {
    let node: NodeInfo;
    let callee: Syntax;
    let argumentCount: Int;
}

struct BinaryInfo {
    let node: NodeInfo;
    let op: String;
    let left: Syntax;
    let right: Syntax;
}

func bodyOf(fn: FunctionInfo) -> Syntax {
    if (!fn.hasBody) { return syntaxError("Function has no body"); }
    return fn.node.syntax.child("body");
}

func returnValue(s: Syntax) -> Syntax {
    if (s.kind != "Elite.ReturnStmt") { return syntaxError("Expected a return statement"); }
    if (s.fieldSize("value") == 0) { return syntaxError("Return has no value"); }
    return s.child("value");
}

func describeCall(s: Syntax) -> CallInfo {
    if (s.kind != "Elite.CallExpr") { return syntaxError("Expected a call expression"); }
    return CallInfo(describeNode(s), s.child("callee"), s.fieldSize("arguments"));
}

func argumentAt(call: CallInfo, index: Int) -> Syntax {
    return call.node.syntax.child("arguments", index);
}

func describeBinary(s: Syntax) -> BinaryInfo {
    if (s.kind != "Elite.BinaryExpr") { return syntaxError("Expected a binary expression"); }
    return BinaryInfo(describeNode(s), s.text("op"), s.child("left"), s.child("right"));
}

struct BlockInfo {
    let node: NodeInfo;
    let statementCount: Int;
}

func describeBlock(s: Syntax) -> BlockInfo {
    if (s.kind != "Elite.Block") { return syntaxError("Expected a statement block"); }
    return BlockInfo(describeNode(s), s.fieldSize("statements"));
}

func statementAt(block: BlockInfo, index: Int) -> Syntax {
    return block.node.syntax.child("statements", index);
}

struct FloatInfo {
    let base: TypeInfo;
    let bits: Int;
}

func describeFloat(T: Type) -> FloatInfo {
    if (!isFloat(T)) { return syntaxError("describeFloat expects a floating-point type"); }
    return FloatInfo(describeType(T), bitWidth(T));
}

// Direct package imports in source order. Keep repeated sites for diagnostics.
struct ImportInfo {
    let node: NodeInfo;
    let path: String;
}

struct ImportList {
    let sites: Syntax;
    let count: Int;
}

func describeImport(s: Syntax) -> ImportInfo {
    if (s.kind != "Elite.ImportDecl") { return syntaxError("Expected a package import"); }
    return ImportInfo(describeNode(s), s.text("path"));
}

func directImports(s: Syntax) -> ImportList {
    if (s.kind != "Elite.Program" && s.kind != "Elite.Block") {
        return syntaxError("directImports expects a program or block");
    }
    let sites = s;
    let i = s.fieldSize("statements");
    while (i > 0) {
        i = i - 1;
        if (s.child("statements", i).kind != "Elite.ImportDecl") {
            sites = sites.withoutChild("statements", i);
        }
    }
    return ImportList(sites, sites.fieldSize("statements"));
}

func importAt(imports: ImportList, index: Int) -> ImportInfo {
    if (index < 0 || index >= imports.count) { return syntaxError("Import index out of range"); }
    return describeImport(imports.sites.child("statements", index));
}

// A package entry starts with its logical name, followed by direct imports.
func packageName(entry: Syntax) -> String {
    if (entry.kind != "Elite.Block" || entry.childCount == 0) {
        return syntaxError("Expected a nonempty package block");
    }
    if (entry[0].kind != "Elite.ExprStmt") { return syntaxError("Expected a package name"); }
    if (entry[0].child("expression").kind != "Elite.StringLiteral") {
        return syntaxError("Expected a package block starting with a string name");
    }
    return entry[0].child("expression").text("value");
}

@private func packageIndex(entries: Syntax, name: String) -> Int {
    let i = 0;
    while (i < entries.childCount) {
        if (packageName(entries[i]) == name) { return i; }
        i = i + 1;
    }
    return -1;
}

@private func visitPackage(project: Syntax, name: String, stack: Syntax, done: Syntax, path: String) -> Syntax {
    if (packageIndex(done, name) >= 0) { return done; }
    if (packageIndex(stack, name) >= 0) { return syntaxError("Import cycle: " + path + name); }
    let index = packageIndex(project, name);
    if (index < 0) { return syntaxError("Missing package: " + path + name); }
    let entry = project[index];
    let active = stack.appendChild("statements", entry);
    let order = done;
    let i = 1;
    while (i < entry.childCount) {
        order = visitPackage(project, describeImport(entry[i]).path, active, order, path + name + " -> ");
        i = i + 1;
    }
    return order.appendChild("statements", entry);
}

func packageOrder(project: Syntax, root: String) -> Syntax {
    if (project.kind != "Elite.Block") { return syntaxError("Expected a package manifest block"); }
    // Derive an empty list in the caller's syntax context.
    let empty = project;
    while (empty.childCount > 0) {
        let entry = empty[empty.childCount - 1];
        let name = packageName(entry);
        if (name == "") { return syntaxError("Empty package name"); }
        if (packageIndex(project, name) != empty.childCount - 1) {
            return syntaxError("Duplicate package: " + name);
        }
        if (directImports(entry).count != entry.childCount - 1) {
            return syntaxError("Expected only imports after package name: " + name);
        }
        empty = empty.withoutChild("statements", empty.childCount - 1);
    }
    return visitPackage(project, root, empty, empty, "");
}

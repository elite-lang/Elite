import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;

specialize NodeTypes = std.Map(Int, String);
specialize NodeRefs = std.Map(Int, Int);
specialize Symbols = std.Vector(Int);
specialize Assigned = std.Set(Int);
struct Issue { let node: Int; let message: String; }
specialize Issues = std.Vector(Issue);

// IDs refer to one shared AST arena. Bindings map each use to a declaration,
// including the selected overload, without modifying the source tree.
struct Instance { let fn: Int; let actual: TypeArgs; }
specialize Instances = std.Vector(Instance);
specialize ImportsByFile = std.Map(Int, Assigned);

// Specializations share the template AST but never share substitutions.
struct RecordLayout { let body: Int; let args: TypeArgs; }
specialize RecordLayouts = std.Map(Int, RecordLayout);
specialize Qualifiers = std.Map(String, Assigned);
struct ReflectedRule { let kind: String; let fn: Int; }
specialize ReflectedRules = std.Map(Int, ReflectedRule);

specialize CaptureLayouts = std.Map(Int, Symbols);

// Shared by overload probes and generic instances. A package qualifier
// is valid only for a direct import in the file containing the use.
specialize IntegerValues = std.Map(Int, Int64);
struct Names {
    let numbers: IntegerValues;
    let sizes: NodeRefs;
    let captures: NodeRefs;
    let generators: Symbols;
    let metadata: Assigned;
    let functions: NodeTypes;
    let files: NodeTypes;
    let imports: TypeArgs;
}

specialize ElementIds = std.Map(String, Int);
struct Analysis {
    let cells: ElementIds;
    let captures: CaptureLayouts;
    let names: Names;
    let rules: ReflectedRules;
    let instances: Instances;
    let imports: ImportsByFile;
    let policies: Assigned;
    let tree: AstTree;
    let types: NodeTypes;
    let bindings: NodeRefs;
    let functions: Symbols;
    let records: Symbols;
    let layouts: RecordLayouts;
    let constants: Symbols;
    let issues: Issues;
}

func analysis(tree: AstTree) -> Analysis {
    return Analysis(makeElementIds(), makeCaptureLayouts(), Names(makeIntegerValues(), makeNodeRefs(), makeNodeRefs(), makeSymbols(), makeAssigned(), makeNodeTypes(), makeNodeTypes(), makeTypeArgs()), makeReflectedRules(), makeInstances(), makeImportsByFile(), makeAssigned(), tree, makeNodeTypes(), makeNodeRefs(), makeSymbols(), makeSymbols(), makeRecordLayouts(), makeSymbols(), makeIssues());
}

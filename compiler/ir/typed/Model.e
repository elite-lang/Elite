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
struct Instance {
    let fn: Int;
    let actual: TypeArgs;
    let types: NodeTypes;
    let bindings: NodeRefs;
    let calls: NodeRefs;
}
func specialization(fn: Int, actual: TypeArgs) -> Instance {
    return Instance(fn, actual, makeNodeTypes(), makeNodeRefs(), makeNodeRefs());
}
specialize Instances = std.Vector(Instance);
specialize ImportsByFile = std.Map(Int, Assigned);

// Specializations share the template AST but never share substitutions.
struct RecordLayout { let body: Int; let args: TypeArgs; }
specialize RecordLayouts = std.Map(Int, RecordLayout);
specialize Qualifiers = std.Map(String, Assigned);
struct ReflectedRule { let kind: String; let fn: Int; }
specialize ReflectedRules = std.Map(Int, ReflectedRule);

specialize CaptureLayouts = std.Map(Int, Symbols);

specialize IntegerValues = std.Map(Int, Int64);

// Aggregate snapshots use arena indices. Assignment copies only the
// modified path, leaving earlier results and argument values unchanged.
struct RuleValue { let kind: String; let text: String; let number: Int; }
specialize Folded = std.Map(Int, RuleValue);
specialize MetaObjects = std.Vector(Folded);
struct MetaField { let name: String; let ty: String; let writable: Bool; }
specialize MetaFields = std.Vector(MetaField);
specialize FieldLists = std.Vector(MetaFields);
specialize GeneratedArguments = std.Map(String, TypeParts);
// Scalar constants wider than RuleValue.number live in typed pools.
specialize MetaUnsigned = std.Vector(UInt64);
specialize MetaFloats = std.Vector(Float32);
struct MetaStore {
    let unsigneds: MetaUnsigned;
    let floats: MetaFloats;
    let arguments: GeneratedArguments;
    let deferred: Assigned;
    let folded: Folded;
    let objects: MetaObjects;
    let typeOnly: Assigned;
    let lists: FieldLists;
    let owners: NodeTypes;
    let shapes: TypeArgs;
}

// A package qualifier is valid only for a direct import in this file.
struct Names {
    let numbers: IntegerValues;
    let sizes: NodeRefs;
    let captures: NodeRefs;
    let generators: Symbols;
    let literalDemands: Assigned;
    let metadata: Assigned;
    let functions: NodeTypes;
    let files: NodeTypes;
    let imports: TypeArgs;
}

specialize ElementIds = std.Map(String, Int);
struct Analysis {
    let cells: ElementIds;
    let captures: CaptureLayouts;
    let meta: MetaStore;
    let names: Names;
    let rules: ReflectedRules;
    let instances: Instances;
    let calls: NodeRefs;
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
    let meta = MetaStore(makeMetaUnsigned(), makeMetaFloats(), makeGeneratedArguments(), makeAssigned(), makeFolded(), makeMetaObjects(), makeAssigned(), makeFieldLists(), makeNodeTypes(), makeTypeArgs());
    let names = Names(makeIntegerValues(), makeNodeRefs(), makeNodeRefs(), makeSymbols(), makeAssigned(), makeAssigned(), makeNodeTypes(), makeNodeTypes(), makeTypeArgs());
    return Analysis(makeElementIds(), makeCaptureLayouts(), meta, names, makeReflectedRules(), makeInstances(), makeNodeRefs(), makeImportsByFile(), makeAssigned(), tree, makeNodeTypes(), makeNodeRefs(), makeSymbols(), makeSymbols(), makeRecordLayouts(), makeSymbols(), makeIssues());
}

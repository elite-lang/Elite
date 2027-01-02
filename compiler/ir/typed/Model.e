import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;

specialize NodeTypes = std.Map(Int, String);
specialize Symbols = std.SharedVector(Int);
specialize Assigned = std.Set(Int);
specialize FunctionIndex = std.Map(String, Symbols);
specialize TemplateIds = std.Map(String, Int);
specialize TypeSlots = std.SharedVector(String);
specialize TypeFlags = std.SharedVector(Int);
specialize QualifierList = std.SharedVector(String);
specialize UnitQualifiers = std.Map(Int, QualifierList);

// Node IDs are dense and one-based. A present flag keeps a stored empty type
// distinct from a missing entry, and the key list preserves map iteration order.
struct NodeTypeTable {
    let values: TypeSlots;
    let present: TypeFlags;
    let keys: Symbols;
    let order: Symbols;
}
func makeNodeTypeTable() -> NodeTypeTable {
    let order = makeSymbols();
    order.push(1);
    return NodeTypeTable(makeTypeSlots(), makeTypeFlags(), makeSymbols(), order);
}
func size(table: NodeTypeTable) -> Int { return table.keys.size(); }
func contains(table: NodeTypeTable, key: Int) -> Bool {
    return key >= 0 && key < table.present.size() && table.present.getOr(key, 0) != 0;
}
func getOr(table: NodeTypeTable, key: Int, fallback: String) -> String {
    if (!contains(table, key)) { return fallback; }
    return table.values.getOr(key, fallback);
}
@private func siftTypeKeys(keys: Symbols, root: Int, count: Int) -> Void {
    let i = root;
    while (true) {
        let child = i * 2 + 1;
        if (child >= count) { return; }
        if (child + 1 < count && keys.getOr(child, 0) < keys.getOr(child + 1, 0)) { child++; }
        if (!(keys.getOr(i, 0) < keys.getOr(child, 0))) { return; }
        let left = keys.getOr(i, 0);
        keys.set(i, keys.getOr(child, 0));
        keys.set(child, left);
        i = child;
    }
}
@private func sortTypeKeys(keys: Symbols) -> Void {
    let n = keys.size();
    let i = n / 2;
    while (i > 0) {
        i--;
        siftTypeKeys(keys, i, n);
    }
    while (n > 1) {
        n--;
        let top = keys.getOr(0, 0);
        keys.set(0, keys.getOr(n, 0));
        keys.set(n, top);
        siftTypeKeys(keys, 0, n);
    }
}
@private func orderTypeKeys(table: NodeTypeTable) -> Void {
    if (table.order.getOr(0, 1) != 0) { return; }
    sortTypeKeys(table.keys);
    table.order.set(0, 1);
}
func keyOr(table: NodeTypeTable, index: Int, fallback: Int) -> Int {
    orderTypeKeys(table);
    return table.keys.getOr(index, fallback);
}
func put(table: NodeTypeTable, key: Int, value: String) -> Bool {
    if (key < 0) { return false; }
    while (table.values.size() <= key) {
        table.values.push("");
        table.present.push(0);
    }
    if (table.present.getOr(key, 0) == 0) {
        table.present.set(key, 1);
        table.keys.push(key);
        table.order.set(0, 0);
    }
    table.values.set(key, value);
    return true;
}
func clone(table: NodeTypeTable) -> NodeTypeTable {
    return NodeTypeTable(table.values.clone(), table.present.clone(), table.keys.clone(), table.order.clone());
}

// Same dense layout as node types. Zero is a stored cursor in ownership traces,
// so presence cannot be inferred from the integer value.
struct NodeRefs {
    let values: Symbols;
    let present: TypeFlags;
    let keys: Symbols;
    let order: Symbols;
}
func makeNodeRefs() -> NodeRefs {
    let order = makeSymbols();
    order.push(1);
    return NodeRefs(makeSymbols(), makeTypeFlags(), makeSymbols(), order);
}
func size(refs: NodeRefs) -> Int { return refs.keys.size(); }
func contains(refs: NodeRefs, key: Int) -> Bool {
    return key >= 0 && key < refs.present.size() && refs.present.getOr(key, 0) != 0;
}
func getOr(refs: NodeRefs, key: Int, fallback: Int) -> Int {
    if (!contains(refs, key)) { return fallback; }
    return refs.values.getOr(key, fallback);
}
@private func sortRefKeys(refs: NodeRefs) -> Void {
    if (refs.order.getOr(0, 1) != 0) { return; }
    sortTypeKeys(refs.keys);
    refs.order.set(0, 1);
}
func keyOr(refs: NodeRefs, index: Int, fallback: Int) -> Int {
    sortRefKeys(refs);
    return refs.keys.getOr(index, fallback);
}
func put(refs: NodeRefs, key: Int, value: Int) -> Bool {
    if (key < 0) { return false; }
    while (refs.values.size() <= key) {
        refs.values.push(0);
        refs.present.push(0);
    }
    if (refs.present.getOr(key, 0) == 0) {
        refs.present.set(key, 1);
        refs.keys.push(key);
        refs.order.set(0, 0);
    }
    refs.values.set(key, value);
    return true;
}
func erase(refs: NodeRefs, key: Int) -> Bool {
    if (!contains(refs, key)) { return false; }
    refs.present.set(key, 0);
    refs.values.set(key, 0);
    for (let i = 0; i < refs.keys.size(); i++) {
        if (refs.keys.getOr(i, -1) == key) { refs.keys.removeAt(i); break; }
    }
    return true;
}
func clone(refs: NodeRefs) -> NodeRefs {
    return NodeRefs(refs.values.clone(), refs.present.clone(), refs.keys.clone(), refs.order.clone());
}
struct Issue { let node: Int; let message: String; }
specialize Issues = std.SharedVector(Issue);

// IDs refer to one shared AST arena. Bindings map each use to a declaration,
// including the selected overload, without modifying the source tree.
struct Instance {
    let fn: Int;
    let actual: TypeArgs;
    let types: NodeTypeTable;
    let bindings: NodeRefs;
    let calls: NodeRefs;
}
func specialization(fn: Int, actual: TypeArgs) -> Instance {
    return Instance(fn, actual, makeNodeTypeTable(), makeNodeRefs(), makeNodeRefs());
}
specialize Instances = std.SharedVector(Instance);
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
specialize MetaObjects = std.SharedVector(Folded);
struct MetaField { let name: String; let ty: String; let writable: Bool; }
specialize MetaFields = std.SharedVector(MetaField);
specialize FieldLists = std.SharedVector(MetaFields);
specialize GeneratedArguments = std.Map(String, TypeParts);
// Scalar constants wider than RuleValue.number live in typed pools.
specialize MetaUnsigned = std.SharedVector(UInt64);
specialize MetaFloats = std.SharedVector(Float32);
// Builder operands use negative visit-local handles. Positive handles refer
// to the input value at the current syntax node.
struct SemanticOp { let op: String; let x: Int; let y: Int; let uses: Int; let base: Int; let cost: Int; }
specialize SemanticOps = std.SharedVector(SemanticOp);
// Handles use declaration IDs in the bound tree. A draft owns its
// parameter/local slots and an ordered sequence of closed operations.
struct IRHandle {
    let op: String;
    let ty: String;
    let owner: Int;
    let target: Int;
    let args: Symbols;
}
specialize IRHandles = std.Map(Int, IRHandle);
func emptyHandle() -> IRHandle { return IRHandle("", "", 0, 0, makeSymbols()); }
struct Generation {
    let genericSites: CaptureLayouts;
    let fieldLoops: NodeRefs;
    let evaluations: NodeRefs;
    let control: Symbols;
    let values: NodeRefs;
    let nodes: IRHandles;
    let functions: Symbols;
    let materialized: NodeRefs;
    let closed: Assigned;
    let regions: NodeRefs;
}
func generation() -> Generation {
    return Generation(makeCaptureLayouts(), makeNodeRefs(), makeNodeRefs(), makeSymbols(), makeNodeRefs(), makeIRHandles(), makeSymbols(), makeNodeRefs(), makeAssigned(), makeNodeRefs());
}

struct MetaStore {
    let ir: Generation;
    let parents: NodeRefs;
    let roots: NodeRefs;
    let edits: NodeRefs;
    let operations: SemanticOps;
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
    let importQualifiers: UnitQualifiers;
    let overloads: FunctionIndex;
    let leaves: FunctionIndex;
    let ranks: NodeRefs;
    let events: TypeArgs;
    let policies: TypeArgs;
    let handlers: Symbols;
    let lifeIndex: Symbols;
    let copyCache: TypeArgs;
    let manageCache: TypeArgs;
    let recordsByName: FunctionIndex;
    let hidden: Assigned;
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
    let types: NodeTypeTable;
    let bindings: NodeRefs;
    let functions: Symbols;
    let records: Symbols;
    let layouts: RecordLayouts;
    let constants: Symbols;
    let issues: Issues;
    let clones: Symbols;
    let owners: Assigned;
    let providers: Assigned;
    let lives: Symbols;
    let revisions: Symbols;
    let templates: TemplateIds;
}

func makeRevisions() -> Symbols {
    let revisions = makeSymbols();
    revisions.push(0);
    return revisions;
}

func typeRevision(a: Analysis) -> Int {
    return a.revisions.getOr(0, 0);
}

// Record a type only when it changes, so inference can detect convergence
// without cloning the whole node-type table on every function.
func noteType(a: Analysis, id: Int, ty: String) -> Void {
    if (a.types.contains(id) && a.types.getOr(id, "") == ty) { return; }
    a.types.put(id, ty);
    if (a.revisions.size() == 0) { a.revisions.push(0); }
    a.revisions.set(0, typeRevision(a) + 1);
}

func analysis(tree: AstTree) -> Analysis {
    let meta = MetaStore(generation(), makeNodeRefs(), makeNodeRefs(), makeNodeRefs(), makeSemanticOps(), makeMetaUnsigned(), makeMetaFloats(), makeGeneratedArguments(), makeAssigned(), makeFolded(), makeMetaObjects(), makeAssigned(), makeFieldLists(), makeNodeTypes(), makeTypeArgs());
    let names = Names(makeIntegerValues(), makeNodeRefs(), makeNodeRefs(), makeSymbols(), makeAssigned(), makeAssigned(), makeNodeTypes(), makeNodeTypes(), makeTypeArgs(), makeUnitQualifiers(), makeFunctionIndex(), makeFunctionIndex(), makeNodeRefs(), makeTypeArgs(), makeTypeArgs(), makeSymbols(), makeSymbols(), makeTypeArgs(), makeTypeArgs(), makeFunctionIndex(), makeAssigned());
    return Analysis(makeElementIds(), makeCaptureLayouts(), meta, names, makeReflectedRules(), makeInstances(), makeNodeRefs(), makeImportsByFile(), makeAssigned(), tree, makeNodeTypeTable(), makeNodeRefs(), makeSymbols(), makeSymbols(), makeRecordLayouts(), makeSymbols(), makeIssues(), makeSymbols(), makeAssigned(), makeAssigned(), makeSymbols(), makeRevisions(), makeTemplateIds());
}

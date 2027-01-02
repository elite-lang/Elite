// Type and value IDs are one-based within a module. Declaration and source
// IDs refer to the shared B6 arena. Field indices are logical, not ABI offsets.
specialize IRIds = std.SharedVector(Int);
specialize TypeIndex = std.Map(Int, Int);
specialize TypeKeys = std.Map(String, Int);

struct IRField {
    let decl: Int;
    let name: String;
    let ty: Int;
}
specialize IRFields = std.SharedVector(IRField);

struct TypeInfo {
    let kind: String;
    let name: String;
    let decl: Int;
    let element: Int;
    let extent: Int;
    let fields: IRFields;
}
specialize Types = std.SharedVector(TypeInfo);
// A place is a storage path, never a loaded value. base is a Place ID.
// input is a Value ID for an index, pointer or materialized temporary.
// A shared path is evaluated once per update, including dynamic indices.
struct Place {
    let kind: String;
    let ty: Int;
    let source: Int;
    let writable: Bool;
    let decl: Int;
    let base: Int;
    let input: Int;
    let field: Int;
}
specialize Places = std.SharedVector(Place);


struct Value {
    let op: String;
    let ty: Int;
    let source: Int;
    let decl: Int;
    let place: Int;
    let literal: Int64;
    let operands: IRIds;
}
specialize Values = std.SharedVector(Value);

struct Function {
    let decl: Int;
    let name: String;
    let result: Int;
    let params: IRFields;
    let body: IRIds;
}
specialize Functions = std.SharedVector(Function);

specialize IRStrings = std.SharedVector(String);
struct TypedModule {
    let types: Types;
    let keys: TypeKeys;
    let symbols: TypeIndex;
    let functions: Functions;
    let values: Values;
    let places: Places;
    let roots: TypeIndex;
    let strings: IRStrings;
}

func typedModule() -> TypedModule {
    return TypedModule(makeTypes(), makeTypeKeys(), makeTypeIndex(), makeFunctions(), makeValues(), makePlaces(), makeTypeIndex(), makeIRStrings());
}

func typeAt(m: TypedModule, id: Int) -> TypeInfo {
    return m.types.getOr(id - 1, TypeInfo("", "", 0, 0, 0, makeIRFields()));
}

func valueAt(m: TypedModule, id: Int) -> Value {
    return m.values.getOr(id - 1, Value("", 0, 0, 0, 0, 0, makeIRIds()));
}

func placeAt(m: TypedModule, id: Int) -> Place {
    return m.places.getOr(id - 1, Place("", 0, 0, false, 0, 0, 0, 0));
}

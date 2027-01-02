import library.compiler.dispatch;
import compiler.ir.typed.Model;

// All helper bindings and dispatch targets are resolved before LLVM emission.
specialize ObjectLayouts = std.Map(Int, Symbols);
specialize DispatchTables = std.Map(Int, DispatchTargets);
struct ObjectIR {
    let fields: ObjectLayouts;
    let managed: Assigned;
    let getters: NodeRefs;
    let setters: NodeRefs;
    let targets: DispatchTables;
    let retain: Int;
    let release: Int;
}

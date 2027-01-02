// Tags and function IDs are positive. Zero denotes an absent parent or
// implementation. Each client supplies its own relation between a tag
// and the interface being projected.
import std.strings;

specialize DispatchTargets = std.Map(Int, Int);
specialize MethodBindings = std.Map(String, Int);
specialize ReceiverMethods = std.Map(Int, MethodBindings);
struct DispatchModel {
    let parents: DispatchTargets;
    let methods: ReceiverMethods;
}

func dispatchModel() -> DispatchModel {
    return DispatchModel(makeDispatchTargets(), makeReceiverMethods());
}

func registerReceiver(model: DispatchModel, tag: Int, parent: Int, methods: MethodBindings) -> Bool {
    if (tag <= 0 || parent < 0 || model.parents.contains(tag)) { return false; }
    model.parents.put(tag, parent);
    model.methods.put(tag, methods);
    return true;
}

// Nearest override wins. Bound the walk even for a malformed parent graph.
func resolveMethod(model: DispatchModel, tag: Int, name: String) -> Int {
    let current = tag;
    for (let i = 0; i < model.parents.size() && current != 0; i++) {
        let methods = model.methods.getOr(current, makeMethodBindings());
        if (methods.contains(name)) { return methods.getOr(name, 0); }
        current = model.parents.getOr(current, 0);
    }
    return 0;
}

// A closed set of receivers can dispatch directly to statically bound
// functions. The caller loads the tag and supplies the typed arguments.
func emitDispatch(out: std.Vector(UInt8), targets: DispatchTargets, tagValue: String, ty: String, args: String) -> Void {
    let cases = std.Vector(UInt8)();
    out.append("  switch i32 " + tagValue + ", label %invalid [\n");
    for (let i = 0; i < targets.size(); i++) {
        let leaf = targets.keyOr(i, 0);
        let impl = targets.getOr(leaf, 0);
        if (impl <= 0) { continue; }
        let tag = toString(leaf);
        out.append("    i32 " + tag + ", label %class" + tag + "\n");
        cases.append("class" + tag + ":\n  %v" + tag + " = call " + ty + " @elite." + toString(impl) + "(" + args + ")\n");
        cases.append("  ret " + ty + " %v" + tag + "\n");
    }
    out.append("  ]\ninvalid:\n  call void @llvm.trap()\n  unreachable\n" + cases.toString());
}

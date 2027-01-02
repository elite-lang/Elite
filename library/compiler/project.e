import compiler.loader;
import std.fs;
import std.map;
import std.strings;

// One table per compilation. An import can be requested again by a macro or
// a nested scope after its original importer has finished.
struct Dependencies { let states: StringMap; }

@c func elite_visit_unit(graph: *Dependencies, name: String, finished: Int) -> Int {
    if (finished != 0) {
        put(graph.states, name, 2);
        return 0;
    }
    let state = get(graph.states, name);
    if (!state.ok) {
        // The callback borrows the host's name only until it returns.
        put(graph.states, toString(view(name)), 1);
        return 0;
    }
    if (state.value == 1) { return -1; }
    return 1;
}

@native @private func elite_compile_project(path: String, root: String,
    read: CFn(String, *Void, CFn(*Void, String, Int), Int),
    files: CFn(String, String, *Void, CFn(*Void, String, Int), Int),
    locate: CFn(String, String, String, String, String),
    graph: *Dependencies, visit: CFn(*Dependencies, String, Int, Int)) -> String;

struct LLVMResult { let ok: Bool; let ir: String; }

func compileSource(path: String) -> LLVMResult {
    let entry = canonicalPath(path);
    if (!entry.ok) { return LLVMResult(false, ""); }
    let states = stringMap();
    let graph = Dependencies(states);
    let ir = elite_compile_project(entry.path, projectRoot(entry.path), readSource, packageFiles,
                                   locateImport, &graph, elite_visit_unit);
    return LLVMResult(ir != "", ir);
}

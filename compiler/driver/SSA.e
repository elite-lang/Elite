import std.process;
import compiler.typesystem.inference.Shapes;
import compiler.translater.ObjectSource;
import compiler.codegen.Objects;
import compiler.driver.Typed;
import compiler.analysis.dataflow;
import compiler.codegen.llvm.Native;
import compiler.parser.sglr;
import compiler.parser.implode;
import compiler.codegen.llvm.Scalar;
import std.fs;
import compiler.ast.Tree;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;
import compiler.translater.Project;
import compiler.source;
import compiler.translater.Source;
import compiler.ir.ssa.Scalar;
import compiler.ir.flow;
import std.io;
import std.strings;

@private func operands(inst: Instruction) -> String {
    let text = "";
    if (inst.op == "phi") {
        for (let i = 0; i < inst.inputs.size(); i++) {
            let edge = inst.inputs.getOr(i, PhiInput(-1, -1));
            text = text + " [b" + toString(edge.predecessor) + " %" + toString(edge.value) + "]";
        }
        return text;
    }
    if (inst.op == "Extract") { return " %" + toString(inst.left) + ", " + toString(inst.right); }
    if (inst.op == "int64") { return " " + wideText(UInt64(wideLiteral(inst))); }
    if (inst.op == "Length" || inst.op == "Count" || inst.op == "Extend" || inst.op == "ZeroExtend" ||
        inst.op == "PackSingle" || inst.op == "UnpackSingle" || inst.op == "SignedToReal" ||
        inst.op == "UnsignedToReal" || inst.op == "RealToSigned" || inst.op == "RealToUnsigned") { return " %" + toString(inst.left); }
    if (arraySignature(inst.op) != "" || inst.op == "Strings" || inst.op == "Slice" || inst.op == "Pack" || inst.op == "DirectCall" || inst.op == "IndirectCall" || inst.op == "Closure") {
        if (inst.op == "DirectCall" || inst.op == "Closure") { text = " @" + toString(inst.left); }
        if (inst.op == "IndirectCall") { text = " %" + toString(inst.left); }
        for (let i = 0; i < inst.arguments.size(); i++) {
            text = text + " %" + toString(inst.arguments.getOr(i, -1));
        }
        return text;
    }
    if (unaryScalarType(inst.op) != "") { return " %" + toString(inst.left); }
    if (inst.op == "null") { return ""; }
    if (inst.op == "Alloca") { return " " + toString(len(inst.kind) - 1); }
    if (inst.op == "FieldGEP") { return " %" + toString(inst.left) + ", " + toString(inst.right); }
    if (inst.op == "Load" || startsWith(inst.op, "Load*")) { return " %" + toString(inst.left); }
    if (inst.right < 0) { return " " + toString(inst.left); }
    return " %" + toString(inst.left) + " %" + toString(inst.right);
}

@private func emitModule(a: Analysis, files: SourceFiles, program: ScalarProgram, path: String, options: ScalarOptions) -> Int {
    let root = canonicalPath(path).path;
    let directory = isDirectory(root);
    let entry = 0;
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (declName(a.tree, fn) != "main") { continue; }
        let file = files.getOr(fileOf(a.tree, fn) - 1, SourceFile("", "", 0, makeLineStarts(), false));
        if (file.path != root && !(directory && parentPath(file.path) == root)) { continue; }
        if (entry != 0 || parameters(a.tree, fn).size() != 0 || signatureType(a, fn, "result") != "Int") {
            eprintln(locationOf(a, files, fn) + ": expected one func main() -> Int");
            return 1;
        }
        entry = fn;
    }
    if (entry == 0) { eprintln(path + ": missing func main() -> Int"); return 1; }
    if (hasObjects(a)) {
        let bodies = scalarLLVM(program, -1);
        if (bodies == "") { eprintln(path + ": cannot emit object bodies"); return 1; }
        let moduleText = bodies + objectLLVM(objectIR(a), program, entry);
        if (options.command != "--emit-llvm" || options.level > 0 || getEnv("ELITE_TARGET_TRIPLE").value != "") { return compileText(moduleText, options); }
        if (!print(moduleText)) { return 1; }
        return 0;
    }
    if (options.command != "--emit-llvm" || options.level > 0 || getEnv("ELITE_TARGET_TRIPLE").value != "") { return compileScalar(program, entry, options); }
    let ir = scalarLLVM(program, entry);
    if (ir == "" || !print(ir)) { eprintln(path + ": cannot emit LLVM IR"); return 1; }
    return 0;
}

@private func collectRuntime(a: Analysis, id: Int, live: Assigned, work: Symbols) -> Void {
    if (a.meta.folded.contains(id)) { return; }
    let fn = a.bindings.getOr(id, 0);
    if (kindOf(a.tree, fn) == "FunctionDecl" && !a.names.metadata.contains(fn) && live.add(fn)) { work.push(fn); }
    let node = astNode(a.tree, id);
    for (let i = 0; i < node.count; i++) {
        let item = astAt(a.tree, id, i);
        if (item.child != 0) { collectRuntime(a, item.child, live, work); }
    }
}

// Executables need only the transitive closure of the entry points. Keep
// the full declaration set for inspection and for semantic diagnostics.
@private func executableAnalysis(a: Analysis) -> Analysis {
    let live = makeAssigned();
    let work = makeSymbols();
    for (let i = 0; i < a.functions.size(); i++) {
        let fn = a.functions.getOr(i, 0);
        if (declName(a.tree, fn) == "main") { live.add(fn); work.push(fn); }
    }
    for (let i = 0; i < work.size(); i++) {
        let fn = work.getOr(i, 0);
        collectRuntime(a, childOf(a.tree, fn, "body"), live, work);
    }
    return Analysis(a.cells, a.captures, a.meta, a.names, a.rules, a.instances, a.calls, a.imports, a.policies, a.tree, a.types,
                    a.bindings, work, a.records, a.layouts, a.constants, a.issues, a.clones, a.owners, a.providers, a.lives, a.revisions, a.templates);
}

func processSSA(grammar: LR, bindings: Bindings, path: String, options: ScalarOptions, base: SourceFile) -> Int {
    let a = analysis(astTree());
    let files = makeSourceFiles();
    let style = "";
    if (options.command == "--run") { style = "plain"; }
    if (analyzeProject(grammar, bindings, path, a, files, base, style) != 0) { return 1; }
    if (options.command == "--typed-ir") { return dumpTypedIR(a, files, path); }
    let objects = hasObjects(a);
    // Signature-only archive exports are not host C symbols. Prune unused
    // bindings before ABI checks and reject reachable unsupported bodies.
    let archived = false;
    for (let i = 0; i < a.names.files.size(); i++) {
        if (extension(parentPath(a.names.files.valueOr(i, ""))) == ".elp") { archived = true; break; }
    }
    if (!objects && (archived || (options.command != "--ssa" && a.meta.folded.size() > 0))) {
        a = executableAnalysis(a);
    }
    if (archived) {
        for (let i = 0; i < a.functions.size(); i++) {
            let fn = a.functions.getOr(i, 0);
            if (childOf(a.tree, fn, "body") != 0) { continue; }
            let unit = a.names.files.getOr(fileOf(a.tree, fn), "");
            if (extension(parentPath(unit)) == ".elp") {
                eprintln(unit + ": unsupported ELP function body: " + declName(a.tree, fn));
                return 1;
            }
        }
    }
    let program = scalarProgram();
    let check = FlowCheck(false, -1, -1, "", 0);
    if (objects) { check = lowerObjectSource(a, files, program); }
    else { check = lowerSource(a, files, program); }
    if (!check.ok) {
        let issue = a.issues.getOr(0, Issue(0, ""));
        if (issue.node != 0) { eprintln(locationOf(a, files, issue.node) + ": " + issue.message); }
        else { eprintln(path + ": " + check.message); }
        return 1;
    }
    if (options.command != "--ssa") { return emitModule(a, files, program, path, options); }
    for (let i = 0; i < program.bodies.size(); i++) {
        let sig = program.signatures.getOr(i, ScalarSignature(-1, "", makeSlotTypes()));
        let id = sig.binding;
        if (objects) {
            if (id > a.tree.nodes.size()) {
                let instance = a.instances.getOr(id - a.tree.nodes.size() - 1, specialization(0, makeTypeArgs()));
                id = instance.fn;
            }
        }
        let f = program.bodies.getOr(i, scalarFlow());
        let name = "lambda";
        if (a.meta.ir.nodes.contains(id)) { name = "$generated"; }
        if (kindOf(a.tree, id) == "FunctionDecl") { name = declName(a.tree, id); }
        println("func @" + toString(sig.binding) + " " + name + " -> " + sig.result);
        for (let j = 0; j < f.code.size(); j++) {
            let inst = f.code.getOr(j, intValue(-1, 0));
            println("  b" + toString(inst.block) + " %" + toString(j) + " " + inst.kind +
                " = " + inst.op + operands(inst));
        }
        for (let j = 0; j < f.blocks.size(); j++) {
            let block = f.blocks.getOr(j, jump(noStore(), -1));
            let text = "  b" + toString(j) + " " + block.op;
            if (block.operand >= 0) { text = text + " %" + toString(block.operand); }
            if (block.first >= 0) { text = text + " b" + toString(block.first); }
            if (block.second >= 0) { text = text + " b" + toString(block.second); }
            println(text);
        }
    }
    return 0;
}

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
    if (inst.op == "Length" || inst.op == "Count" || inst.op == "Extend") { return " %" + toString(inst.left); }
    if (arraySignature(inst.op) != "" || inst.op == "Strings" || inst.op == "Slice" || inst.op == "Pack" || inst.op == "DirectCall" || inst.op == "IndirectCall" || inst.op == "Closure") {
        if (inst.op == "DirectCall" || inst.op == "Closure") { text = " @" + toString(inst.left); }
        if (inst.op == "IndirectCall") { text = " %" + toString(inst.left); }
        for (let i = 0; i < inst.arguments.size(); i++) {
            text = text + " %" + toString(inst.arguments.getOr(i, -1));
        }
        return text;
    }
    if (unaryScalarType(inst.op) != "") { return " %" + toString(inst.left); }
    if (inst.op == "Alloca") { return " " + toString(len(inst.kind) - 1); }
    if (inst.op == "FieldGEP") { return " %" + toString(inst.left) + ", " + toString(inst.right); }
    if (inst.op == "Load") { return " %" + toString(inst.left); }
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
    if (options.command != "--emit-llvm") { return compileScalar(program, entry, options); }
    let ir = scalarLLVM(program, entry);
    if (ir == "" || !print(ir)) { eprintln(path + ": cannot emit LLVM IR"); return 1; }
    return 0;
}

func processSSA(grammar: LR, bindings: Bindings, path: String, options: ScalarOptions, base: SourceFile) -> Int {
    let a = analysis(astTree());
    let files = makeSourceFiles();
    if (analyzeProject(grammar, bindings, path, a, files, base) != 0) { return 1; }
    if (options.command == "--typed-ir") { return dumpTypedIR(a, files, path); }
    let program = scalarProgram();
    let check = lowerSource(a, files, program);
    if (!check.ok) {
        let issue = a.issues.getOr(0, Issue(0, ""));
        if (issue.node != 0) { eprintln(locationOf(a, files, issue.node) + ": " + issue.message); }
        else { eprintln(path + ": " + check.message); }
        return 1;
    }
    if (options.command != "--ssa") { return emitModule(a, files, program, path, options); }
    for (let i = 0; i < program.bodies.size(); i++) {
        let id = sourceFunction(a, i);
        let f = program.bodies.getOr(i, scalarFlow());
        let name = "lambda";
        if (i < a.functions.size()) { name = declName(a.tree, id); }
        let sig = program.signatures.getOr(i, ScalarSignature(-1, "", makeSlotTypes()));
        println("func @" + toString(id) + " " + name + " -> " + sig.result);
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

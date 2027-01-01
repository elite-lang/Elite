import compiler.analysis;
import compiler.ast.Tree;
import compiler.grammar;
import compiler.sema.Model;
import compiler.sema.Project;
import compiler.source;
import compiler.ir.frontend;
import compiler.ir.lowering;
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
    if (inst.op == "DirectCall" || inst.op == "IndirectCall" || inst.op == "Closure") {
        text = " @" + toString(inst.left);
        if (inst.op == "IndirectCall") { text = " %" + toString(inst.left); }
        for (let i = 0; i < inst.arguments.size(); i++) {
            text = text + " %" + toString(inst.arguments.getOr(i, -1));
        }
        return text;
    }
    if (inst.right < 0) { return " " + toString(inst.left); }
    return " %" + toString(inst.left) + " %" + toString(inst.right);
}

func dumpSourceSSA(grammar: Grammar, grammarPath: String, path: String) -> Int {
    let a = analysis(astTree());
    let files = makeSourceFiles();
    if (analyzeProject(grammar, grammarPath, path, a, files) != 0) { return 1; }
    let program = scalarProgram();
    let check = lowerSource(a, files, program);
    if (!check.ok) {
        let issue = a.issues.getOr(0, Issue(0, ""));
        if (issue.node != 0) { eprintln(locationOf(a, files, issue.node) + ": " + issue.message); }
        else { eprintln(path + ": " + check.message); }
        return 1;
    }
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

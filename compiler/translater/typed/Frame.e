import compiler.translater.declarations.Lifecycle;
import compiler.typesystem.types.Types;
import std.strings;
import compiler.typesystem.inference.Shapes;
import compiler.ast.Tree;
import compiler.ir.typed.Module;
import compiler.ir.typed.Model;
import compiler.translater.declarations.Scope;

specialize MetaValues = std.SharedVector(RuleValue);
@private struct MetaOps {
    let active: Bool;
    let values: MetaValues;
    let apply: Fn(Value, RuleValue, RuleValue, RuleValue);
}

// Slots contain immutable handles. Each invocation owns its storage and
// shares the instruction budget with calls in the same evaluation.
@private struct IRFrame {
    let meta: MetaOps;
    let analysis: Analysis;
    let m: TypedModule;
    let slots: TypeIndex;
    let path: TypeIndex;
    let state: IRIds;
    let fuel: IRIds;
    let depth: Int;
}

@private func failed(f: IRFrame, site: Int, message: String) -> Int {
    if (f.analysis.issues.size() == 0) { report(f.analysis, site, message); }
    return 0;
}

@private func save(f: IRFrame, v: Value, args: IRIds) -> Int {
    f.m.values.push(Value(v.op, v.ty, v.source, v.decl, 0, v.literal, args));
    return f.m.values.size();
}

@private func scalar(f: IRFrame, v: Value, n: Int64) -> Int {
    f.m.values.push(Value("literal", v.ty, v.source, 0, 0, n, makeIRIds()));
    return f.m.values.size();
}

// Preserve IEEE bits across frame boundaries, including negative zero.
// Round at the declared precision before a later widening conversion.
union FrameSingle { real: Float32; raw: Int; }
union FrameDouble { real: Float; raw: Int64; }
func strtof(text: String, end: *Void) -> Float32;
func strtod(text: String, end: *Void) -> Float;
@private func trunc(x: Float) -> Float;

@private func realValue(f: IRFrame, v: Value, x: Float) -> Int {
    let bits = FrameDouble(real: x);
    let raw = bits.raw;
    let ty = typeAt(f.m, v.ty);
    if (ty.name == "Float32") {
        let single = FrameSingle(real: Float32(x));
        raw = Int64(single.raw);
    }
    return save(f, Value("real", v.ty, v.source, 0, 0, raw, makeIRIds()), makeIRIds());
}

@private func asReal(f: IRFrame, v: Value) -> Float {
    let ty = typeAt(f.m, v.ty);
    if (v.op == "real") {
        if (ty.name == "Float32") {
            let bits = FrameSingle(raw: Int(v.literal));
            return Float(bits.real);
        }
        let bits = FrameDouble(raw: v.literal);
        return bits.real;
    }
    if (ty.name == "UInt64") { return Float(UInt64(v.literal)); }
    return Float(v.literal);
}

@private func realOperation(f: IRFrame, v: Value, left: Value, right: Value) -> Int {
    let op = v.op;
    let x = asReal(f, left);
    if (op == "unary-") { return realValue(f, v, -x); }
    if (op == "unary+") { return realValue(f, v, x); }
    if (op == "convert") {
        let dest = typeAt(f.m, v.ty);
        if (floating(dest.name)) { return realValue(f, v, x); }
        let width = numericWidth(dest.name);
        let unsigned = unsignedInteger(dest.name);
        if (!unsigned) { width--; }
        let upper = 1.0;
        for (let i = 0; i < width; i++) { upper *= 2.0; }
        let n = trunc(x);
        if (n != n || n >= upper || n < -upper || (unsigned && n < 0.0)) {
            return failed(f, v.source, "Compile-time numeric conversion out of range");
        }
        if (unsigned) { return scalar(f, v, Int64(UInt64(n))); }
        return scalar(f, v, Int64(n));
    }
    let y = asReal(f, right);
    if (op == "+") { return realValue(f, v, x + y); }
    if (op == "-") { return realValue(f, v, x - y); }
    if (op == "*") { return realValue(f, v, x * y); }
    if (op == "/") { return realValue(f, v, x / y); }
    let test = false;
    if (op == "==") { test = x == y; }
    else if (op == "!=") { test = x != y; }
    else if (op == "<") { test = x < y; }
    else if (op == ">") { test = x > y; }
    else if (op == "<=") { test = x <= y; }
    else if (op == ">=") { test = x >= y; }
    else { return failed(f, v.source, "Unsupported floating point operation"); }
    if (test) { return scalar(f, v, 1); }
    return scalar(f, v, 0);
}

@private func readPlace(f: IRFrame, id: Int) -> Int {
    let p = placeAt(f.m, id);
    if (p.base == 0) {
        if (f.slots.contains(id)) { return f.slots.getOr(id, 0); }
        return failed(f, p.source, "Compile-time evaluation: cannot access runtime storage");
    }
    let base = readPlace(f, p.base);
    let parent = valueAt(f.m, base);
    let items = parent.operands;
    let index = p.field;
    if (p.kind == "index") {
        if (!f.path.contains(id)) {
            let sub = valueAt(f.m, p.input);
            if (sub.op == "coordinates") {
                let ty = typeAt(f.m, parent.ty);
                let dims = axes(arrayShape(ty.name));
                if (dims.size() != sub.operands.size()) { return failed(f, p.source, "Unexpected array rank"); }
                index = 0;
                for (let i = 0; i < dims.size(); i++) {
                    let extent = fixedLength(dims.getOr(i, ""));
                    let at = Int(numberAt(f, runValue(f, sub.operands.getOr(i, 0))));
                    if (at < 0 || at >= extent) { return failed(f, p.source, "Compile-time index out of bounds"); }
                    index = index * extent + at;
                }
            } else { index = Int(numberAt(f, runValue(f, p.input))); }
            if (f.path.contains(-id)) { f.path.put(id, index); }
        } else { index = f.path.getOr(id, 0); }
    } else if (p.kind != "field") { return failed(f, p.source, "Unsupported compile-time place"); }
    if (index < 0 || index >= items.size()) { return failed(f, p.source, "Compile-time index out of bounds"); }
    return items.getOr(index, 0);
}

@private func writePlace(f: IRFrame, id: Int, value: Int) -> Void {
    let p = placeAt(f.m, id);
    if (p.base == 0) { f.slots.put(id, value); return; }
    let prior = valueAt(f.m, readPlace(f, p.base));
    let args = makeIRIds();
    let index = f.path.getOr(id, p.field);
    for (let i = 0; i < prior.operands.size(); i++) {
        if (i == index) { args.push(value); }
        else { args.push(prior.operands.getOr(i, 0)); }
    }
    writePlace(f, p.base, save(f, prior, args));
}

// Run the same ordered lifecycle declarations used by source projection.
// Each handler has its own frame and shares only the caller's fuel.
@private func lifecycleValue(f: IRFrame, site: Int, key: Int, event: String) -> Int {
    let value = valueAt(f.m, key);
    if (value.op != "construct") { return key; }
    let info = typeAt(f.m, value.ty);
    let a = f.analysis;
    let unit = fileOf(a.tree, site);
    let priorities = splitPriorities(lifePriorities(a, unit, info.name, event));
    let current = key;
    for (let i = 0; i < priorities.size(); i++) {
        let priority = parseInt(priorities.getOr(i, ""));
        if (!priority.ok) { continue; }
        let handler = lifeHandler(a, unit, info.name, event, priority.value);
        if (handler == 0) { continue; }
        let args = makeIRIds();
        args.push(current);
        let call = Value("call", value.ty, site, handler, 0, 0, args);
        let result = invoke(f, call, args, makeIRIds());
        if (result == 0) { return 0; }
        if (event == "onBindingCopied" && annotation(a.tree, handler, "result") == info.name) { current = result; }
    }
    if (event == "onScopeExit") {
        for (let i = value.operands.size() - 1; i >= 0; i--) {
            lifecycleValue(f, site, value.operands.getOr(i, 0), event);
        }
    }
    return current;
}

// Keep the saved result while unwinding exactly the executed prefix.
// A loop iteration gets a new prefix even when it exits via continue.
@private func runSequence(f: IRFrame, body: IRIds) -> Void {
    let end = 0;
    while (end < body.size() && f.state.getOr(0, 0) == 0 && f.analysis.issues.size() == 0) {
        let key = body.getOr(end, 0);
        let v = valueAt(f.m, key);
        if (v.op != "defer") { runValue(f, key); }
        end++;
    }
    if (f.meta.active) { return; }
    while (end > 0 && f.analysis.issues.size() == 0) {
        end--;
        let v = valueAt(f.m, body.getOr(end, 0));
        if (v.op == "defer") { runValue(f, v.operands.getOr(0, 0)); }
        if (v.op == "init") {
            if (v.place != f.state.getOr(1, 0)) {
                lifecycleValue(f, v.source, f.slots.getOr(v.place, 0), "onScopeExit");
            }
            f.slots.erase(v.place);
        }
    }
}

@private func invoke(f: IRFrame, v: Value, args: IRIds, captures: IRIds) -> Int {
    if (f.depth >= 128) { return failed(f, v.source, "Compile-time call depth exceeded"); }
    if (hasModifier(f.analysis.tree, v.decl, "runtime")) {
        return failed(f, v.source, "Cannot execute @runtime function at compile time");
    }
    for (let i = 0; i < f.m.functions.size(); i++) {
        let fn = f.m.functions.getOr(i, Function(0, "", 0, makeIRFields(), makeIRIds()));
        if (fn.decl != v.decl || fn.params.size() != args.size()) { continue; }
        let state = makeIRIds();
        state.push(0);
        state.push(0);
        let callee = IRFrame(f.meta, f.analysis, f.m, makeTypeIndex(), makeTypeIndex(), state, f.fuel, f.depth + 1);
        let slots = f.analysis.captures.getOr(fn.decl, makeSymbols());
        if (slots.size() != captures.size()) { return failed(f, v.source, "Missing compile-time captures"); }
        for (let j = 0; j < slots.size(); j++) {
            let root = f.m.roots.getOr(slots.getOr(j, 0), 0);
            callee.slots.put(root, captures.getOr(j, 0));
        }
        for (let j = 0; j < args.size(); j++) {
            let param = fn.params.getOr(j, IRField(0, "", 0));
            callee.slots.put(f.m.roots.getOr(param.decl, 0), args.getOr(j, 0));
        }
        if (fn.body.size() == 0 && childOf(f.analysis.tree, fn.decl, "body") == 0) {
            return failed(f, v.source, "Missing compile-time function body");
        }
        runSequence(callee, fn.body);
        if (f.analysis.issues.size() != 0) { return 0; }
        if (state.getOr(0, 0) > 0) { return state.getOr(0, 0); }
        let result = typeAt(f.m, fn.result);
        if (result.name == "Void") { return save(f, Value("void", fn.result, v.source, 0, 0, 0, makeIRIds()), makeIRIds()); }
        break;
    }
    return failed(f, v.source, "Expected a compile-time function result");
}

@private func noMeta(v: Value, x: RuleValue, y: RuleValue) -> RuleValue {
    return RuleValue("error", "", 0);
}

// Metadata participates in the same control flow as ordinary values. Its
// handles stay local to the invocation and have no target representation.
func runMetadata(a: Analysis, m: TypedModule, root: Int, apply: Fn(Value, RuleValue, RuleValue, RuleValue)) -> RuleValue {
    let fuel = makeIRIds();
    fuel.push(100000);
    let flow = makeIRIds();
    flow.push(0);
    let values = makeMetaValues();
    let frame = IRFrame(MetaOps(true, values, apply), a, m, makeTypeIndex(), makeTypeIndex(), flow, fuel, 0);
    let result = runValue(frame, root);
    if (a.issues.size() > 0 || flow.getOr(0, 0) == -3) { return RuleValue("error", "", 0); }
    if (flow.getOr(0, 0) > 0) { result = flow.getOr(0, 0); }
    return values.getOr(result - 1, RuleValue("", "", 0));
}

@private func metaValue(f: IRFrame, key: Int) -> RuleValue {
    return f.meta.values.getOr(key - 1, RuleValue("", "", 0));
}

@private func conditionValue(f: IRFrame, id: Int) -> Bool {
    let result = runValue(f, id);
    if (f.meta.active) {
        let x = metaValue(f, result);
        if (x.kind != "Bool") {
            let v = valueAt(f.m, id);
            failed(f, v.source, "Expected Bool");
            return false;
        }
        return x.number != 0;
    }
    return numberAt(f, result) != 0;
}

@private func metaOperation(f: IRFrame, v: Value) -> Int {
    let apply = f.meta.apply;
    let x = RuleValue("", "", 0);
    let y = x;
    if (v.operands.size() > 0) { x = metaValue(f, runValue(f, v.operands.getOr(0, 0))); }
    if (v.operands.size() > 1) { y = metaValue(f, runValue(f, v.operands.getOr(1, 0))); }
    if (f.analysis.issues.size() > 0) { return 0; }
    let result = apply(v, x, y);
    if (result.kind == "error") {
        f.state.set(0, -3);
        return 0;
    }
    f.meta.values.push(result);
    return f.meta.values.size();
}

@private func runValue(f: IRFrame, id: Int) -> Int {
    if (f.analysis.issues.size() != 0 || (f.meta.active && f.state.getOr(0, 0) == -3)) { return 0; }
    let v = valueAt(f.m, id);
    let op = v.op;
    let args = v.operands;
    let fuel = f.fuel.getOr(0, 0);
    if (fuel <= 0) { return failed(f, v.source, "Compile-time evaluation limit exceeded"); }
    f.fuel.set(0, fuel - 1);
    let first = args.getOr(0, 0);
    if (f.meta.active) {
        if (op == "literal" || op == "string") {
            let ty = typeAt(f.m, v.ty);
            if (op == "string") { f.meta.values.push(RuleValue(ty.name, f.m.strings.getOr(Int(v.literal), ""), 0)); }
            else { f.meta.values.push(RuleValue(ty.name, "", Int(v.literal))); }
            return f.meta.values.size();
        }
        if (startsWith(op, "meta.")) { return metaOperation(f, v); }
    }
    if (op == "scope") {
        runValue(f, first);
        runValue(f, args.getOr(1, 0));
        runValue(f, args.getOr(2, 0));
        return 0;
    }
    if (op == "float") {
        let text = f.m.strings.getOr(Int(v.literal), "");
        let ty = typeAt(f.m, v.ty);
        if (ty.name == "Float32") { return realValue(f, v, Float(strtof(text, null))); }
        return realValue(f, v, strtod(text, null));
    }
    if (op == "literal" || op == "string" || op == "real") { return save(f, v, makeIRIds()); }
    if (op == "load") { return readPlace(f, v.place); }
    if (op == "init" || op == "store" || op == "postStore") {
        // A compound store shares its index with the matching load.
        // Nested updates have their own index cache.
        let update = IRFrame(f.meta, f.analysis, f.m, f.slots, makeTypeIndex(), f.state, f.fuel, f.depth);
        let old = 0;
        if (op != "init") {
            let place = v.place;
            while (place != 0) {
                let loc = placeAt(f.m, place);
                if (loc.kind == "index") { update.path.put(-place, 1); }
                place = loc.base;
            }
            old = readPlace(update, v.place);
        }
        let result = runValue(update, first);
        if (result == 0) { return 0; }
        if (op == "init" && !f.meta.active) {
            let initial = valueAt(f.m, first);
            let event = "onBindingCreated";
            if (initial.op == "load") { event = "onBindingCopied"; }
            result = lifecycleValue(f, v.source, result, event);
        }
        writePlace(update, v.place, result);
        if (op == "postStore") { return old; }
        return result;
    }
    if (op == "return") {
        let key = runValue(f, first);
        if (!f.meta.active) {
            let value = valueAt(f.m, first);
            if (first == 0) { key = save(f, Value("void", v.ty, v.source, 0, 0, 0, makeIRIds()), makeIRIds()); }
            if (value.op == "load") {
                let loc = placeAt(f.m, value.place);
                if (loc.kind == "local") { f.state.set(1, value.place); }
                else { key = lifecycleValue(f, v.source, key, "onBindingCopied"); }
            }
        }
        if (key > 0) { f.state.set(0, key); }
        return 0;
    }
    if (op == "discard" || op == "evaluate") { return runValue(f, first); }
    if (op == "BreakStmt") { f.state.set(0, -1); return 0; }
    if (op == "ContinueStmt") { f.state.set(0, -2); return 0; }
    if (op == "block") {
        runSequence(f, args);
        return 0;
    }
    if (op == "match") {
        let subject = runValue(f, first);
        for (let i = 1; i + 1 < args.size(); i += 2) {
            let pattern = runValue(f, args.getOr(i, 0));
            let equal = false;
            if (f.meta.active) {
                let x = metaValue(f, subject);
                let y = metaValue(f, pattern);
                equal = x.kind == y.kind && x.text == y.text && x.number == y.number;
            } else { equal = numberAt(f, pattern) == numberAt(f, subject); }
            if (equal) { return runValue(f, args.getOr(i + 1, 0)); }
        }
        return runValue(f, args.getOr(args.size() - 1, 0));
    }
    if (op == "IfStmt" || op == "select") {
        if (conditionValue(f, first)) { return runValue(f, args.getOr(1, 0)); }
        if (args.size() > 2) { return runValue(f, args.getOr(2, 0)); }
        return 0;
    }
    if (op == "DoWhileStmt" || op == "DoUntilStmt") {
        while (f.analysis.issues.size() == 0) {
            runValue(f, first);
            let flow = f.state.getOr(0, 0);
            if (flow > 0 || flow == -3) { return 0; }
            f.state.set(0, 0);
            if (flow == -1) { break; }
            let yes = conditionValue(f, args.getOr(1, 0));
            if (yes == (op == "DoUntilStmt")) { break; }
        }
        return 0;
    }
    if (op == "ForStmt" || op == "WhileStmt") {
        let start = 0;
        if (op == "ForStmt") { runValue(f, first); start = 1; }
        while (conditionValue(f, args.getOr(start, 0))) {
            runValue(f, args.getOr(start + 1, 0));
            let flow = f.state.getOr(0, 0);
            if (flow > 0 || flow == -3) { return 0; }
            f.state.set(0, 0);
            if (flow == -1) { break; }
            if (start == 1) { runValue(f, args.getOr(3, 0)); }
        }
        return 0;
    }
    if (op == "&&" || op == "||") {
        let test = runValue(f, first);
        let yes = numberAt(f, test) != 0;
        if ((op == "&&" && !yes) || (op == "||" && yes)) { return test; }
        return runValue(f, args.getOr(1, 0));
    }
    let inputs = makeIRIds();
    for (let i = 0; i < args.size(); i++) {
        let input = runValue(f, args.getOr(i, 0));
        if (input == 0) { return 0; }
        inputs.push(input);
    }
    if (op == "array") {
        // Rectangular literals have row operands but one flat element type.
        // Nested arrays keep the inner array as a first-class element.
        let ty = typeAt(f.m, v.ty);
        let flat = makeIRIds();
        for (let i = 0; i < inputs.size(); i++) {
            let key = inputs.getOr(i, 0);
            let item = valueAt(f.m, key);
            if (item.ty == ty.element) { flat.push(key); }
            else if (item.op == "array") {
                for (let j = 0; j < item.operands.size(); j++) { flat.push(item.operands.getOr(j, 0)); }
            } else { return failed(f, v.source, "Unexpected array element type"); }
        }
        if (flat.size() != ty.extent) { return failed(f, v.source, "Unexpected array extent"); }
        return save(f, v, flat);
    }
    if (op == "construct" || op == "closure") { return save(f, v, inputs); }
    if (op == "call" || op == "inline") {
        let captures = makeIRIds();
        if (op == "inline") {
            let slots = f.analysis.captures.getOr(v.decl, makeSymbols());
            let split = inputs.size() - slots.size();
            if (split < 0) { return failed(f, v.source, "Missing inline captures"); }
            while (inputs.size() > split) { captures.push(inputs.getOr(split, 0)); inputs.removeAt(split); }
        }
        return invoke(f, v, inputs, captures);
    }
    let left = valueAt(f.m, inputs.getOr(0, 0));
    if (op == "indirect" && left.op == "closure") {
        inputs.removeAt(0);
        let direct = Value("call", v.ty, v.source, left.decl, 0, 0, inputs);
        return invoke(f, direct, inputs, left.operands);
    }
    if (left.op == "real") { return realOperation(f, v, left, valueAt(f.m, inputs.getOr(1, 0))); }
    if (op == "convert" && left.op == "literal") {
        let dest = typeAt(f.m, v.ty);
        if (floating(dest.name)) { return realValue(f, v, asReal(f, left)); }
        let n = left.literal;
        if (dest.name == "Int") { n = Int64(Int(n)); }
        else if (dest.name == "UInt32") { n = Int64(UInt32(n)); }
        else if (dest.name == "Int16") { n = Int64(Int16(n)); }
        else if (dest.name == "UInt16") { n = Int64(UInt16(n)); }
        else if (dest.name == "Int8") { n = Int64(Int8(n)); }
        else if (dest.name == "UInt8") { n = Int64(UInt8(n)); }
        return scalar(f, v, n);
    }
    if (op == "Count" && left.op == "array") { return scalar(f, v, Int64(left.operands.size())); }
    if (op == "unary!") {
        if (left.literal == 0) { return scalar(f, v, 1); }
        return scalar(f, v, 0);
    }
    if (op == "unary-") { return scalar(f, v, -left.literal); }
    if (op == "unary+") { return inputs.getOr(0, 0); }
    let right = valueAt(f.m, inputs.getOr(1, 0));
    if (left.op == "literal" && right.op == "literal") {
        let x = left.literal;
        let y = right.literal;
        if (op == "+") { return scalar(f, v, x + y); }
        if (op == "-") { return scalar(f, v, x - y); }
        if (op == "*") { return scalar(f, v, x * y); }
        if (op == "/" || op == "%") {
            if (y == 0) { return failed(f, v.source, "Compile-time evaluation: division by zero"); }
            if (y == Int64(-1) && x < Int64(0) && x == -x) {
                return failed(f, v.source, "Compile-time division overflow");
            }
            if (op == "/") { return scalar(f, v, x / y); }
            return scalar(f, v, x % y);
        }
        let test = false;
        if (op == "==") { test = x == y; }
        else if (op == "!=") { test = x != y; }
        else if (op == "<") { test = x < y; }
        else if (op == ">") { test = x > y; }
        else if (op == "<=") { test = x <= y; }
        else if (op == ">=") { test = x >= y; }
        else { return failed(f, v.source, "Unsupported compile-time operator: " + op); }
        if (test) { return scalar(f, v, 1); }
        return scalar(f, v, 0);
    }
    return failed(f, v.source, "Unsupported compile-time TypedIR operation: " + op);
}

// Specialize after overload resolution. The original function stays available
// for reflection. Each residual entry binds only its runtime parameters.
@private func partialCalls(a: Analysis, m: TypedModule) -> Bool {
    let templates = makeTypeIndex();
    for (let i = 0; i < m.functions.size(); i++) {
        let fn = m.functions.getOr(i, Function(0, "", 0, makeIRFields(), makeIRIds()));
        if (fn.body.size() == 0 || hasModifier(a.tree, fn.decl, "comptime")) { continue; }
        for (let j = 0; j < fn.params.size(); j++) {
            let param = fn.params.getOr(j, IRField(0, "", 0));
            if (hasModifier(a.tree, param.decl, "comptime")) { templates.put(fn.decl, i); break; }
        }
    }
    if (templates.size() == 0) { return false; }
    let changed = false;
    let instances = makeTypeKeys();
    let count = m.values.size();
    for (let i = 0; i < count; i++) {
        let call = valueAt(m, i + 1);
        if (call.op != "call" || !templates.contains(call.decl)) { continue; }
        let fn = m.functions.getOr(templates.getOr(call.decl, 0), Function(0, "", 0, makeIRFields(), makeIRIds()));
        let params = makeIRFields();
        let args = makeIRIds();
        let body = makeIRIds();
        let fuel = makeIRIds();
        fuel.push(100000);
        let frame = IRFrame(MetaOps(false, makeMetaValues(), noMeta), a, m, makeTypeIndex(), makeTypeIndex(), makeIRIds(), fuel, 0);
        let signature = toString(fn.decl);
        for (let j = 0; j < fn.params.size(); j++) {
            let param = fn.params.getOr(j, IRField(0, "", 0));
            let input = call.operands.getOr(j, 0);
            if (!hasModifier(a.tree, param.decl, "comptime")) {
                params.push(param);
                args.push(input);
                continue;
            }
            let key = runValue(frame, input);
            if (key == 0 || a.issues.size() > 0) { return false; }
            let constant = valueAt(m, key);
            if (constant.op == "literal" || constant.op == "real") {
                signature = signature + ":" + toString(Int(constant.literal)) + ":" + toString(Int(UInt64(constant.literal) >> UInt64(32)));
            } else { signature = signature + ":site" + toString(call.source); }
            let binding = makeIRIds();
            binding.push(key);
            m.values.push(Value("init", param.ty, param.decl, param.decl, m.roots.getOr(param.decl, 0), 0, binding));
            body.push(m.values.size());
        }
        let target = instances.getOr(signature, 0);
        if (target == 0) {
            target = call.source;
            instances.put(signature, target);
            for (let j = 0; j < fn.body.size(); j++) { body.push(fn.body.getOr(j, 0)); }
            m.functions.push(Function(target, fn.name + "$partial" + toString(target), fn.result, params, body));
        }
        m.values.set(i, Value("call", call.ty, call.source, target, 0, 0, args));
        changed = true;
    }
    return changed;
}

func evaluateFrames(a: Analysis, m: TypedModule) -> Bool {
    let changed = false;
    let count = m.values.size();
    for (let i = 0; i < count; i++) {
        let v = valueAt(m, i + 1);
        if (v.op != "evaluate" && v.op != "inlineClosure") { continue; }
        changed = true;
        let fuel = makeIRIds();
        fuel.push(100000);
        let frame = IRFrame(MetaOps(false, makeMetaValues(), noMeta), a, m, makeTypeIndex(), makeTypeIndex(), makeIRIds(), fuel, 0);
        if (v.op == "inlineClosure") {
            let target = runValue(frame, v.operands.getOr(0, 0));
            let closure = valueAt(m, target);
            if (a.issues.size() != 0) { return false; }
            if (closure.op != "closure" || hasModifier(a.tree, closure.decl, "comptime")) {
                report(a, v.source, "Expected a runtime closure"); return false;
            }
            let args = makeIRIds();
            for (let j = 1; j < v.operands.size(); j++) { args.push(v.operands.getOr(j, 0)); }
            for (let j = 0; j < closure.operands.size(); j++) { args.push(closure.operands.getOr(j, 0)); }
            m.values.set(i, Value("inline", v.ty, v.source, closure.decl, 0, 0, args));
            continue;
        }
        let id = runValue(frame, i + 1);
        if (id == 0 || a.issues.size() != 0) { return false; }
        let result = valueAt(m, id);
        if (result.ty != v.ty) { report(a, v.source, "Compile-time result type mismatch"); return false; }
        m.values.set(i, Value(result.op, v.ty, v.source, result.decl, 0, result.literal, result.operands));
    }
    if (partialCalls(a, m)) { changed = true; }
    if (a.issues.size() > 0) { return false; }
    if (changed) { publishBodies(m); }
    return true;
}

@private func numberAt(f: IRFrame, id: Int) -> Int64 {
    let v = valueAt(f.m, id);
    return v.literal;
}

// Evaluating a factory can leave dead calls and new capture values after
// the last body. Publish only the reachable graph in operand-first order.
@private func publishValue(m: TypedModule, id: Int, ids: TypeIndex, out: Values) -> Int {
    if (id == 0) { return 0; }
    if (ids.contains(id)) { return ids.getOr(id, 0); }
    let v = valueAt(m, id);
    let place = v.place;
    while (place != 0) {
        let loc = placeAt(m, place);
        if (loc.input != 0) { publishValue(m, loc.input, ids, out); }
        place = loc.base;
    }
    let args = makeIRIds();
    for (let i = 0; i < v.operands.size(); i++) {
        args.push(publishValue(m, v.operands.getOr(i, 0), ids, out));
    }
    out.push(Value(v.op, v.ty, v.source, v.decl, v.place, v.literal, args));
    ids.put(id, out.size());
    return out.size();
}

@private func publishBodies(m: TypedModule) -> Void {
    let ids = makeTypeIndex();
    let out = makeValues();
    for (let i = 0; i < m.functions.size(); i++) {
        let fn = m.functions.getOr(i, Function(0, "", 0, makeIRFields(), makeIRIds()));
        for (let j = 0; j < fn.body.size(); j++) {
            let key = publishValue(m, fn.body.getOr(j, 0), ids, out);
            fn.body.set(j, key);
        }
    }
    for (let i = 0; i < m.places.size(); i++) {
        let p = placeAt(m, i + 1);
        if (p.input != 0) {
            m.places.set(i, Place(p.kind, p.ty, p.source, p.writable, p.decl, p.base, ids.getOr(p.input, 0), p.field));
        }
    }
    m.values.clear();
    for (let i = 0; i < out.size(); i++) {
        m.values.push(out.getOr(i, Value("", 0, 0, 0, 0, 0, makeIRIds())));
    }
}

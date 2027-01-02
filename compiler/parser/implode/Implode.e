import compiler.ast.Tree;
import compiler.ast.Schema;
import compiler.parser.implode.Bindings;
import compiler.parser.implode.Construct;
import compiler.parser.grammar.Lower;
import compiler.parser.sglr.Table;
import compiler.parser.sglr.Forest;
import std.strings;
import std.bitset;

struct Frame { let node: Int; let first: Int; let finish: Bool; }
specialize Frames = std.Vector(Frame);

@private func factory(site: BuildSite, slots: AstSlots) -> AstResult {
    let local = namedNode(site, "Identifier", "$data");
    if (local.id == 0) { return local; }
    let fields = makeAstValues();
    let body = partAt(slotAt(slots, 2), 0);
    fields.push(astChild("name", local.id));
    fields.push(astChild("body", body.id));
    let record = buildNode(site, "StructDecl", fields, true);
    if (record.id == 0) { return record; }
    fields.clear();
    fields.push(astChild("value", local.id));
    let ret = buildNode(site, "ReturnStmt", fields, true);
    if (ret.id == 0) { return ret; }
    fields.clear();
    fields.push(astChild("statements", record.id));
    fields.push(astChild("statements", ret.id));
    let block = buildNode(site, "Block", fields, true);
    if (block.id == 0) { return block; }
    let type = namedNode(site, "NamedType", "Type");
    if (type.id == 0) { return type; }
    fields.clear();
    let name = partAt(slotAt(slots, 0), 0);
    fields.push(astChild("name", name.id));
    fields.push(astChild("result", type.id));
    let params = slotAt(slots, 1);
    for (let i = 0; i < params.size(); i++) {
        let param = partAt(params, i);
        fields.push(astChild("parameters", param.id));
    }
    fields.push(astChild("body", block.id));
    return buildNode(site, "FunctionDecl", fields, true);
}

@private func recordDecl(site: BuildSite, slots: AstSlots, binding: Binding) -> AstResult {
    let params = slotAt(slots, 1);
    let names = makeParts();
    let scalar = false;
    for (let i = 0; i < params.size(); i++) {
        let param = partAt(params, i);
        let modifiers = astGet(site.tree, param.id, "modifiers");
        let initial = astGet(site.tree, param.id, "defaultValue");
        let type = astGet(site.tree, param.id, "type");
        let node = astNode(site.tree, type.child);
        if (modifiers.tag != "" || initial.tag != "" || node.kind != "NamedType") {
            return AstResult(0, "Expected a Type or scalar record parameter");
        }
        let target = astGet(site.tree, type.child, "name");
        if (target.text != "Type") {
            if (target.text != "Int" && target.text != "Bool" && target.text != "String") {
                return AstResult(0, "Unsupported record parameter: " + target.text);
            }
            scalar = true;
        }
        let name = astGet(site.tree, param.id, "name");
        names.push(Part(name.child, "", "", param.span));
    }
    if (scalar) { return factory(site, slots); }
    slots.set(1, names);
    return construct(site, binding, slots);
}

@private func identicalDomain(t: AstTree, x: Int, y: Int) -> Bool {
    let a = astNode(t, x);
    let b = astNode(t, y);
    if (a.kind != b.kind || a.count != b.count) { return false; }
    for (let i = 0; i < a.count; i++) {
        let u = astAt(t, x, i);
        let v = astAt(t, y, i);
        if (u.field != v.field || u.tag != v.tag || u.text != v.text || u.number != v.number) { return false; }
        if (u.child != 0 && !identicalDomain(t, u.child, v.child)) { return false; }
    }
    return true;
}

@private func applyBinding(site: BuildSite, slots: AstSlots, binding: Binding) -> AstResult {
    if (binding.kind == "GenericStructDecl") { return recordDecl(site, slots, binding); }
    if (binding.callee != "") {
        let callee = namedNode(site, "Identifier", binding.callee);
        if (callee.id == 0) { return callee; }
        let args = flattenSlots(slots, 0);
        slots.clear();
        slots.push(nodeSlot(callee.id, site.span));
        slots.push(args);
    } else if (astSchema(binding.kind) == "") {
        site.tree.extensions.put(binding.kind, "Syntax|children:Syntax*|");
        let children = flattenSlots(slots, 0);
        slots.clear();
        slots.push(children);
    }
    if (binding.kind == "ApplyType" && (site.rule.ctor == "Guarded" || site.rule.ctor == "SetDifference" ||
        site.rule.ctor == "SetUnion" || site.rule.ctor == "SetIntersection")) {
        if (site.rule.ctor == "SetUnion" || site.rule.ctor == "SetIntersection") {
            let left = partAt(slotAt(slots, 0), 0);
            let right = partAt(slotAt(slots, 1), 0);
            if (identicalDomain(site.tree, left.id, right.id)) { return AstResult(left.id, ""); }
        }
        let operands = flattenSlots(slots, 0);
        slots.clear();
        slots.push(operands);
    }
    if (site.rule.ctor == "TypeBinding" && binding.kind == "Parameter") {
        slots.push(makeParts()); // empty modifiers
    }
    if (site.rule.ctor == "WhereFunction" && binding.kind == "FunctionDecl") {
        let params = slotAt(slots, 4);
        let args = slotAt(slots, 2);
        for (let i = 0; i < args.size(); i++) { params.push(partAt(args, i)); }
        let lowered = makeAstSlots();
        lowered.push(slotAt(slots, 0));
        lowered.push(slotAt(slots, 1));
        lowered.push(params);
        lowered.push(slotAt(slots, 3));
        lowered.push(slotAt(slots, 5));
        return construct(site, binding, lowered);
    }
    if (site.rule.ctor == "VariadicFunction") {
        let tag = namedNode(site, "Identifier", "$variadic");
        if (tag.id == 0) { return tag; }
        let modifiers = slotAt(slots, 0);
        modifiers.push(Part(tag.id, "", "", site.span));
    }
    return construct(site, binding, slots);
}

// Consume each occurrence independently. A shared forest node can contribute
// different fields to different parents and is never annotated in place.
func implode(tree: AstTree, parsed: ParseResult, text: String, file: Int, bindings: Bindings) -> AstResult {
    if (file < 0 || parsed.offset != len(text)) { return AstResult(0, "invalid source range"); }
    if (parsed.roots.size() == 0 || parsed.table.recovery.size() > 0) {
        return AstResult(0, "expected a strict parse");
    }
    if (ambiguityOffset(parsed) >= 0) { return AstResult(0, "ambiguous input"); }
    let pending = makeFrames();
    let values = makeAstSlots();
    let root = parsed.roots.getOr(0, -1);
    let source = view(text);
    pending.push(Frame(root, 0, false));
    while (pending.size() > 0) {
        let top = pending.size() - 1;
        let frame = pending.getOr(top, Frame(-1, 0, false));
        pending.removeAt(top);
        let node = nodeAt(parsed.forest, frame.node);
        let r = sdfRuleAt(parsed.table.grammar.rules, node.rule);
        let span = AstSpan(file, node.begin, node.end);
        if (startsWith(r.sort, "#layout.")) { continue; }
        if (r.lexical) {
            let slot = makeParts();
            slot.push(Part(0, source.subview(node.begin, node.end).toString(), r.sort, span));
            values.push(slot);
            continue;
        }
        let repeat = startsWith(r.sort, "#repeat.");
        if (!frame.finish) {
            if (repeat || (!r.bracket && r.ctor != "")) {
                pending.push(Frame(frame.node, values.size(), true));
            }
            if (node.alternatives.size() == 0) { continue; }
            let path = node.alternatives.state.slots[0].box.value;
            for (let i = path.size() - 1; i >= 0; i--) {
                pending.push(Frame(path.getOr(i, -1), 0, false));
            }
            continue;
        }
        let slots = makeAstSlots();
        for (let i = frame.first; i < values.size(); i++) { slots.push(slotAt(values, i)); }
        while (values.size() > frame.first) { values.removeAt(values.size() - 1); }
        if (repeat) {
            // An absent optional still occupies its own schema slot.
            values.push(flattenSlots(slots, 0));
            continue;
        }
        let site = BuildSite(tree, span, r);
        let result = applyBinding(site, slots, bindingFor(bindings, r));
        if (result.id == 0) {
            let key = r.sort + "." + r.ctor;
            let loc = bindings.locations.getOr(key, key);
            return AstResult(0, "input byte " + toString(node.begin) + ", " + loc + ": " + result.error);
        }
        values.push(nodeSlot(result.id, span));
    }
    let parts = flattenSlots(values, 0);
    let first = partAt(parts, 0);
    if (parts.size() == 1 && first.id > 0) { return AstResult(first.id, ""); }
    let node = nodeAt(parsed.forest, root);
    let site = BuildSite(tree, AstSpan(file, node.begin, node.end), sdfRuleAt(parsed.table.grammar.rules, node.rule));
    let fields = makeAstValues();
    for (let i = 0; i < parts.size(); i++) {
        let error = appendPart(site, fields, AstRule("items", "Syntax", "*", 0), partAt(parts, i), "Sequence");
        if (error != "") { return AstResult(0, error); }
    }
    if (parts.size() == 1) {
        let token = fields.getOr(0, astChild("", 0));
        return AstResult(token.child, "");
    }
    return buildNode(site, "Sequence", fields, true);
}

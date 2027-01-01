// The case order determines both the discriminant and the union layout.
func expandVariant(decl: Syntax) -> Syntax {
    let name = decl.child("name");
    let tag = syntaxIdentifier(name.text("name") + "$Tag");
    let storage = syntaxIdentifier(name.text("name") + "$Payload");
    let width = quote { UInt8 };
    if (decl.fieldSize("cases") > 256) { width = quote { UInt16 }; }
    if (decl.fieldSize("cases") > 65536) { width = quote { UInt32 }; }

    let layout = quote {
        enum Tag: Width { Dummy }
        union Storage { dummy: Int; }
        struct Variant { let tagSlot: Tag; let dataSlot: Storage; }
    };
    layout = layout.instantiate("Tag", tag, "Width", width, "Storage", storage,
        "Variant", name, "tagSlot", syntaxIdentifier("$tag"), "dataSlot", syntaxIdentifier("$data"));
    let tags = layout[0];
    let payload = quote {};
    let result = quote {};
    while (payload.childCount < decl.fieldSize("cases")) {
        let item = decl.child("cases", payload.childCount);
        let key = item.child("name");
        if (decl.symbolCount("Elite.VariantCase", key.text("name")) > 1) {
            return syntaxError("Duplicate variant case: " + key.text("name"));
        }
        let row = syntaxIdentifier(storage.text("name") + "$" + key.text("name"));
        let factory = syntaxIdentifier(name.text("name") + "$make$" + key.text("name"));
        let entry = quote {
            struct Row {}
            @private func Factory() -> Variant { return Variant(Tag.Key, Storage(Key: Row())); }
            let Key: Row;
            enum Cases { Key }
        };
        entry = entry.instantiate("Row", row, "Factory", factory, "Variant", name,
            "Tag", tag, "Key", key, "Storage", storage);
        let fields = quote {};
        let make = entry[1];
        let init = quote { Row() };
        init = init.instantiate("Row", row);
        while (fields.childCount < item.fieldSize("parameters")) {
            let param = item.child("parameters", fields.childCount);
            if (param.fieldSize("modifiers") > 0) {
                return syntaxError("Unexpected variant field annotation");
            }
            let field = quote { let Slot: Element; };
            field = field.instantiate("Slot", param.child("name"), "Element", param.child("type"));
            fields = fields.appendChild("statements", field[0]);
            make = make.appendChild("parameters", param);
            init = init.appendChild("arguments", param.child("name"));
        }
        let body = make.child("body");
        let ret = body[0];
        let value = ret.child("value");
        let data = value.child("arguments", 1);
        let arg = data.child("arguments", 0);
        data = data.withChild("arguments", arg.withChild("value", init));
        value = value.withChild("arguments", data, 1);
        body = body.withChild("statements", ret.withChild("value", value));
        result = result.appendChild("statements", entry[0].withChild("body", fields));
        result = result.appendChild("statements", make.withChild("body", body));
        payload = payload.appendChild("statements", entry[2]);
        tags = tags.appendChild("variants", entry[3].child("variants"));
    }
    result = result.appendChild("statements", tags.withoutChild("variants", 0));
    result = result.appendChild("statements", layout[1].withChild("body", payload));
    return result.appendChild("statements", layout[2]);
}

// Patterns and constructors share exactly the same case lookup.
func resolveCase(decl: Syntax, key: Syntax) -> Syntax {
    if (decl.symbolCount("Elite.VariantCase", key.text("name")) == 0) {
        return syntaxError("Unknown variant case: " + decl.child("name").text("name") + "." + key.text("name"));
    }
    return decl.symbol("Elite.VariantCase", key.text("name"));
}

// Only a matching arm may read its payload. The host supplies a fresh name
// for the subject and keeps the original arm body and its source locations.
func bindPayload(pattern: Syntax, decl: Syntax, label: Syntax, subject: Syntax) -> Syntax {
    let item = resolveCase(decl, label);
    let args = quote { Empty() };
    if (pattern.kind == "Elite.CallExpr") { args = pattern; }
    let key = item.child("name");
    if (args.fieldSize("arguments") != item.fieldSize("parameters")) {
        return syntaxError("Wrong variant pattern arity: " + key.text("name"));
    }
    let bindings = quote {};
    let params = item;
    while (args.fieldSize("arguments") > 0) {
        let local = args.child("arguments");
        if (local.kind != "Elite.Identifier") { return syntaxError("Expected variant binding"); }
        if (local.text("name") != "_") {
            let param = params.child("parameters");
            let binding = quote { let Local = Subject.Data.Key.Field; };
            binding = binding.instantiate("Local", local, "Subject", subject,
                "Data", syntaxIdentifier("$data"), "Key", key, "Field", param.child("name"));
            bindings = bindings.appendChild("statements", binding[0]);
        }
        args = args.withoutChild("arguments", 0);
        params = params.withoutChild("parameters", 0);
    }
    return bindings;
}

// Both Choice.None and Choice.Pair(...) call the private case factory.
func constructCase(site: Syntax, decl: Syntax, label: Syntax) -> Syntax {
    let item = resolveCase(decl, label);
    let owner = decl.child("name").text("name");
    let key = item.child("name").text("name");
    let factory = syntaxIdentifier(owner + "$make$" + key);
    if (site.kind == "Elite.CallExpr") {
        return site.withChild("callee", factory);
    }
    let call = quote { Factory() };
    return call.instantiate("Factory", factory);
}

// Accept only a direct case reference with a known variant owner. Ordinary
// enum matches, wildcard arms and unrelated member accesses remain intact.
func caseOwner(member: Syntax, variants: Syntax) -> Syntax {
    if (member.kind == "Elite.MemberExpr") {
        let base = member.child("object");
        if (base.kind == "Elite.Identifier") {
            if (variants.symbolCount("Elite.VariantDecl", base.text("name")) > 0) {
                return variants.symbol("Elite.VariantDecl", base.text("name"));
            }
        }
    }
    return quote {};
}

func expandConstructor(site: Syntax, variants: Syntax) -> Syntax {
    let member = site;
    if (site.kind == "Elite.CallExpr") { member = site.child("callee"); }
    let decl = caseOwner(member, variants);
    if (decl.kind != "Elite.VariantDecl") { return site; }
    return constructCase(site, decl, member.child("member"));
}

func expandArm(arm: Syntax, decl: Syntax, label: Syntax, subject: Syntax) -> Syntax {
    let bindings = bindPayload(arm.child("pattern"), decl, label, subject);
    let tag = syntaxIdentifier(decl.child("name").text("name") + "$Tag");
    let test = quote { Tag.Case };
    test = test.instantiate("Tag", tag, "Case", label);
    let updated = arm.withChild("pattern", test);
    if (arm.kind == "Elite.MatchArm") {
        let value = quote { let holder = 0; holder };
        value = value.withChild("body", bindings);
        value = value.withChild("result", arm.child("result"));
        return updated.withChild("result", value);
    }
    let body = arm.child("body");
    while (body.childCount > 0) {
        bindings = bindings.appendChild("statements", body[0]);
        body = body.withoutChild("statements", 0);
    }
    return updated.withChild("body", bindings);
}

func expandMatch(site: Syntax, variants: Syntax) -> Syntax {
    let pending = site.children("arms");
    let dispatch = site;
    let owner = quote {};
    let subject = syntaxFresh("subject");
    while (pending.childCount > 0) {
        let arm = pending[0];
        let member = arm.child("pattern");
        if (member.kind == "Elite.CallExpr") { member = member.child("callee"); }
        let decl = caseOwner(member, variants);
        if (decl.kind == "Elite.VariantDecl") {
            if (owner.kind == "Elite.VariantDecl") {
                if (owner.child("name").text("name") != decl.child("name").text("name")) {
                    return syntaxError("Mixed variant patterns");
                }
            }
            owner = decl;
            let index = site.fieldSize("arms") - pending.childCount;
            let updated = expandArm(arm, decl, member.child("member"), subject);
            dispatch = dispatch.withChild("arms", updated, index);
        }
        pending = pending.withoutChild("items", 0);
    }
    if (owner.kind != "Elite.VariantDecl") { return site; }

    // Bind the original subject exactly once, then let normal enum matching
    // check exhaustiveness and duplicates. Payload reads stay inside each arm.
    let init = quote { let Subject: Owner = Input; };
    init = init.instantiate("Subject", subject, "Owner", owner.child("name"));
    init = init.withChild("statements", init[0].withChild("initializer", site.child("subject")));
    let tag = quote { Subject.Tag };
    tag = tag.instantiate("Subject", subject, "Tag", syntaxIdentifier("$tag"));
    dispatch = dispatch.withChild("subject", tag);
    if (site.kind == "Elite.MatchExpr") {
        let value = quote { let holder = 0; holder };
        value = value.withChild("body", init);
        return value.withChild("result", dispatch);
    }
    return init.appendChild("statements", dispatch);
}

func checkLocal(local: Syntax, variants: Syntax) -> Syntax {
    if (local.fieldSize("initializer") == 0 && local.fieldSize("type") > 0) {
        let t = local.child("type");
        if (t.kind == "Elite.NamedType") {
            if (variants.symbolCount("Elite.VariantDecl", t.text("name")) > 0) {
                return syntaxError("Variant requires an initializer: " + local.child("name").text("name"));
            }
        }
    }
    return local;
}

func checkFunction(fn: Syntax, variants: Syntax) -> Syntax {
    if (fn.fieldSize("body") > 0) {
        let checked = fn.child("body").rewrite("Elite.VarDecl", checkLocal, variants);
    }
    return fn;
}

func expand(program: Syntax) -> Syntax {
    let variants = quote {};
    let generated = quote {};
    let source = quote {};
    let todo = program;
    while (todo.childCount > 0) {
        let item = todo[0];
        if (item.kind == "Elite.VariantDecl") {
            let name = item.child("name").text("name");
            if (variants.symbolCount("Elite.VariantDecl", name) > 0) {
                return syntaxError("Duplicate variant: " + name);
            }
            variants = variants.appendChild("statements", item);
            let output = expandVariant(item);
            while (output.childCount > 0) {
                generated = generated.appendChild("statements", output[0]);
                output = output.withoutChild("statements", 0);
            }
        } else {
            source = source.appendChild("statements", item);
        }
        todo = todo.withoutChild("statements", 0);
    }
    if (variants.childCount == 0) { return program; }
    source = source.rewrite("Elite.FunctionDecl", checkFunction, variants);
    source = source.rewrite("Elite.MatchExpr", expandMatch, variants);
    source = source.rewrite("Elite.MatchStmt", expandMatch, variants);
    source = source.rewrite("Elite.CallExpr", expandConstructor, variants);
    source = source.rewrite("Elite.MemberExpr", expandConstructor, variants);
    while (source.childCount > 0) {
        generated = generated.appendChild("statements", source[0]);
        source = source.withoutChild("statements", 0);
    }
    return generated;
}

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

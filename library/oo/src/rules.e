// Methods arrive in the resolved order shared by views and constructors.
func makeView(name: Syntax, methods: Syntax) -> Syntax {
    let pattern = quote { struct View { let Owner: library.oo.views.OOOwner; } };
    pattern = pattern.instantiate("View", name, "Owner", syntaxIdentifier("$owner"));
    let fields = pattern[0].child("body");
    let todo = methods;
    while (todo.childCount > 0) {
        let method = todo[0];
        let key = syntaxIdentifier("$method$" + method.child("name").text("name"));
        let slot = quote { let Slot: Fn(); };
        slot = slot.instantiate("Slot", key);
        let signature = slot[0].child("type");
        while (signature.childCount < method.fieldSize("parameters")) {
            let param = method.child("parameters", signature.childCount);
            signature = signature.appendChild("arguments", param.child("type"));
        }
        signature = signature.appendChild("arguments", method.child("result"));
        fields = fields.appendChild("statements", slot[0].withChild("type", signature));
        todo = todo.withoutChild("statements", 0);
    }
    return pattern.withChild("statements", pattern[0].withChild("body", fields));
}

func projectView(source: Syntax, target: Syntax, methods: Syntax, projection: Syntax) -> Syntax {
    let pattern = quote {
        @private func Project(self: Source) -> Target { return Build(self.Owner); }
    };
    pattern = pattern.instantiate("Project", projection, "Source", source, "Target", target,
        "Build", syntaxIdentifier("$view$" + target.text("name")), "Owner", syntaxIdentifier("$owner"));
    let body = pattern[0].child("body");
    let value = body[0].child("value");
    let todo = methods;
    while (todo.childCount > 0) {
        let field = quote { self.Slot };
        let key = syntaxIdentifier("$method$" + todo[0].child("name").text("name"));
        value = value.appendChild("arguments", field.instantiate("Slot", key));
        todo = todo.withoutChild("statements", 0);
    }
    body = body.withChild("statements", body[0].withChild("value", value));
    return pattern.withChild("statements", pattern[0].withChild("body", body));
}

// A body is specialized for the concrete state, even when inherited.
func implementationName(leaf: Syntax, owner: Syntax, key: Syntax) -> Syntax {
    return syntaxIdentifier("$impl$" + leaf.text("name") + "$" + owner.text("name") + "$" + key.text("name"));
}

// The host has checked the hierarchy for cycles and signature mismatches.
// Search declarations, not flattened method tables, for the defining class.
func methodTarget(classes: Syntax, leaf: Syntax, start: Syntax, key: Syntax) -> Syntax {
    let current = classes.symbol("Elite.OOClassDecl", start.text("name"));
    while (current.child("body").symbolCount("Elite.FunctionDecl", key.text("name")) == 0) {
        if (current.fieldSize("parent") == 0) {
            return syntaxError("Unknown method: " + start.text("name") + "." + key.text("name"));
        }
        current = classes.symbol("Elite.OOClassDecl", current.child("parent").text("name"));
    }
    return implementationName(leaf, current.child("name"), key);
}

// self dispatches from the concrete class. super starts above the lexical owner.
func invokeMethod(site: Syntax, classes: Syntax, leaf: Syntax, owner: Syntax) -> Syntax {
    let member = site.child("callee");
    let start = leaf;
    if (member.child("object").text("name") == "super") {
        if (owner.fieldSize("parent") == 0) {
            return syntaxError("No superclass: " + owner.child("name").text("name"));
        }
        start = owner.child("parent");
    }
    let implementation = methodTarget(classes, leaf, start, member.child("member"));
    let call = quote { Method(self) };
    call = call.instantiate("Method", implementation);
    let rest = site;
    while (rest.fieldSize("arguments") > 0) {
        call = call.appendChild("arguments", rest.child("arguments"));
        rest = rest.withoutChild("arguments", 0);
    }
    return call;
}

// Only replace type occurrences. A value with the same spelling stays local.
func bindType(node: Syntax, parameters: Syntax, arguments: Syntax) -> Syntax {
    let i = 0;
    while (i < parameters.childCount) {
        if (node.text("name") == parameters[i].text("name")) {
            return arguments[i];
        }
        i = i + 1;
    }
    return node;
}

// The host has resolved the inner callee as a template. Only now may
// expression syntax like Stack(T) be interpreted as a type application.
func application(inner: Syntax) -> Syntax {
    return inner.asType();
}

// Inspect the definition even for shared instances imported from a module.
// Replacing just the callee preserves argument order, labels and locations.
func construct(call: Syntax, body: Syntax, instance: Syntax) -> Syntax {
    if (body.symbolCount("Elite.FunctionDecl", "makeSelf") > 0) {
        return call.withChild("callee", syntaxIdentifier("make" + instance.text("name")));
    }
    return call.withChild("callee", instance);
}

func expand(bodySyntax: Syntax, instance: Syntax, parameters: Syntax, arguments: Syntax) -> Syntax {
    let name = instance.text("name");
    // Rename before binding so caller-supplied types remain opaque.
    let body = bodySyntax.renameNames(parameters,
        "suffix", "Self", name,
        "prefix", "shared__", "$",
        "infix", "__", name + "$");
    return bindParameters(body, parameters, arguments);
}

// A parameter annotation sees only the prefix already bound by the caller.
func bindParameters(body: Syntax, parameters: Syntax, arguments: Syntax) -> Syntax {
    let typed = body.rewrite("Elite.NamedType", bindType, parameters, arguments);
    return typed.bindValues(parameters, arguments);
}

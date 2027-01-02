// A class with no subclass is an exact receiver. Its view stores the instance
// pointer and omits method slots so calls can name the final implementation.
func exactClass(types: Syntax, name: Syntax) -> Bool {
    let todo = types;
    while (todo.childCount > 0) {
        let decl = todo[0];
        if (decl.kind == "Elite.OOClassDecl") {
            if (decl.fieldSize("parent") > 0) {
                if (decl.child("parent").text("name") == name.text("name")) {
                    return false;
                }
            }
        }
        todo = todo.withoutChild("statements", 0);
    }
    return true;
}

// Methods arrive in the resolved order shared by views and constructors.
// Exact classes keep $owner and $instance. Interfaces and base classes keep
// one bound Fn per method so a projected receiver can still dispatch.
func makeView(name: Syntax, methods: Syntax, exact: Bool) -> Syntax {
    let pattern = quote { struct View { let Owner: library.oo.views.OOOwner; } };
    pattern = pattern.instantiate("View", name, "Owner", syntaxIdentifier("$owner"));
    let fields = pattern[0].child("body");
    if (exact) {
        let slot = quote { let Instance: *State; };
        slot = slot.instantiate("Instance", syntaxIdentifier("$instance"),
            "State", syntaxIdentifier("$state$" + name.text("name")));
        fields = fields.appendChild("statements", slot[0]);
        return pattern.withChild("statements", pattern[0].withChild("body", fields));
    }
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

// A body is specialized for the concrete state, even when inherited.
func implementationName(leaf: Syntax, owner: Syntax, key: Syntax) -> Syntax {
    return syntaxIdentifier("$impl$" + leaf.text("name") + "$" + owner.text("name") + "$" + key.text("name"));
}

// orderTypes and checkMethod have validated the hierarchy and overrides.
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

func bindMethod(method: Syntax, target: Syntax, instance: Syntax) -> Syntax {
    let closure = quote { () => Target(Instance) };
    closure = closure.instantiate("Target", target, "Instance", instance);
    let call = closure.child("body");
    while (closure.fieldSize("parameters") < method.fieldSize("parameters")) {
        let param = method.child("parameters", closure.fieldSize("parameters"));
        closure = closure.appendChild("parameters", param);
        call = call.appendChild("arguments", param.child("name"));
    }
    return closure.withChild("body", call);
}

func projectView(source: Syntax, target: Syntax, methods: Syntax, projection: Syntax,
    types: Syntax, exact: Bool) -> Syntax {
    let pattern = quote {
        @private func Project(self: Source) -> Target { return Build(self.Owner); }
    };
    if (exact) {
        pattern = quote {
            @private func Project(self: Source) -> Target {
                let Instance: *State = self.Receiver;
                return Build(self.Owner);
            }
        };
        pattern = pattern.instantiate("State", syntaxIdentifier("$state$" + source.text("name")),
            "Instance", syntaxIdentifier("$instance"), "Receiver", syntaxIdentifier("$instance"));
    }
    pattern = pattern.instantiate("Project", projection, "Source", source, "Target", target,
        "Build", syntaxIdentifier("$view$" + target.text("name")), "Owner", syntaxIdentifier("$owner"));
    let body = pattern[0].child("body");
    let ret = body[body.childCount - 1];
    let value = ret.child("value");
    let todo = methods;
    while (todo.childCount > 0) {
        if (exact) {
            let impl = methodTarget(types, source, source, todo[0].child("name"));
            value = value.appendChild("arguments", bindMethod(todo[0], impl, syntaxIdentifier("$instance")));
        } else {
            let field = quote { self.Slot };
            let key = syntaxIdentifier("$method$" + todo[0].child("name").text("name"));
            value = value.appendChild("arguments", field.instantiate("Slot", key));
        }
        todo = todo.withoutChild("statements", 0);
    }
    body = body.withChild("statements", ret.withChild("value", value), body.childCount - 1);
    return pattern.withChild("statements", pattern[0].withChild("body", body));
}

// self dispatches from the concrete class. super starts above the lexical owner.
func invokeMethod(site: Syntax, classes: Syntax, leaf: Syntax, owner: Syntax) -> Syntax {
    let member = site.child("callee");
    if (member.kind != "Elite.MemberExpr") { return site; }
    if (member.child("object").kind != "Elite.Identifier") { return site; }
    let receiver = member.child("object").text("name");
    if (receiver != "self" && receiver != "super") { return site; }
    let start = leaf;
    if (receiver == "super") {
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

// Validate each edge before constructing any layouts. Interfaces precede
// classes. Each unvisited parent chain is appended from base to leaf.
func orderTypes(types: Syntax) -> Syntax {
    let ordered = quote {};
    let todo = types;
    while (todo.childCount > 0) {
        let decl = todo[0];
        if (decl.kind == "Elite.OOInterfaceDecl") {
            ordered = ordered.appendChild("statements", decl);
        }
        todo = todo.withoutChild("statements", 0);
    }
    todo = types;
    while (todo.childCount > 0) {
        let current = todo[0];
        if (current.kind == "Elite.OOClassDecl") {
            let remaining = current;
            let seen = quote {};
            while (remaining.fieldSize("contracts") > 0) {
                let name = remaining.child("contracts").text("name");
                if (seen.symbolCount("Elite.OOInterfaceDecl", name) > 0) {
                    return syntaxError("Duplicate interface: " + name);
                }
                if (types.symbolCount("Elite.OOClassDecl", name) > 0) {
                    return syntaxError("Expected interface: " + name);
                }
                if (types.symbolCount("Elite.OOInterfaceDecl", name) == 0) {
                    return syntaxError("Unknown OO type: " + name);
                }
                seen = seen.appendChild("statements", types.symbol("Elite.OOInterfaceDecl", name));
                remaining = remaining.withoutChild("contracts", 0);
            }

            let path = quote {};
            while (ordered.symbolCount("Elite.OOClassDecl", current.child("name").text("name")) == 0) {
                let name = current.child("name").text("name");
                if (path.symbolCount("Elite.OOClassDecl", name) > 0) {
                    return syntaxError("Inheritance cycle: " + name);
                }
                if (current.fieldSize("parent") == 0) {
                    ordered = ordered.appendChild("statements", current);
                } else {
                    path = path.appendChild("statements", current);
                    let parent = current.child("parent").text("name");
                    if (types.symbolCount("Elite.OOInterfaceDecl", parent) > 0) {
                        return syntaxError("Expected base class: " + parent);
                    }
                    if (types.symbolCount("Elite.OOClassDecl", parent) == 0) {
                        return syntaxError("Unknown OO type: " + parent);
                    }
                    current = types.symbol("Elite.OOClassDecl", parent);
                }
            }
            while (path.childCount > 0) {
                let last = path.childCount - 1;
                ordered = ordered.appendChild("statements", path[last]);
                path = path.withoutChild("statements", last);
            }
        }
        todo = todo.withoutChild("statements", 0);
    }
    return ordered;
}

// Parameter names may differ. Parameter order and nested type structure matter.
func sameSignature(actual: Syntax, expected: Syntax) -> Bool {
    if (actual.fieldSize("parameters") != expected.fieldSize("parameters")) { return false; }
    if (actual.child("result").sameTree(expected.child("result")) == false) { return false; }
    let left = actual;
    let right = expected;
    while (left.fieldSize("parameters") > 0) {
        let a = left.child("parameters").child("type");
        let b = right.child("parameters").child("type");
        if (a.sameTree(b) == false) { return false; }
        left = left.withoutChild("parameters", 0);
        right = right.withoutChild("parameters", 0);
    }
    return true;
}

func checkMethod(owner: Syntax, method: Syntax, inherited: Syntax) -> Syntax {
    let name = method.child("name").text("name");
    let label = owner.child("name").text("name") + "." + name;
    if ((method.fieldSize("body") == 0) != (owner.kind == "Elite.OOInterfaceDecl")) {
        return syntaxError("Invalid method body: " + label);
    }
    if (method.fieldSize("body") > 0) {
        let validated = method.child("body").rewrite("Elite.Identifier", checkReceiver);
    }
    let rest = method;
    while (rest.fieldSize("parameters") > 0) {
        let param = rest.child("parameters");
        let key = param.child("name").text("name");
        if (param.fieldSize("defaultValue") > 0 || key == "self" || key == "super") {
            return syntaxError("Invalid method parameter: " + label);
        }
        rest = rest.withoutChild("parameters", 0);
    }
    let marked = method.fieldSize("modifiers") > 0;
    if (marked) {
        if (method.fieldSize("modifiers") != 1 || method.child("modifiers").text("name") != "override") {
            return syntaxError("Unsupported method modifier: " + label);
        }
    }
    if (inherited.symbolCount("Elite.FunctionDecl", name) > 0) {
        if (marked == false) { return syntaxError("Missing @override: " + label); }
        let base = inherited.symbol("Elite.FunctionDecl", name);
        if (sameSignature(method, base) == false) {
            return syntaxError("Override signature mismatch: " + label);
        }
    } else {
        if (marked) { return syntaxError("Nothing to override: " + label); }
    }
    return method;
}

func checkContract(owner: Syntax, contract: Syntax, methods: Syntax) -> Syntax {
    let todo = contract.child("body");
    while (todo.childCount > 0) {
        let required = todo[0];
        let name = required.child("name").text("name");
        let label = owner.text("name") + " implements " + contract.child("name").text("name") + "." + name;
        if (methods.symbolCount("Elite.FunctionDecl", name) == 0) {
            return syntaxError("Missing method: " + label);
        }
        let actual = methods.symbol("Elite.FunctionDecl", name);
        if (sameSignature(actual, required) == false) {
            return syntaxError("Interface signature mismatch: " + label);
        }
        todo = todo.withoutChild("statements", 0);
    }
    return contract;
}

// Keep flattened members in a copy of the declaration. The unmodified tree
// remains available for locating the lexical owner of inherited bodies.
func layout(decl: Syntax, layouts: Syntax) -> Syntax {
    let name = decl.child("name").text("name");
    let body = decl.child("body");
    let inherited = quote {};
    if (decl.kind == "Elite.OOClassDecl") {
        if (decl.fieldSize("parent") > 0) {
            let base = layouts.symbol("Elite.OOClassDecl", decl.child("parent").text("name"));
            inherited = base.child("body");
        }
    }

    let members = quote {};
    let todo = inherited;
    while (todo.childCount > 0) {
        let entry = todo[0];
        let key = entry.child("name").text("name");
        if (entry.kind != "Elite.FunctionDecl" || body.symbolCount("Elite.FunctionDecl", key) == 0) {
            members = members.appendChild("statements", entry);
        }
        todo = todo.withoutChild("statements", 0);
    }
    todo = body;
    while (todo.childCount > 0) {
        let entry = todo[0];
        if (entry.kind == "Elite.VarDecl" && decl.kind == "Elite.OOClassDecl") {
            let key = entry.child("name").text("name");
            if (entry.fieldSize("type") == 0 || key == "self" || key == "super" ||
                members.symbolCount("Elite.VarDecl", key) > 0 ||
                inherited.symbolCount("Elite.FunctionDecl", key) > 0 ||
                members.symbolCount("Elite.FunctionDecl", key) > 0) {
                return syntaxError("Invalid or duplicate field: " + name + "." + key);
            }
        } else {
            if (entry.kind != "Elite.FunctionDecl") { return syntaxError("Expected method in " + name); }
            let key = entry.child("name").text("name");
            if (members.symbolCount("Elite.FunctionDecl", key) > 0 ||
                members.symbolCount("Elite.VarDecl", key) > 0) {
                return syntaxError("Duplicate member: " + name + "." + key);
            }
            let checked = checkMethod(decl, entry, inherited);
        }
        members = members.appendChild("statements", entry);
        todo = todo.withoutChild("statements", 0);
    }
    return decl.withChild("body", members);
}

func methodsOf(decl: Syntax) -> Syntax {
    let todo = decl.child("body");
    let methods = quote {};
    while (todo.childCount > 0) {
        if (todo[0].kind == "Elite.FunctionDecl") {
            methods = methods.appendChild("statements", todo[0]);
        }
        todo = todo.withoutChild("statements", 0);
    }
    return methods.sortedByName("statements");
}

// The state and constructor have identical field order, including defaults.
// Only the owner closure deletes the instance. Method closures borrow it.
func makeInstance(types: Syntax, decl: Syntax, methods: Syntax, exact: Bool) -> Syntax {
    let name = decl.child("name");
    let state = syntaxIdentifier("$state$" + name.text("name"));
    let instance = syntaxIdentifier("$instance");
    let skeleton = quote {
        struct State {}
        @private func Destroy(self: *State) -> Void { delete self; }
        @public func Object() -> Object {
            let Instance: *State = new State();
            return View(library.oo.views.ooOwner(() => Destroy(Instance)));
        }
    };
    skeleton = skeleton.instantiate("State", state, "Instance", instance, "Object", name,
        "Destroy", syntaxIdentifier("$destroy$" + name.text("name")),
        "View", syntaxIdentifier("$view$" + name.text("name")));
    let fields = quote {};
    let factory = skeleton[2];
    let body = factory.child("body");
    let allocation = body[0].child("initializer");
    let todo = decl.child("body");
    while (todo.childCount > 0) {
        let field = todo[0];
        if (field.kind == "Elite.VarDecl") {
            fields = fields.appendChild("statements", field);
            let pattern = quote { (Slot: Element) => Slot };
            pattern = pattern.instantiate("Slot", field.child("name"), "Element", field.child("type"));
            let param = pattern.child("parameters");
            if (field.fieldSize("initializer") > 0) {
                param = param.appendChild("defaultValue", field.child("initializer"));
            }
            factory = factory.appendChild("parameters", param);
            allocation = allocation.appendChild("arguments", field.child("name"));
        }
        todo = todo.withoutChild("statements", 0);
    }
    let view = body[1].child("value");
    if (exact) {
        view = view.appendChild("arguments", instance);
    } else {
        todo = methods;
        while (todo.childCount > 0) {
            let method = todo[0];
            let target = methodTarget(types, name, name, method.child("name"));
            view = view.appendChild("arguments", bindMethod(method, target, instance));
            todo = todo.withoutChild("statements", 0);
        }
    }
    body = body.withChild("statements", body[0].withChild("initializer", allocation), 0);
    body = body.withChild("statements", body[1].withChild("value", view), 1);
    skeleton = skeleton.withChild("statements", skeleton[0].withChild("body", fields), 0);
    return skeleton.withChild("statements", factory.withChild("body", body), 2);
}

func layoutAll(types: Syntax) -> Syntax {
    let ordered = orderTypes(types);
    let layouts = quote {};
    while (layouts.childCount < ordered.childCount) {
        let decl = ordered[layouts.childCount];
        let merged = layout(decl, layouts);
        if (decl.kind == "Elite.OOClassDecl") {
            let todo = decl;
            while (todo.fieldSize("contracts") > 0) {
                let name = todo.child("contracts").text("name");
                let contract = layouts.symbol("Elite.OOInterfaceDecl", name);
                let checked = checkContract(decl.child("name"), contract, merged.child("body"));
                todo = todo.withoutChild("contracts", 0);
            }
        }
        layouts = layouts.appendChild("statements", merged);
    }
    return layouts;
}

// Specialize a lexical method for a concrete receiver without changing
// the binding of super in inherited bodies.
func specializeMethod(method: Syntax, types: Syntax, leaf: Syntax, owner: Syntax) -> Syntax {
    let target = implementationName(leaf, owner.child("name"), method.child("name"));
    let skeleton = quote { @private func Target(self: *State) -> Result {} };
    skeleton = skeleton.instantiate("Target", target, "State", syntaxIdentifier("$state$" + leaf.text("name")),
        "Result", method.child("result"));
    let fn = skeleton[0];
    while (fn.fieldSize("parameters") <= method.fieldSize("parameters")) {
        let index = fn.fieldSize("parameters") - 1;
        fn = fn.appendChild("parameters", method.child("parameters", index));
    }
    let body = method.child("body");
    body = body.rewrite("Elite.CallExpr", invokeMethod, types, leaf, owner);
    return fn.withChild("body", body);
}

// Exact receivers call one stable entry. The leaf may inherit the body from
// an ancestor, so the translator cannot recover the owner from the class name.
func dispatchMethod(method: Syntax, types: Syntax, leaf: Syntax) -> Syntax {
    let target = syntaxIdentifier("$call$" + leaf.text("name") + "$" + method.child("name").text("name"));
    let impl = methodTarget(types, leaf, leaf, method.child("name"));
    let result = method.child("result");
    let voidResult = result.kind == "Elite.NamedType" && result.text("name") == "Void";
    let skeleton = quote { @private func Target(self: *State) -> Result { return Impl(self); } };
    if (voidResult) {
        skeleton = quote { @private func Target(self: *State) -> Result { Impl(self); } };
    }
    skeleton = skeleton.instantiate("Target", target, "State", syntaxIdentifier("$state$" + leaf.text("name")),
        "Result", result, "Impl", impl);
    let fn = skeleton[0];
    let body = fn.child("body");
    if (voidResult) {
        let call = body[0].child("expression");
        while (fn.fieldSize("parameters") <= method.fieldSize("parameters")) {
            let index = fn.fieldSize("parameters") - 1;
            let param = method.child("parameters", index);
            fn = fn.appendChild("parameters", param);
            call = call.appendChild("arguments", param.child("name"));
        }
        body = body.withChild("statements", body[0].withChild("expression", call), 0);
        return fn.withChild("body", body);
    }
    let call = body[0].child("value");
    while (fn.fieldSize("parameters") <= method.fieldSize("parameters")) {
        let index = fn.fieldSize("parameters") - 1;
        let param = method.child("parameters", index);
        fn = fn.appendChild("parameters", param);
        call = call.appendChild("arguments", param.child("name"));
    }
    body = body.withChild("statements", body[0].withChild("value", call), 0);
    return fn.withChild("body", body);
}

func emitType(decl: Syntax, types: Syntax, layouts: Syntax) -> Syntax {
    let leaf = decl.child("name");
    let methods = methodsOf(decl);
    let exact = decl.kind == "Elite.OOClassDecl" && exactClass(types, leaf);
    let output = makeView(leaf, methods, exact);
    if (decl.kind == "Elite.OOInterfaceDecl") { return output; }
    let instance = makeInstance(types, decl, methods, exact);
    while (instance.childCount > 0) {
        output = output.appendChild("statements", instance[0]);
        instance = instance.withoutChild("statements", 0);
    }

    let views = quote {};
    let owner = types.symbol("Elite.OOClassDecl", leaf.text("name"));
    while (owner.kind == "Elite.OOClassDecl") {
        let local = methodsOf(owner);
        while (local.childCount > 0) {
            let fn = specializeMethod(local[0], types, leaf, owner);
            output = output.appendChild("statements", fn);
            local = local.withoutChild("statements", 0);
        }
        let todo = owner;
        while (todo.fieldSize("contracts") > 0) {
            let key = todo.child("contracts").text("name");
            if (views.symbolCount("Elite.OOInterfaceDecl", key) == 0) {
                views = views.appendChild("statements", layouts.symbol("Elite.OOInterfaceDecl", key));
            }
            todo = todo.withoutChild("contracts", 0);
        }
        if (owner.fieldSize("parent") > 0) {
            let parent = owner.child("parent").text("name");
            views = views.appendChild("statements", layouts.symbol("Elite.OOClassDecl", parent));
            owner = types.symbol("Elite.OOClassDecl", parent);
        } else {
            owner = quote {};
        }
    }

    if (exact) {
        let local = methods;
        while (local.childCount > 0) {
            output = output.appendChild("statements", dispatchMethod(local[0], types, leaf));
            local = local.withoutChild("statements", 0);
        }
    }

    while (views.childCount > 0) {
        let target = views[0].child("name");
        let projection = syntaxIdentifier("$as$" + leaf.text("name") + "$" + target.text("name"));
        let conversion = projectView(leaf, target, methodsOf(views[0]), projection, types, exact);
        output = output.appendChild("statements", conversion[0]);
        views = views.withoutChild("statements", 0);
    }
    return output;
}

// The borrowed receiver is only legal as the base of a member expression.
// Validate source methods before introducing any generated receiver arguments.
func checkReceiver(node: Syntax) -> Syntax {
    let name = node.text("name");
    if (name == "self" || name == "super") {
        if (node.parentKind != "Elite.MemberExpr" || node.parentField != "object") {
            return syntaxError("Expected member access on " + name);
        }
    }
    return node;
}

func expand(program: Syntax) -> Syntax {
    let types = quote {};
    let output = quote {};
    let todo = program;
    while (todo.childCount > 0) {
        let item = todo[0];
        if (item.kind == "Elite.OOClassDecl" || item.kind == "Elite.OOInterfaceDecl") {
            let name = item.child("name").text("name");
            if (types.symbolCount("Elite.OOClassDecl", name) > 0 ||
                types.symbolCount("Elite.OOInterfaceDecl", name) > 0) {
                return syntaxError("Duplicate OO type: " + name);
            }
            types = types.appendChild("statements", item);
        } else {
            output = output.appendChild("statements", item);
        }
        todo = todo.withoutChild("statements", 0);
    }
    if (types.childCount == 0) { return program; }
    let layouts = layoutAll(types);
    todo = layouts;
    while (todo.childCount > 0) {
        let generated = emitType(todo[0], types, layouts);
        while (generated.childCount > 0) {
            output = output.appendChild("statements", generated[0]);
            generated = generated.withoutChild("statements", 0);
        }
        todo = todo.withoutChild("statements", 0);
    }
    return output;
}

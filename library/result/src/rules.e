// Evaluate the operand once, return through the enclosing error constructor,
// and retain the user's declaration (including any explicit type) on success.
func propagate(operand: Syntax, local: Syntax, result: Syntax, temp: Syntax) -> Syntax {
    if (result.kind != "Elite.NamedType") {
        return syntaxError("? requires a named Result return type");
    }
    let pattern = quote {
        let Temp = Input;
        if (Failed(Temp)) { return Error(ErrorValue(Temp)); }
        let output = Value(Temp);
    };
    pattern = pattern.instantiate("Temp", temp, "Failed", syntaxIdentifier("$failed"),
        "Error", syntaxIdentifier("err" + result.text("name")),
        "ErrorValue", syntaxIdentifier("$resultError"), "Value", syntaxIdentifier("$resultValue"));
    let init = pattern[0].withChild("initializer", operand);
    let binding = local.withChild("initializer", pattern[2].child("initializer"));
    pattern = pattern.withChild("statements", init, 0);
    return pattern.withChild("statements", binding, 2);
}

// Blocks are visited inside out. Each function supplies its own return type.
func expandBlock(block: Syntax, result: Syntax) -> Syntax {
    let todo = block;
    let output = quote {};
    while (todo.childCount > 0) {
        let stmt = todo[0];
        let parts = quote {};
        if (stmt.kind == "Elite.VarDecl") {
            if (stmt.fieldSize("initializer") > 0) {
                let init = stmt.child("initializer");
                if (init.kind == "Elite.PostfixExpr") {
                    if (init.text("op") == "?") {
                        parts = propagate(init.child("operand"), stmt, result, syntaxFresh("try"));
                    }
                }
            }
        }
        if (parts.childCount == 0) {
            output = output.appendChild("statements", stmt);
        } else {
            while (parts.childCount > 0) {
                output = output.appendChild("statements", parts[0]);
                parts = parts.withoutChild("statements", 0);
            }
        }
        todo = todo.withoutChild("statements", 0);
    }
    return output;
}

func expandFunction(fn: Syntax) -> Syntax {
    if (fn.fieldSize("body") == 0) { return fn; }
    let body = fn.child("body");
    return fn.withChild("body", body.rewrite("Elite.Block", expandBlock, fn.child("result")));
}

func checkPostfix(node: Syntax) -> Syntax {
    if (node.text("op") == "?") {
        return syntaxError("? requires a let initializer inside a block");
    }
    return node;
}

func expand(program: Syntax) -> Syntax {
    let result = program.rewrite("Elite.FunctionDecl", expandFunction);
    return result.rewrite("Elite.PostfixExpr", checkPostfix);
}

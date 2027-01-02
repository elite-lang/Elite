// Only admit workers whose entire body is arithmetic on the scalar parameter.
// Check the source before introducing any worker records.
func arithmetic(expr: Syntax, param: String) -> Bool {
    if (expr.kind == "Elite.IntLiteral") { return true; }
    if (expr.kind == "Elite.Identifier") { return expr.text("name") == param; }
    if (expr.kind != "Elite.BinaryExpr") { return false; }
    let op = expr.text("op");
    if (op != "+" && op != "-" && op != "*") { return false; }
    return arithmetic(expr.child("left"), param) && arithmetic(expr.child("right"), param);
}

func jobInit(call: Syntax, program: Syntax, job: Syntax) -> Syntax {
    if (call.kind != "Elite.CallExpr") { return syntaxError("Expected a worker call"); }
    let entry = call.child("callee");
    if (entry.kind != "Elite.Identifier" || call.fieldSize("arguments") != 1) {
        return syntaxError("Expected a named worker with one Int argument");
    }
    let key = entry.text("name");
    if (program.symbolCount("Elite.FunctionDecl", key) != 1) {
        return syntaxError("Expected a unique local worker: " + key);
    }
    let fn = program.symbol("Elite.FunctionDecl", key);
    if (fn.fieldSize("parameters") != 1 || fn.fieldSize("body") == 0) {
        return syntaxError("Expected a local unary worker");
    }
    let input = fn.child("parameters").child("type");
    let result = fn.child("result");
    if (input.kind != "Elite.NamedType" || result.kind != "Elite.NamedType") {
        return syntaxError("Expected Int -> Int worker");
    }
    if (input.text("name") != "Int" || result.text("name") != "Int") {
        return syntaxError("Expected Int -> Int worker");
    }
    let body = fn.child("body");
    let param = fn.child("parameters").child("name").text("name");
    if (body.childCount != 1) { return syntaxError("Expected one worker return"); }
    if (body[0].kind != "Elite.ReturnStmt") { return syntaxError("Expected worker return"); }
    if (body[0].fieldSize("value") == 0) { return syntaxError("Expected worker result"); }
    if (!arithmetic(body[0].child("value"), param)) {
        return syntaxError("Worker must return arithmetic on its parameter: " + key);
    }
    let init = quote { let Job = ThreadJob(Entry, Input, 0, null); };
    let decl = init.instantiate("Job", job, "Entry", entry)[0];
    let ctor = decl.child("initializer").withChild("arguments", call.child("arguments"), 1);
    return decl.withChild("initializer", ctor);
}

func expandGroup(group: Syntax, program: Syntax) -> Syntax {
    let starts = quote {};
    let waits = quote {};
    let todo = group;
    while (todo.childCount > 0) {
        let stmt = todo[0];
        if (stmt.kind != "Elite.VarDecl") { return syntaxError("parallel requires let"); }
        if (stmt.fieldSize("initializer") == 0) {
            return syntaxError("parallel requires initialized let bindings");
        }
        let job = syntaxFresh("job");
        let call = stmt.child("initializer");
        starts = starts.appendChild("statements", jobInit(call, program, job));
        // Keep the final branch on the caller. Publish all bindings only
        // after the last input has been evaluated.
        if (todo.childCount == 1) {
            let local = quote { runThreadJob(&Job); };
            starts = starts.appendChild("statements", local.instantiate("Job", job)[0]);
        } else {
            let launch = quote {
                if (!startThreadJob(&Job)) { runThreadJob(&Job); }
                defer waitThreadJob(&Job);
            };
            launch = launch.instantiate("Job", job);
            starts = starts.appendChild("statements", launch[0]);
            starts = starts.appendChild("statements", launch[1]);
        }
        let finish = quote { finishThreadJob(&Job) };
        waits = waits.appendChild("statements", stmt.withChild("initializer", finish.instantiate("Job", job)));
        todo = todo.withoutChild("statements", 0);
    }
    while (waits.childCount > 0) {
        starts = starts.appendChild("statements", waits[0]);
        waits = waits.withoutChild("statements", 0);
    }
    return starts;
}

func hasOp(node: Syntax, kind: String, op: String) -> Bool {
    if (node.kind != kind) { return false; }
    return node.text("op") == op;
}

func expandBlock(block: Syntax, program: Syntax) -> Syntax {
    let todo = block;
    let out = quote {};
    let active = quote {};
    while (todo.childCount > 0) {
        let stmt = todo[0];
        todo = todo.withoutChild("statements", 0);
        if (stmt.kind == "Elite.ExprStmt") {
            let expr = stmt.child("expression");
            if (hasOp(expr, "Elite.UnaryExpr", "parallel")) {
                let group = expandGroup(expr.child("operand").child("body"), program);
                while (group.childCount > 0) {
                    out = out.appendChild("statements", group[0]);
                    group = group.withoutChild("statements", 0);
                }
                continue;
            }
        }
        let field = "";
        if (stmt.kind == "Elite.VarDecl") { field = "initializer"; }
        if (stmt.kind == "Elite.ReturnStmt") { field = "value"; }
        if (field == "") { out = out.appendChild("statements", stmt); continue; }
        if (stmt.fieldSize(field) > 0) {
            let init = stmt.child(field);
            if (hasOp(init, "Elite.BinaryExpr", "thread")) {
                if (stmt.fieldSize("type") > 0) { return syntaxError("thread requires an inferred binding"); }
                let failure = init.child("right").child("body");
                if (failure.childCount != 1) { return syntaxError("thread else must return"); }
                if (failure[0].kind != "Elite.ReturnStmt") {
                    return syntaxError("thread else must return");
                }
                let name = stmt.child("name").text("name");
                let job = syntaxIdentifier("$worker$" + name);
                active = active.appendChild("statements", stmt);
                out = out.appendChild("statements", jobInit(init.child("left"), program, job));
                let launch = quote {
                    if (!startThreadJob(&Job)) {}
                    defer waitThreadJob(&Job);
                };
                launch = launch.instantiate("Job", job);
                out = out.appendChild("statements", launch[0].withChild("thenBranch", failure));
                out = out.appendChild("statements", launch[1]);
                continue;
            }
            if (hasOp(init, "Elite.UnaryExpr", "join")) {
                let name = init.child("operand").text("name");
                let i = 0;
                while (i < active.childCount) {
                    if (active[i].child("name").text("name") == name) { break; }
                    i += 1;
                }
                if (i == active.childCount) { return syntaxError("No active worker in this block: " + name); }
                active = active.withoutChild("statements", i);
                let finish = quote { finishThreadJob(&Job) };
                stmt = stmt.withChild(field, finish.instantiate("Job", syntaxIdentifier("$worker$" + name)));
            }
        }
        out = out.appendChild("statements", stmt);
    }
    return out;
}

func checkJoin(expr: Syntax) -> Syntax {
    if (expr.text("op") == "join") {
        return syntaxError("join requires a complete let initializer or return value");
    }
    return expr;
}

func expand(program: Syntax) -> Syntax {
    let expanded = program.rewrite("Elite.Block", expandBlock, program);
    return expanded.rewrite("Elite.UnaryExpr", checkJoin);
}

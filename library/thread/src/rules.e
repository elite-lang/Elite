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

func namedType(node: Syntax) -> String {
    if (node.kind != "Elite.NamedType") { return ""; }
    return node.text("name");
}

func handleType(name: String) -> Bool {
    return name == "Mutex" || name == "AtomicInt" || name == "Channel" || name == "Cond";
}

func syncCall(name: String) -> Bool {
    return name == "lock" || name == "tryLock" || name == "get" || name == "set" ||
        name == "load" || name == "store" || name == "fetchAdd" ||
        name == "wait" || name == "notify" || name == "notifyAll" ||
        name == "send" || name == "recv" || name == "close" || name == "sleep";
}

func knownName(names: Syntax, name: String) -> Bool {
    let i = 0;
    while (i < names.childCount) {
        if (names[i].child("value").text("name") == name) { return true; }
        i = i + 1;
    }
    return false;
}

func addName(names: Syntax, name: String) -> Syntax {
    let stmt = quote { return Name; };
    return names.appendChild("statements", stmt.instantiate("Name", syntaxIdentifier(name))[0]);
}

func allowedExpr(expr: Syntax, names: Syntax) -> Bool {
    if (expr.kind == "Elite.IntLiteral" || expr.kind == "Elite.BoolLiteral") { return true; }
    if (expr.kind == "Elite.Identifier") { return knownName(names, expr.text("name")); }
    if (expr.kind == "Elite.UnaryExpr") {
        let op = expr.text("op");
        if (op != "!" && op != "-" && op != "+") { return false; }
        return allowedExpr(expr.child("operand"), names);
    }
    if (expr.kind == "Elite.BinaryExpr") {
        let op = expr.text("op");
        if (op != "+" && op != "-" && op != "*" && op != "==" && op != "!=" &&
            op != "<" && op != ">" && op != "<=" && op != ">=" && op != "&&" && op != "||") {
            return false;
        }
        return allowedExpr(expr.child("left"), names) && allowedExpr(expr.child("right"), names);
    }
    if (expr.kind == "Elite.MemberExpr") {
        if (expr.child("member").text("name") != "ok" && expr.child("member").text("name") != "value") {
            return false;
        }
        return allowedExpr(expr.child("object"), names);
    }
    if (expr.kind != "Elite.CallExpr") { return false; }
    if (expr.child("callee").kind != "Elite.Identifier") { return false; }
    if (!syncCall(expr.child("callee").text("name"))) { return false; }
    let i = 0;
    while (i < expr.fieldSize("arguments")) {
        if (!allowedExpr(expr.child("arguments", i), names)) { return false; }
        i = i + 1;
    }
    return true;
}

func allowedStmt(stmt: Syntax, names: Syntax) -> Bool {
    if (stmt.kind == "Elite.Block") {
        let i = 0;
        let local = names;
        while (i < stmt.childCount) {
            if (stmt[i].kind == "Elite.VarDecl") {
                if (stmt[i].fieldSize("initializer") == 0) { return false; }
                if (!allowedExpr(stmt[i].child("initializer"), local)) { return false; }
                local = addName(local, stmt[i].child("name").text("name"));
            } else if (!allowedStmt(stmt[i], local)) {
                return false;
            }
            i = i + 1;
        }
        return true;
    }
    if (stmt.kind == "Elite.VarDecl") {
        if (stmt.fieldSize("initializer") == 0) { return false; }
        return allowedExpr(stmt.child("initializer"), names);
    }
    if (stmt.kind == "Elite.ReturnStmt") {
        if (stmt.fieldSize("value") == 0) { return false; }
        return allowedExpr(stmt.child("value"), names);
    }
    if (stmt.kind == "Elite.ExprStmt") { return allowedExpr(stmt.child("expression"), names); }
    if (stmt.kind == "Elite.IfStmt") {
        if (!allowedExpr(stmt.child("condition"), names)) { return false; }
        if (!allowedStmt(stmt.child("thenBranch"), names)) { return false; }
        if (stmt.fieldSize("elseBranch") > 0) {
            if (!allowedStmt(stmt.child("elseBranch"), names)) { return false; }
        }
        return true;
    }
    if (stmt.kind == "Elite.WhileStmt") {
        return allowedExpr(stmt.child("condition"), names) && allowedStmt(stmt.child("body"), names);
    }
    if (stmt.kind == "Elite.BreakStmt" || stmt.kind == "Elite.ContinueStmt") { return true; }
    return false;
}

func workerSignature(fn: Syntax) -> String {
    let n = fn.fieldSize("parameters");
    if (n > 3) { return ""; }
    let sig = "";
    let ints = 0;
    let i = 0;
    while (i < n) {
        let ty = namedType(fn.child("parameters", i).child("type"));
        if (ty == "Int") {
            if (i != n - 1) { return ""; }
            ints = ints + 1;
            sig = sig + "I";
        } else if (ty == "Mutex") {
            sig = sig + "M";
        } else if (ty == "AtomicInt") {
            sig = sig + "A";
        } else if (ty == "Channel") {
            sig = sig + "C";
        } else if (ty == "Cond") {
            sig = sig + "D";
        } else {
            return "";
        }
        i = i + 1;
    }
    if (ints > 1) { return ""; }
    if (sig == "I" || sig == "M" || sig == "A" || sig == "C" || sig == "MI" || sig == "AI" ||
        sig == "CI" || sig == "MA" || sig == "MAI" || sig == "MD" || sig == "MDI" ||
        sig == "MC" || sig == "MCI") {
        return sig;
    }
    return "";
}

func jobKind(sig: String) -> Syntax {
    if (sig == "M") { return quote { 1 }; }
    if (sig == "MI") { return quote { 2 }; }
    if (sig == "A") { return quote { 3 }; }
    if (sig == "AI") { return quote { 4 }; }
    if (sig == "C") { return quote { 5 }; }
    if (sig == "CI") { return quote { 6 }; }
    if (sig == "MA") { return quote { 7 }; }
    if (sig == "MAI") { return quote { 8 }; }
    if (sig == "MD") { return quote { 9 }; }
    if (sig == "MDI") { return quote { 10 }; }
    if (sig == "MC") { return quote { 11 }; }
    if (sig == "MCI") { return quote { 12 }; }
    return quote { 0 };
}

func jobTemplate() -> Syntax {
    return quote {
        let Job = ThreadJob(Kind, unusedInt, unusedMutex, unusedMutexInt, unusedAtomic,
            unusedAtomicInt, unusedChannel, unusedChannelInt, unusedMutexAtomic,
            unusedMutexAtomicInt, unusedMutexCond, unusedMutexCondInt, unusedMutexChannel,
            unusedMutexChannelInt, idleMutex(), idleAtomic(), idleChannel(), idleCond(), 0, 0, null);
    };
}

func jobInit(call: Syntax, program: Syntax, job: Syntax) -> Syntax {
    if (call.kind != "Elite.CallExpr") { return syntaxError("Expected a worker call"); }
    let entry = call.child("callee");
    if (entry.kind != "Elite.Identifier") {
        return syntaxError("Expected a named worker");
    }
    let key = entry.text("name");
    if (program.symbolCount("Elite.FunctionDecl", key) != 1) {
        return syntaxError("Expected a unique local worker: " + key);
    }
    let fn = program.symbol("Elite.FunctionDecl", key);
    if (fn.fieldSize("body") == 0) { return syntaxError("Expected a local worker"); }
    let result = fn.child("result");
    if (namedType(result) != "Int") { return syntaxError("Expected Int worker result"); }
    let sig = workerSignature(fn);
    if (sig == "") { return syntaxError("Expected a worker with shared handles and at most one Int"); }
    if (call.fieldSize("arguments") != fn.fieldSize("parameters")) {
        return syntaxError("Worker argument count does not match: " + key);
    }
    let body = fn.child("body");
    if (sig == "I") {
        if (body.childCount != 1) { return syntaxError("Expected one worker return"); }
        if (body[0].kind != "Elite.ReturnStmt") { return syntaxError("Expected worker return"); }
        if (body[0].fieldSize("value") == 0) { return syntaxError("Expected worker result"); }
        let param = fn.child("parameters", 0).child("name").text("name");
        if (!arithmetic(body[0].child("value"), param)) {
            return syntaxError("Worker must return arithmetic on its parameter: " + key);
        }
    } else {
        let names = quote {};
        let i = 0;
        while (i < fn.fieldSize("parameters")) {
            names = addName(names, fn.child("parameters", i).child("name").text("name"));
            i = i + 1;
        }
        if (!allowedStmt(body, names)) {
            return syntaxError("Worker may only use arithmetic and declared sync operations: " + key);
        }
    }
    let init = jobTemplate();
    let decl = init.instantiate("Job", job)[0];
    let ctor = decl.child("initializer").withChild("arguments", jobKind(sig), 0);
    if (sig == "I") {
        ctor = ctor.withChild("arguments", entry, 1).withChild("arguments", call.child("arguments", 0), 18);
    } else if (sig == "M") {
        ctor = ctor.withChild("arguments", entry, 2).withChild("arguments", call.child("arguments", 0), 14);
    } else if (sig == "MI") {
        ctor = ctor.withChild("arguments", entry, 3).withChild("arguments", call.child("arguments", 0), 14);
        ctor = ctor.withChild("arguments", call.child("arguments", 1), 18);
    } else if (sig == "A") {
        ctor = ctor.withChild("arguments", entry, 4).withChild("arguments", call.child("arguments", 0), 15);
    } else if (sig == "AI") {
        ctor = ctor.withChild("arguments", entry, 5).withChild("arguments", call.child("arguments", 0), 15);
        ctor = ctor.withChild("arguments", call.child("arguments", 1), 18);
    } else if (sig == "C") {
        ctor = ctor.withChild("arguments", entry, 6).withChild("arguments", call.child("arguments", 0), 16);
    } else if (sig == "CI") {
        ctor = ctor.withChild("arguments", entry, 7).withChild("arguments", call.child("arguments", 0), 16);
        ctor = ctor.withChild("arguments", call.child("arguments", 1), 18);
    } else if (sig == "MA") {
        ctor = ctor.withChild("arguments", entry, 8).withChild("arguments", call.child("arguments", 0), 14);
        ctor = ctor.withChild("arguments", call.child("arguments", 1), 15);
    } else if (sig == "MAI") {
        ctor = ctor.withChild("arguments", entry, 9).withChild("arguments", call.child("arguments", 0), 14);
        ctor = ctor.withChild("arguments", call.child("arguments", 1), 15);
        ctor = ctor.withChild("arguments", call.child("arguments", 2), 18);
    } else if (sig == "MD") {
        ctor = ctor.withChild("arguments", entry, 10).withChild("arguments", call.child("arguments", 0), 14);
        ctor = ctor.withChild("arguments", call.child("arguments", 1), 17);
    } else if (sig == "MDI") {
        ctor = ctor.withChild("arguments", entry, 11).withChild("arguments", call.child("arguments", 0), 14);
        ctor = ctor.withChild("arguments", call.child("arguments", 1), 17);
        ctor = ctor.withChild("arguments", call.child("arguments", 2), 18);
    } else if (sig == "MC") {
        ctor = ctor.withChild("arguments", entry, 12).withChild("arguments", call.child("arguments", 0), 14);
        ctor = ctor.withChild("arguments", call.child("arguments", 1), 16);
    } else if (sig == "MCI") {
        ctor = ctor.withChild("arguments", entry, 13).withChild("arguments", call.child("arguments", 0), 14);
        ctor = ctor.withChild("arguments", call.child("arguments", 1), 16);
        ctor = ctor.withChild("arguments", call.child("arguments", 2), 18);
    }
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
        if (call.kind != "Elite.CallExpr" || call.child("callee").kind != "Elite.Identifier") {
            return syntaxError("Expected a worker call");
        }
        let key = call.child("callee").text("name");
        if (program.symbolCount("Elite.FunctionDecl", key) != 1) {
            return syntaxError("Expected a unique local worker: " + key);
        }
        if (workerSignature(program.symbol("Elite.FunctionDecl", key)) != "I") {
            return syntaxError("parallel requires Int workers");
        }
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
                    i = i + 1;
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

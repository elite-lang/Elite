// Logical views of bound code. Keep the node for identity and lazy traversal.
struct IRNodeInfo {
    let node: IRNode;
    let kind: String;
    let line: Int;
    let column: Int;
    let childCount: Int;
}

struct IRFunctionInfo {
    let node: IRNode;
    let name: String;
    let parameterCount: Int;
    let result: Type;
    let hasBody: Bool;
}

struct IRParameterInfo {
    let name: String;
    let valueType: Type;
}

// Unbound calls have an empty target. Generic calls keep the declared
// signature and expose the instantiated result separately.
struct IRCallInfo {
    let node: IRNode;
    let target: String;
    let signature: Type;
    let result: Type;
    let argumentCount: Int;
}

func describeIR(n: IRNode) -> IRNodeInfo {
    return IRNodeInfo(n, n.kind, n.line, n.column, n.childCount);
}

func irFunction(n: IRNode) -> IRFunctionInfo {
    if (n.kind != "FunctionDecl") {
        return syntaxError("irFunction expects a function declaration");
    }
    return IRFunctionInfo(n, n.name, n.parameterCount, n.resultType, n.hasBody);
}

func irParameter(fn: IRFunctionInfo, index: Int) -> IRParameterInfo {
    return IRParameterInfo(fn.node.parameterName(index), fn.node.parameterType(index));
}

func irBody(fn: IRFunctionInfo) -> IRNode {
    if (!fn.hasBody) { return syntaxError("Expected an IR function body"); }
    return fn.node.body;
}

func irReturnValue(stmt: IRNode) -> IRNode {
    if (stmt.kind != "ReturnStmt" || !stmt.hasResult) {
        return syntaxError("Expected an IR return with a value");
    }
    return stmt.result;
}

func irCall(n: IRNode) -> IRCallInfo {
    if (!n.isCall) { return syntaxError("irCall expects a call"); }
    if (!n.hasBinding) {
        return IRCallInfo(n, "", n.signature, n.type, n.argumentCount);
    }
    return IRCallInfo(n, n.name, n.signature, n.type, n.argumentCount);
}

// Arguments include the receiver, but exclude the callee and type descriptor.
func irArgument(call: IRCallInfo, index: Int) -> IRNode {
    return call.node.argument(index);
}

func replaceIR(fn: IRFunctionInfo, old: IRNode, next: IRNode) -> IRFunctionInfo {
    return irFunction(fn.node.replacing(old, next));
}

// Blocks keep ordinary statements separate from fallthrough cleanups.
// Jump and return nodes expose their exit actions through the same cleanup API.
func irStatement(block: IRNode, index: Int) -> IRNode {
    return block.statement(index);
}

func irCleanup(n: IRNode, index: Int) -> IRNode {
    return n.cleanup(index);
}

struct IRIfInfo {
    let node: IRNode;
    let condition: IRNode;
    let thenBranch: IRNode;
    let hasElseBranch: Bool;
}

func irIf(n: IRNode) -> IRIfInfo {
    if (n.kind != "IfStmt") { return syntaxError("irIf expects an if statement"); }
    return IRIfInfo(n, n.condition, n.thenBranch, n.hasElseBranch);
}

func irElse(branch: IRIfInfo) -> IRNode {
    if (!branch.hasElseBranch) { return syntaxError("IR if has no else branch"); }
    return branch.node.elseBranch;
}

// ForStmt also exposes init and step. An unconditional loop has no test.
struct IRLoopInfo {
    let node: IRNode;
    let body: IRNode;
    let test: String;
    let hasCondition: Bool;
}

func irLoop(n: IRNode) -> IRLoopInfo {
    if (n.kind == "LoopStmt") { return IRLoopInfo(n, n.body, "", false); }
    if (n.kind != "WhileStmt" && n.kind != "ForStmt") {
        return syntaxError("irLoop expects a loop");
    }
    return IRLoopInfo(n, n.body, n.test, true);
}

func irLoopCondition(loop: IRLoopInfo) -> IRNode {
    if (!loop.hasCondition) { return syntaxError("Unconditional IR loop"); }
    return loop.node.condition;
}

// Switch statements and match statements/expressions share the same arm API.
struct IRCaseInfo {
    let node: IRNode;
    let index: Int;
    let isDefault: Bool;
    let body: IRNode;
}

func irCase(n: IRNode, index: Int) -> IRCaseInfo {
    return IRCaseInfo(n, index, n.isDefaultCase(index), n.caseBody(index));
}

func irPattern(arm: IRCaseInfo) -> IRNode {
    return arm.node.casePattern(arm.index);
}

struct IRExpressionInfo {
    let node: IRNode;
    let valueType: Type;
    let isPlace: Bool;
    let writable: Bool;
    let isConstant: Bool;
}

func irExpression(n: IRNode) -> IRExpressionInfo {
    if (!n.isExpression) { return syntaxError("Expected an IR expression"); }
    return IRExpressionInfo(n, n.type, n.isPlace, n.writable, n.isConstant);
}

struct IRUnaryInfo {
    let node: IRNode;
    let operation: String;
    let operand: IRNode;
}

func irUnary(n: IRNode) -> IRUnaryInfo {
    return IRUnaryInfo(n, n.operation, n.operand);
}

struct IRBinaryInfo {
    let node: IRNode;
    let operation: String;
    let left: IRNode;
    let right: IRNode;
}

func irBinary(n: IRNode) -> IRBinaryInfo {
    return IRBinaryInfo(n, n.operation, n.left, n.right);
}

@comptime func isIRScalar(T: Type) -> Bool {
    return isInteger(T) || isFloat(T) || sameType(T, Bool) || sameType(T, String);
}

@comptime func isIRValueType(T: Type) -> Bool {
    return isIRScalar(T) || isArray(T) || isStruct(T);
}

func foldIRValue(n: IRNode) -> IRNode {
    if (!n.hasType) { return syntaxError("Expected a typed IR expression"); }
    return evalIRValue(n, n.newFrame);
}

// Resolve subscripts once, before evaluating an assignment's right side.
func resolveIRPlace(p: IRNode, env: IRFrame) -> IRNode {
    if (p.kind == "MaterializeExpr") {
        let value = evalIRValue(p.storedValue, env);
        return p.materialized(value);
    }
    if (p.kind == "FieldRefExpr") {
        return p.fieldOf(resolveIRPlace(p.object, env));
    }
    if (p.kind == "IndexExpr") {
        let base = resolveIRPlace(p.object, env);
        let count = p.indexCount;
        if (count != 1 && count != p.arrayRank) {
            return syntaxError("Compile-time array index rank mismatch");
        }
        // A single subscript addresses flat storage. Check each coordinate
        // before evaluating the next, even if the final offset would fit.
        let flat = UInt64(0);
        for (let i = 0; i < count; i++) {
            let extent = p.arrayLength;
            if (count != 1) { extent = p.arrayExtent(i); }
            let index = evalIRScalar(p.index(i), env);
            let coord = UInt64(index.value);
            if (coord >= extent) {
                return syntaxError("Compile-time evaluation: array index out of bounds");
            }
            flat = flat * extent + coord;
        }
        if (flat > UInt64(2147483647)) { return syntaxError("IR index exceeds Int32"); }
        return p.flatIndexOf(base, irConstant(Int(flat)));
    }
    return p;
}

// Each activation owns alternating symbol witnesses and values. Compare
// bindings, not spelling or node identity: every use is a distinct IR node.
@comptime func findIRSlot(env: IRFrame, key: IRNode) -> Int {
    let count = env.nodeCountIR();
    let i = 0;
    while (i < count) {
        let witness = env.nodeAtIR(i);
        if (witness.sameBinding(key)) { return i + 1; }
        i = i + 2;
    }
    return -1;
}

// Parameters and declarations create slots. Replaying a declaration replaces
// its old value in place; the declaration itself marks an uninitialized slot.
func bindIRSlot(env: IRFrame, key: IRNode, value: IRNode) -> IRNode {
    if (key.kind != "VariableDeclStmt" && key.kind != "ParameterRefExpr") {
        return syntaxError("Expected an IR declaration or parameter");
    }
    if (value.kind == "VariableDeclStmt") {
        if (key.kind != "VariableDeclStmt" || key.childCount != 0 || !key.sameBinding(value)) {
            return syntaxError("Invalid uninitialized IR declaration");
        }
        // The host still tracks sparse subobjects of incomplete aggregates.
        if (isArray(key.type) || isStruct(key.type)) {
            let reset = env.resetPartsIR(key);
        }
    } else if (!value.isConstant && value.kind != "ArrayExpr" && value.kind != "ConstructExpr") {
        return syntaxError("Expected a scalar or aggregate IR value");
    } else if (!sameType(key.type, value.type)) {
        return syntaxError("Expected a value matching the IR variable type");
    }
    let slot = findIRSlot(env, key);
    if (slot < 0) {
        let end = env.nodeCountIR();
        let added = env.putNodeIR(end, key);
        return env.putNodeIR(end + 1, value);
    }
    return env.putNodeIR(slot, value);
}

// A place returned here denotes a hole, never a value. Only the requested
// subobject has to be initialized when traversing a partial root.
func peekIRPlace(p: IRNode, env: IRFrame) -> IRNode {
    if (p.kind == "MaterializeExpr") { return p.storedValue; }
    if (p.kind == "LocalRefExpr" || p.kind == "ParameterRefExpr") {
        let slot = findIRSlot(env, p);
        if (slot < 0) { return syntaxError("Unbound IR variable: " + p.name); }
        let value = env.nodeAtIR(slot);
        if (value.kind == "VariableDeclStmt") { return p; }
        return value;
    }
    if (p.kind == "FieldRefExpr" || p.kind == "IndexExpr") {
        let parent = peekIRPlace(p.object, env);
        if (parent.isPlace) { return env.peekIR(p); }
        if (p.kind == "FieldRefExpr") { return parent.element(p.fieldIndex); }
        return parent.element(p.index(0).value);
    }
    return syntaxError("Unsupported IR place: " + p.kind);
}

func loadIRPlace(p: IRNode, env: IRFrame) -> IRNode {
    let value = peekIRPlace(p, env);
    if (value.isPlace) { return syntaxError("Uninitialized IR read"); }
    return value;
}

// Rebuild only the ancestors of the updated element, using the current root.
func storeIRPlace(p: IRNode, value: IRNode, env: IRFrame) -> IRNode {
    if (!p.writable) { return syntaxError("Cannot write a read-only IR place"); }
    if (p.kind == "FieldRefExpr" || p.kind == "IndexExpr") {
        let parent = peekIRPlace(p.object, env);
        if (parent.isPlace) {
            let updated = env.initPartIR(p, value);
            if (!updated.isPlace) {
                let stored = storeIRPlace(p.object, updated, env);
            }
            return value;
        }
        let index = 0;
        if (p.kind == "FieldRefExpr") { index = p.fieldIndex; }
        else { index = p.index(0).value; }
        let copy = parent.withElement(index, value);
        let stored = storeIRPlace(p.object, copy, env);
        return value;
    }
    if (p.kind != "LocalRefExpr") { return syntaxError("Invalid IR local assignment"); }
    let slot = findIRSlot(env, p);
    if (slot < 0) { return syntaxError("Unbound IR variable: " + p.name); }
    if (!sameType(p.type, value.type)) { return syntaxError("Expected a value matching the IR variable type"); }
    return env.putNodeIR(slot, value);
}

// Compound assignments lower to a temporary address shared by the load and store.
func evalIRCompound(n: IRNode, env: IRFrame) -> IRNode {
    let init = n.initializer;
    let assign = n.body;
    if (init.kind != "AddressOfExpr" || assign.kind != "AssignExpr") {
        return syntaxError("Unsupported IR let expression");
    }
    let binary = assign.storedValue;
    if (binary.kind != "BinaryExpr" || assign.target.kind != "DereferenceExpr") {
        return syntaxError("Expected an IR compound assignment");
    }
    if (binary.left.kind != "LoadExpr" || assign.target.pointer.kind != "LoadExpr") {
        return syntaxError("Expected a compound assignment load");
    }
    if (!assign.target.pointer.place.sameBinding(n) || binary.left.place.kind != "DereferenceExpr") {
        return syntaxError("Invalid compound assignment target");
    }
    if (!binary.left.place.pointer.place.sameBinding(n)) {
        return syntaxError("Invalid compound assignment source");
    }
    let target = resolveIRPlace(init.place, env);
    let left = loadIRPlace(target, env);
    let right = evalIRValue(binary.right, env);
    let result = evalIRBinary(binary, left, right);
    return storeIRPlace(target, result, env);
}

func foldIRScalar(n: IRNode) -> IRNode {
    if (!n.hasType) { return syntaxError("Expected a typed IR expression"); }
    return evalIRScalar(n, n.newFrame);
}

func foldIRInt(n: IRNode) -> IRNode {
    return evalIRInt(n, n.newFrame);
}

func evalIRInt(n: IRNode, env: IRFrame) -> IRNode {
    if (!n.hasType || !sameType(n.type, Int)) {
        return syntaxError("foldIRInt expects an Int expression");
    }
    return evalIRScalar(n, env);
}

func evalIRScalar(n: IRNode, env: IRFrame) -> IRNode {
    if (!isIRScalar(n.type)) { return syntaxError("Expected a scalar IR expression"); }
    return evalIRValue(n, env);
}

// Evaluate the subject once. Patternless arms have no casePattern property.
func selectIRArm(n: IRNode, env: IRFrame) -> IRNode {
    let subject = evalIRScalar(n.subject, env);
    for (let i = 0; i < n.caseCount; i++) {
        let arm = irCase(n, i);
        if (arm.isDefault) { return arm.body; }
        let pattern = evalIRScalar(irPattern(arm), env);
        if (pattern.value == subject.value) { return arm.body; }
    }
    return syntaxError("No matching IR arm");
}

func evalIRValue(n: IRNode, env: IRFrame) -> IRNode {
    let T = n.type;
    if (!isIRValueType(T)) { return syntaxError("Unsupported IR type: " + typeName(T)); }
    if (n.kind == "MatchExpr") {
        let selected = selectIRArm(n, env);
        return evalIRValue(selected, env);
    }
    if (n.kind == "ConditionalExpr") {
        let condition = evalIRCondition(n.condition, env);
        if (condition.value) { return evalIRValue(n.thenValue, env); }
        return evalIRValue(n.elseValue, env);
    }
    if (n.kind == "BlockExpr") {
        let flow = execIRBlock(n.body, env);
        if (flow.action != "next") { return syntaxError("IR block terminated before its result"); }
        let value = evalIRValue(n.result, env);
        return finishIRExit(n.body, env, value);
    }
    if (n.kind == "ArrayExpr" || n.kind == "ConstructExpr") {
        let parts = n.newFrame;
        for (let i = 0; i < n.elementCount; i++) {
            let value = evalIRValue(n.element(i), env);
            let added = parts.appendIR(value);
        }
        return n.withElements(parts);
    }
    if (n.kind == "LetExpr") { return evalIRCompound(n, env); }
    if (n.isConstant) { return n; }
    if (n.kind == "ConversionExpr") {
        if (n.operation != "Numeric") { return syntaxError("Expected a numeric conversion"); }
        let source = evalIRScalar(n.operand, env);
        return irConstant(T(source.value));
    }
    if (n.kind == "SliceExpr") {
        if (!sameType(T, String)) { return syntaxError("Expected a String slice"); }
        let text = evalIRScalar(n.object, env).value;
        // Keep explicit bounds at their original widths, in source order.
        if (n.hasLower) {
            let first = evalIRScalar(n.lower, env).value;
            if (!n.hasUpper) { return irConstant(text[first:]); }
            let last = evalIRScalar(n.upper, env).value;
            return irConstant(text[first:last]);
        }
        if (!n.hasUpper) { return irConstant(text); }
        let last = evalIRScalar(n.upper, env).value;
        return irConstant(text[:last]);
    }
    if (n.kind == "AssignExpr") { return execIRExpression(n, env); }
    if (n.kind == "PostfixExpr") {
        let target = resolveIRPlace(n.target, env);
        let old = loadIRPlace(target, env);
        if (isInteger(T)) {
            let op = "Add";
            if (n.operation == "Subtract") { op = "Subtract"; }
            let next = evalIRInteger(op, old, irConstant(T(1)));
            let stored = storeIRPlace(target, next, env);
        } else if (n.operation == "Add") {
            let stored = storeIRPlace(target, irConstant(old.value + T(1)), env);
        } else {
            let stored = storeIRPlace(target, irConstant(old.value - T(1)), env);
        }
        return old;
    }
    if (n.kind == "LoadExpr") {
        let place = n.place;
        if (place.kind == "IndexExpr") {
            if (sameType(place.object.type, String)) {
                let object = resolveIRPlace(place.object, env);
                let text = loadIRPlace(object, env).value;
                let index = evalIRScalar(place.index(0), env).value;
                return irConstant(text[index]);
            }
        }
        let target = resolveIRPlace(place, env);
        return loadIRPlace(target, env);
    }
    if (n.kind == "DirectCallExpr") {
        return invokeIRValue(irFunction(n.callee), irCall(n), env);
    }
    if (sameType(n.type, Bool)) { return evalIRPredicate(n, env); }
    if (n.kind == "UnaryExpr") {
        let operand = evalIRValue(n.operand, env);
        if (n.operation == "Length") {
            if (operand.kind == "ArrayExpr") { return irConstant(operand.elementCount); }
            return irConstant(len(operand.value));
        }
        let v = operand.value;
        if (isInteger(T)) {
            if (n.operation == "Negate") { return irConstant(T(UInt64(0) - UInt64(v))); }
            if (n.operation == "Complement") { return irConstant(T(~UInt64(v))); }
        }
        if (n.operation == "Negate") { return irConstant(-v); }
    }
    if (n.kind != "BinaryExpr") {
        return syntaxError("Unsupported scalar IR node: " + n.kind);
    }
    let left = evalIRScalar(n.left, env);
    let right = evalIRScalar(n.right, env);
    return evalIRBinary(n, left, right);
}

// Divide unsigned magnitudes with shifts and subtraction. Negating after
// widening keeps the magnitude of the most negative signed value representable.
func divideIRInt(left: IRNode, right: IRNode, remainder: Bool) -> IRNode {
    let T = left.type;
    let a = left.value;
    let b = right.value;
    if (b == T(0)) { return syntaxError("division by zero"); }
    let negativeA = a < T(0);
    let negativeB = b < T(0);
    let rest = UInt64(a);
    let divisor = UInt64(b);
    if (negativeA) { rest = UInt64(0) - rest; }
    if (negativeB) { divisor = UInt64(0) - divisor; }
    if (negativeA && negativeB && divisor == UInt64(1)) {
        let limit = UInt64(1) << UInt64(bitWidth(T) - 1);
        if (rest == limit) { return syntaxError("signed division overflow"); }
    }

    let quotient = UInt64(0);
    if (divisor == UInt64(1)) {
        quotient = rest;
        rest = UInt64(0);
    } else if (rest >= divisor) {
        let bit = UInt64(1);
        // Test before doubling so even UInt64.max cannot wrap the divisor.
        while (divisor <= (rest >> UInt64(1))) {
            divisor = divisor << UInt64(1);
            bit = bit << UInt64(1);
        }
        while (bit != UInt64(0)) {
            if (rest >= divisor) {
                rest = rest - divisor;
                quotient = quotient | bit;
            }
            divisor = divisor >> UInt64(1);
            bit = bit >> UInt64(1);
        }
    }
    if (remainder) {
        if (negativeA) { rest = UInt64(0) - rest; }
        return irConstant(T(rest));
    }
    if (negativeA != negativeB) { quotient = UInt64(0) - quotient; }
    return irConstant(T(quotient));
}

// Integer arithmetic is modulo 2^width. Work on unsigned words and keep
// the low bits at the result boundary, including after repeated squaring.
func evalIRInteger(op: String, left: IRNode, right: IRNode) -> IRNode {
    let T = left.type;
    if (op == "Divide" || op == "Remainder") { return divideIRInt(left, right, op == "Remainder"); }
    let a = UInt64(left.value);
    let b = UInt64(right.value);
    if (op == "Add") { return irConstant(T(a + b)); }
    if (op == "Subtract") { return irConstant(T(a - b)); }
    if (op == "Multiply") { return irConstant(T(a * b)); }
    if (op == "BitAnd") { return irConstant(T(a & b)); }
    if (op == "BitOr") { return irConstant(T(a | b)); }
    if (op == "BitXor") { return irConstant(T(a ^ b)); }
    if (op == "ShiftLeft" || op == "ShiftRight") {
        // Negative counts also exceed the width after conversion to UInt64.
        if (b >= UInt64(bitWidth(T))) { return syntaxError("invalid shift count"); }
        if (op == "ShiftLeft") { return irConstant(T(a << b)); }
        if (left.value < T(0)) { return irConstant(T(~((~a) >> b))); }
        return irConstant(T(a >> b));
    }
    if (op == "Power") {
        if (right.value < T(0)) { return syntaxError("negative integer exponent"); }
        let result = UInt64(1);
        while (b != UInt64(0)) {
            if ((b & UInt64(1)) != UInt64(0)) { result = result * a; }
            a = a * a;
            b = b >> UInt64(1);
        }
        return irConstant(T(result));
    }
    return syntaxError("Unsupported integer IR operator: " + op);
}

func evalIRBinary(n: IRNode, left: IRNode, right: IRNode) -> IRNode {
    let op = n.operation;
    if (isInteger(n.type)) { return evalIRInteger(op, left, right); }
    let a = left.value;
    let b = right.value;
    if (op == "Add") { return irConstant(a + b); }
    if (op == "Subtract") { return irConstant(a - b); }
    if (op == "Multiply") { return irConstant(a * b); }
    if (op == "Divide") { return irConstant(a / b); }
    return syntaxError("Unsupported scalar IR operator: " + op);
}

func foldIRCondition(n: IRNode) -> IRNode {
    return evalIRCondition(n, n.newFrame);
}

func evalIRCondition(n: IRNode, env: IRFrame) -> IRNode {
    if (!sameType(n.type, Bool)) { return syntaxError("Expected a Bool expression"); }
    return evalIRScalar(n, env);
}

func evalIRPredicate(n: IRNode, env: IRFrame) -> IRNode {
    if (n.kind == "LogicalExpr") {
        let lhs = evalIRCondition(n.left, env);
        if (lhs.value == (n.operation == "Or")) { return lhs; }
        return evalIRCondition(n.right, env);
    }
    if (n.kind == "UnaryExpr") {
        if (n.operation != "Not") { return syntaxError("Expected logical negation"); }
        let operand = evalIRCondition(n.operand, env);
        return irConstant(!operand.value);
    }
    if (n.kind != "CompareExpr") {
        return syntaxError("Unsupported Bool expression");
    }
    let left = evalIRScalar(n.left, env);
    let right = evalIRScalar(n.right, env);
    let a = left.value;
    let b = right.value;
    let op = n.operation;
    if (op == "Equal") { return irConstant(a == b); }
    if (op == "NotEqual") { return irConstant(a != b); }
    if (op == "Less") { return irConstant(a < b); }
    if (op == "LessEqual") { return irConstant(a <= b); }
    if (op == "Greater") { return irConstant(a > b); }
    if (op == "GreaterEqual") { return irConstant(a >= b); }
    return syntaxError("Unsupported IR comparison");
}

// The payload is a constant on return and the jump node on break/continue.
struct IRFlow {
    let action: String;
    let payload: IRNode;
}

// Statement assignments may have Void type. Discard the result after the write.
func execIRExpression(expr: IRNode, env: IRFrame) -> IRNode {
    if (expr.kind == "DirectCallExpr" && sameType(expr.type, Void)) {
        let flow = execIRCall(irFunction(expr.callee), irCall(expr), env);
        if (flow.action != "next" && flow.action != "return") {
            return syntaxError("Unexpected jump from a Void call");
        }
        return expr;
    }
    if (expr.kind == "AssignExpr") {
        let target = resolveIRPlace(expr.target, env);
        let value = evalIRValue(expr.storedValue, env);
        return storeIRPlace(target, value, env);
    }
    return evalIRValue(expr, env);
}

func execIRLoop(loop: IRNode, env: IRFrame) -> IRFlow {
    let counted = loop.kind == "ForStmt";
    if (counted) {
        let init = execIRStmt(loop.init, env);
        if (init.action != "next") { return init; }
    }
    let mode = loop.test;
    while (true) {
        if (mode == "While") {
            let before = evalIRCondition(loop.condition, env);
            if (!before.value) { break; }
        }
        let flow = execIRStmt(loop.body, env);
        if (flow.action == "return") { return flow; }
        if (flow.action != "next") {
            if (!flow.payload.sameBinding(loop)) { return flow; }
            if (flow.action == "break") { break; }
        }
        // A continue still runs the for step or the post-test.
        if (counted) { let step = execIRExpression(loop.step, env); }
        if (mode != "While") {
            let after = evalIRCondition(loop.condition, env);
            if (after.value == (mode == "DoUntil")) { break; }
        }
    }
    return IRFlow("next", loop);
}

// CleanupStmt marks registration. The IR already lists the actions for each
// exit in execution order, including the scopes crossed by a jump.
func finishIRExit(exitNode: IRNode, env: IRFrame, saved: IRNode) -> IRNode {
    for (let i = 0; i < exitNode.cleanupCount; i++) {
        let cleanup = irCleanup(exitNode, i);
        let flow = execIRStmt(cleanup.action, env);
        if (flow.action != "next") { return syntaxError("Unexpected control transfer in IR cleanup"); }
    }
    return saved;
}

func execIRCleanups(exit: IRNode, env: IRFrame) -> IRNode {
    return finishIRExit(exit, env, exit);
}

func execIRBlock(block: IRNode, env: IRFrame) -> IRFlow {
    for (let i = 0; i < block.statementCount; i++) {
        let flow = execIRStmt(irStatement(block, i), env);
        if (flow.action != "next") { return flow; }
    }
    return IRFlow("next", block);
}

func execIRStmt(stmt: IRNode, env: IRFrame) -> IRFlow {
    let kind = stmt.kind;
    if (kind == "CleanupStmt") { return IRFlow("next", stmt); }
    if (kind == "BlockStmt") {
        let flow = execIRBlock(stmt, env);
        if (flow.action != "next") { return flow; }
        return IRFlow("next", execIRCleanups(stmt, env));
    }
    if (kind == "ReturnStmt") {
        if (!stmt.hasResult) { return IRFlow("return", execIRCleanups(stmt, env)); }
        let result = evalIRValue(irReturnValue(stmt), env);
        return IRFlow("return", finishIRExit(stmt, env, result));
    }
    if (kind == "MatchStmt") {
        let selected = selectIRArm(stmt, env);
        return execIRStmt(selected, env);
    }
    if (kind == "VariableDeclStmt") {
        if (!isIRValueType(stmt.type)) {
            return syntaxError("Unsupported IR local type");
        }
        if (!stmt.hasInitializer) { return IRFlow("next", bindIRSlot(env, stmt, stmt)); }
        let value = evalIRValue(stmt.initializer, env);
        return IRFlow("next", bindIRSlot(env, stmt, value));
    }
    if (kind == "ExprStmt") { return IRFlow("next", execIRExpression(stmt.expression, env)); }
    if (kind == "IfStmt") {
        let condition = evalIRCondition(stmt.condition, env);
        if (condition.value) { return execIRStmt(stmt.thenBranch, env); }
        if (stmt.hasElseBranch) { return execIRStmt(stmt.elseBranch, env); }
        return IRFlow("next", stmt);
    }
    if (kind == "ForStmt" || kind == "WhileStmt") { return execIRLoop(stmt, env); }
    if (kind == "BreakStmt") { return IRFlow("break", execIRCleanups(stmt, env)); }
    if (kind == "ContinueStmt") { return IRFlow("continue", execIRCleanups(stmt, env)); }
    return syntaxError("Unsupported foldIRCallInt statement: " + kind);
}

func foldIRCallInt(fn: IRFunctionInfo, call: IRCallInfo) -> IRNode {
    if (!sameType(fn.result, Int)) { return syntaxError("Expected an Int function"); }
    return invokeIRValue(fn, call, call.node.newFrame);
}

func invokeIRScalar(fn: IRFunctionInfo, call: IRCallInfo, caller: IRFrame) -> IRNode {
    if (!isIRScalar(fn.result)) { return syntaxError("Expected a scalar IR result"); }
    return invokeIRValue(fn, call, caller);
}

func invokeIRValue(fn: IRFunctionInfo, call: IRCallInfo, caller: IRFrame) -> IRNode {
    if (!isIRValueType(fn.result)) { return syntaxError("Unsupported IR return type"); }
    let result = execIRCall(fn, call, caller);
    if (result.action == "return") { return result.payload; }
    return syntaxError("Expected a value return");
}

func execIRCall(fn: IRFunctionInfo, call: IRCallInfo, caller: IRFrame) -> IRFlow {
    if (call.node.kind != "DirectCallExpr" || !call.node.sameBinding(fn.node)) {
        return syntaxError("IR call target does not match function");
    }
    if (fn.parameterCount != call.argumentCount) {
        return syntaxError("IR call argument count mismatch");
    }
    let env = fn.node.newFrame;
    for (let i = 0; i < fn.parameterCount; i++) {
        let arg = evalIRValue(irArgument(call, i), caller);
        let bound = bindIRSlot(env, fn.node.parameterRef(i), arg);
    }
    return execIRStmt(irBody(fn), env);
}

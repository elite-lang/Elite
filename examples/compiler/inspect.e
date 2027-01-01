import compiler.model;

struct Reading { let value: Int; let valid: Bool; }

func main() -> Int {
    let code = quote { func read(x: Int) -> Int { return x + adjust(10); } };
    let declarations = describeBlock(code);
    let fn = describeFunction(statementAt(declarations, 0));
    let param = parameterAt(fn, 0);
    let body = describeBlock(bodyOf(fn));
    let sum = describeBinary(returnValue(statementAt(body, 0)));
    let call = describeCall(sum.right);
    let extra = argumentAt(call, 0);
    let record = describeRecord(Reading);
    let field = fieldAt(record, 0);
    let number = describeInteger(field.valueType.identity);
    if (fn.name == "read" && fn.parameterCount == 1 && fn.hasBody &&
        param.name == "x" && param.annotation.text("name") == "Int" &&
        sum.op == "+" && call.callee.text("name") == "adjust" &&
        field.name == "value" && number.signed) {
        return number.bits + $(extra);
    }
    return 0;
}

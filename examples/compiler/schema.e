import compiler.model;
import compiler.ir;

func compute() -> Int { return 40 + 2; }

@comptime func checkCatalog() -> Int {
    let tree = quote { func compute() -> Int { return 40 + 2; } };
    let decl = tree.child("statements", 0);
    if (syntaxHasKind("Elite.FunctionDecl") &&
        syntaxFieldCount("Elite.FunctionDecl") == 5 &&
        syntaxFieldName("Elite.FunctionDecl", 0) == "name" &&
        syntaxFieldType("Elite.FunctionDecl", "name") == "child" &&
        syntaxFieldCard("Elite.FunctionDecl", "name") == "one" &&
        syntaxFieldTarget("Elite.FunctionDecl", "name") == "Elite.Identifier" &&
        syntaxFieldMatch("Elite.FunctionDecl", "name") == "exactKind" &&
        syntaxFieldName("Elite.FunctionDecl", 3) == "body" &&
        syntaxFieldCard("Elite.FunctionDecl", "body") == "optional" &&
        decl.fieldCard("body") == "optional" &&
        decl.fieldTarget("name") == "Elite.Identifier" &&
        irHasKind("FunctionDecl") &&
        irFieldCount("FunctionDecl") == 5 &&
        irFieldName("FunctionDecl", 0) == "function" &&
        irFieldName("FunctionDecl", 2) == "body" &&
        syntaxKindCount() > 0 &&
        irKindCount() > 0 &&
        syntaxKind(0) == "Elite.Identifier" &&
        irKind(0) == "Module") {
        return 42;
    }
    // Division by zero fails compilation when the catalog does not match.
    return 1 / 0;
}

const verified = checkCatalog();

func main() -> Int {
    let node = irOf(compute);
    if (verified == 42 &&
        node.fieldCount == 5 &&
        node.fieldName(2) == "body" &&
        node.hasField("parameters")) {
        return 42;
    }
    return 0;
}

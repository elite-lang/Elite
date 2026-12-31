// Rewrite a call at compile time. Discarded arguments are never evaluated.
@public func takeTwo(call: Syntax) -> Syntax {
    let result = call;
    if (call.kind == "Elite.CallExpr") {
        while (result.fieldSize("arguments") > 2) {
            result = result.withoutChild("arguments", 2);
        }
    }
    return result;
}

// Apply the same rule to nested calls, including the root.
@public func trimCalls(tree: Syntax) -> Syntax {
    return tree.rewrite("Elite.CallExpr", takeTwo);
}

// Intrinsics available during bind semantic check and bind semantic rewrite.
// Handles are valid only during the current invocation.
func semanticText(node: Int, key: String) -> String;
func semanticInt(node: Int, key: String, index: Int) -> Int;
func semanticBuild(op: String, x: Int, y: Int) -> Int;

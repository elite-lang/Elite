import compiler.dispatch;

// Build a hierarchy in reverse declaration order. Tag 3 inherits the
// override from tag 2, and a separate receiver has no implementation.
func main() -> Int {
    let model = dispatchModel();
    let base = makeMethodBindings();
    base.put("read", 10);
    let derived = makeMethodBindings();
    derived.put("read", 42);
    registerReceiver(model, 3, 2, makeMethodBindings());
    registerReceiver(model, 2, 1, derived);
    registerReceiver(model, 1, 0, base);
    registerReceiver(model, 4, 0, makeMethodBindings());
    if (registerReceiver(model, 2, 0, base)) { return 1; }
    if (resolveMethod(model, 1, "read") != 10) { return 2; }
    if (resolveMethod(model, 4, "read") != 0) { return 3; }
    return resolveMethod(model, 3, "read");
}

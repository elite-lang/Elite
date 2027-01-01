import compiler.model;

func main() -> Int {
    let source = quote {
        import vendor.io;
        func helper() -> Int { return 0; }
        import vendor.fs;
        import vendor.io;
    };
    let deps = directImports(source);
    if (deps.count == 3 && importAt(deps, 0).path == "vendor.io" &&
        importAt(deps, 1).path == "vendor.fs" &&
        importAt(deps, 2).node.line > importAt(deps, 0).node.line &&
        directImports(quote {}).count == 0) { return 42; }
    return 0;
}

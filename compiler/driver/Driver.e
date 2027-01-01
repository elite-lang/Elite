import compiler.source;
import compiler.package;
import std.io;
import std.process;
import std.strings;

@private func usage() -> String {
    return "usage: elite-bootstrap --help | --version | --sources <directory> | --locate <file> <byte-offset>";
}

@private func failure(path: String, message: String) -> Int {
    eprintln(path + ": " + message);
    return 1;
}

@private func sources(root: String) -> Int {
    let names = makeSourceNames();
    if (!collectSources(root, names)) { return failure(root, "cannot enumerate sources"); }
    for (let i = 0; i < names.size(); i++) {
        if (!println(names.getOr(i, ""))) { return 1; }
    }
    return 0;
}

@private func location(path: String, input: String) -> Int {
    let offset = parseInt(input);
    if (!offset.ok || offset.value < 0) {
        eprintln("expected a non-negative byte offset");
        return 2;
    }
    let file = loadSource(path);
    if (!file.ok) { return failure(path, "cannot read source"); }
    let pos = locate(file, offset.value);
    if (pos.line == 0) { return failure(path, "offset past end of file"); }
    if (!println(formatLocation(file, pos))) { return 1; }
    return 0;
}

func runDriver() -> Int {
    let count = argCount();
    let cmd = argument(0).text;
    if (count == 1 && cmd == "--help") {
        if (!println(usage())) { return 1; }
        return 0;
    }
    if (count == 1 && cmd == "--version") {
        if (!println("Elite bootstrap driver B0")) { return 1; }
        return 0;
    }
    if (count == 2 && cmd == "--sources") { return sources(argument(1).text); }
    if (count == 3 && cmd == "--locate") { return location(argument(1).text, argument(2).text); }
    eprintln(usage());
    return 2;
}

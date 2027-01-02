import compiler.native;
import compiler.project;
import std.fs;
import std.io;
import std.process;
import std.strings;

func main() -> Int {
    if (argCount() != 2) {
        eprintln("usage: elite-link <input.e|package|input.ll> executable");
        return 1;
    }
    let input = argument(0).text;
    let output = argument(1).text;
    let source = canonicalPath(input);
    if (!source.ok) {
        eprintln("cannot resolve input");
        return 1;
    }
    let destination = canonicalPath(output);
    if (destination.ok && destination.path == source.path) {
        eprintln("output would overwrite the input");
        return 1;
    }
    if (isDirectory(input) || extension(input) == ".e") {
        let result = compileSource(input);
        if (!result.ok || !buildExecutable(result.ir, output)) { return 1; }
        return 0;
    }
    if (!isFile(input)) { eprintln("expected a regular LLVM IR file"); return 1; }
    let file = openRead(input);
    let ir = std.Vector(UInt8)();
    let chunk = file.readChunk(65536);
    while (!chunk.eof) {
        if (!chunk.ok || !ir.append(chunk.text)) {
            eprintln("cannot read LLVM IR");
            return 1;
        }
        chunk = file.readChunk(65536);
    }
    if (!file.close() || !buildExecutable(ir.toString(), output)) { return 1; }
    return 0;
}

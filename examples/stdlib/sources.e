// List direct, non-symlink Elite sources in deterministic order.
import std.fs;
import std.strings;
import std.io;
import std.process;

func main() -> Int {
    let root = "library/std/modules";
    if (argCount() > 1) { eprintln("usage: sources [directory]"); return 1; }
    if (argCount() == 1) { root = argument(0).text; }
    let files = listDirectory(root);
    if (!files.ok) { eprint("cannot list directory "); eprintln(root); return 1; }
    let output = stringBuilder();
    for (let i = 0; i < files.size(); i++) {
        let name = files.entryName(i);
        let text = view(name);
        if (!text.endsWith(".e")) { continue; }
        let info = fileInfo(joinPath(root, name), false);
        if (!info.ok) { return 2; }
        if (!info.regular) { continue; }
        let resolved = resolveWithin(root, name);
        if (!resolved.ok) { return 3; }
        if (!output.append(text.subview(0, text.size() - 2)) || !output.appendByte(10)) { return 4; }
    }
    if (!print(output.toString())) { return 5; }
    return 0;
}

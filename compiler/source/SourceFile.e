import std.io;

struct SourceFile {
    let path: String;
    let text: String;
    let ok: Bool;
}

func loadSource(path: String) -> SourceFile {
    let input = readFile(path);
    return SourceFile(path, input.text, input.ok);
}

// Offsets are zero-based bytes. Line and byte column start at one.
struct SourceLocation { let line: Int; let column: Int; }

func locate(file: SourceFile, offset: Int) -> SourceLocation {
    if (!file.ok || offset < 0 || offset > len(file.text)) {
        return SourceLocation(0, 0);
    }
    let line = 1;
    let column = 1;
    for (let i = 0; i < offset; i++) {
        if (file.text[i] == 10) {
            line++;
            column = 1;
        } else {
            column++;
        }
    }
    return SourceLocation(line, column);
}

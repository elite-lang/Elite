import compiler.source;

func main() -> Int {
    let files = makeSourceFiles();
    let first = addSource(files, indexSource("first.e", "中\r\nxy\n"));
    let empty = addSource(files, indexSource("empty.e", ""));
    if (first != 1 || empty != 2) { return 1; }
    for (let i = 0; i < 10; i++) {
        if (addSource(files, indexSource("later.e", "\n\nz")) != i + 3) { return 2; }
    }
    let span = resolveSpan(files, SourceSpan(first, 0, 6));
    if (!span.ok || span.path != "first.e" || span.snippet != "中\r\nx") { return 3; }
    if (span.start.line != 1 || span.start.column != 1) { return 4; }
    if (span.end.line != 2 || span.end.column != 2) { return 5; }
    let eof = resolveSpan(files, SourceSpan(empty, 0, 0));
    if (!eof.ok || eof.path != "empty.e" || eof.snippet != "" || eof.start.line != 1) { return 6; }
    let last = resolveSpan(files, SourceSpan(12, 2, 3));
    if (!last.ok || last.start.line != 3 || last.end.column != 2) { return 7; }
    if (resolveSpan(files, SourceSpan(0, 0, 0)).ok) { return 8; }
    if (resolveSpan(files, SourceSpan(13, 0, 0)).ok) { return 9; }
    if (resolveSpan(files, SourceSpan(first, -1, 0)).ok) { return 10; }
    if (resolveSpan(files, SourceSpan(first, 2, 1)).ok) { return 11; }
    if (resolveSpan(files, SourceSpan(empty, 0, 1)).ok) { return 12; }
    return 0;
}

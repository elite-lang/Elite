import std.io;
import std.strings;

specialize LineStarts = std.SharedVector(Int);

struct SourceFile {
    let path: String;
    let text: String;
    let byteLength: Int;
    let starts: LineStarts;
    let ok: Bool;
}

func indexSource(path: String, text: String) -> SourceFile {
    let bytes = view(text);
    let starts = makeLineStarts();
    if (!starts.push(0)) { return SourceFile(path, text, bytes.size(), starts, false); }
    for (let i = 0; i < bytes.size(); i++) {
        if (bytes.byteAt(i) == 10 && !starts.push(i + 1)) {
            return SourceFile(path, text, bytes.size(), starts, false);
        }
    }
    return SourceFile(path, text, bytes.size(), starts, true);
}

func loadSource(path: String) -> SourceFile {
    let input = readFile(path);
    if (!input.ok) { return SourceFile(path, "", 0, makeLineStarts(), false); }
    return indexSource(path, input.text);
}

// Find the last line starting at or before the byte offset, including EOF.
struct SourceLocation { let line: Int; let column: Int; }

func locate(file: SourceFile, offset: Int) -> SourceLocation {
    if (!file.ok || offset < 0 || offset > file.byteLength) {
        return SourceLocation(0, 0);
    }
    let lo = 0;
    let starts = file.starts;
    let hi = starts.size();
    while (lo + 1 < hi) {
        let mid = lo + (hi - lo) / 2;
        if (starts.getOr(mid, 0) <= offset) { lo = mid; }
        else { hi = mid; }
    }
    return SourceLocation(lo + 1, offset - starts.getOr(lo, 0) + 1);
}

// File IDs are one-based and local to an append-only collection of snapshots.
specialize SourceFiles = std.SharedVector(SourceFile);

func addSource(files: SourceFiles, file: SourceFile) -> Int {
    if (!file.ok || !files.push(file)) { return 0; }
    return files.size();
}

struct SourceSpan { let fileId: Int; let start: Int; let end: Int; }
struct ResolvedSpan {
    let path: String;
    let start: SourceLocation;
    let end: SourceLocation;
    let snippet: String;
    let ok: Bool;
}

func resolveSpan(files: SourceFiles, span: SourceSpan) -> ResolvedSpan {
    let none = SourceLocation(0, 0);
    let invalid = ResolvedSpan("", none, none, "", false);
    if (span.fileId <= 0 || span.fileId > files.size()) { return invalid; }
    let file = files.getOr(span.fileId - 1, SourceFile("", "", 0, makeLineStarts(), false));
    if (!file.ok || span.start < 0 || span.end < span.start || span.end > file.byteLength) {
        return invalid;
    }
    return ResolvedSpan(file.path, locate(file, span.start), locate(file, span.end),
                        file.text[span.start:span.end], true);
}

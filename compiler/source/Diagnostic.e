import compiler.source.SourceFile;
import std.strings;

func formatLocation(file: SourceFile, location: SourceLocation) -> String {
    return file.path + ":" + toString(location.line) + ":" + toString(location.column);
}

func formatSpan(span: ResolvedSpan) -> String {
    return span.path + ":" + toString(span.start.line) + ":" + toString(span.start.column)
        + "-" + toString(span.end.line) + ":" + toString(span.end.column) + "\n" + span.snippet;
}

// Columns and highlight widths use byte offsets, as in the parser. Preserve
// tabs in the marker prefix so the two lines use the same tab stops.
func formatDiagnostic(file: SourceFile, startOffset: Int, endOffset: Int, message: String, style: String, severity: String = "error") -> String {
    let bytes = view(file.text);
    let begin = startOffset;
    let end = endOffset;
    while (begin < end && begin < file.byteLength && bytes.byteAt(begin) <= 32) { begin++; }
    let pos = locate(file, begin);
    if (style == "plain") {
        return file.path + ": " + toString(pos.line) + ":" + toString(pos.column) + ": " + message;
    }
    let header = formatLocation(file, pos) + ": ";
    if (style != "pretty") { return header + message; }
    header = header + severity + ": " + message;
    if (pos.line == 0) { return header; }
    let first = file.starts.getOr(pos.line - 1, 0);
    let last = file.starts.getOr(pos.line, file.byteLength);
    while (last > first && (bytes.byteAt(last - 1) == 10 || bytes.byteAt(last - 1) == 13)) { last--; }
    while (end > begin && end <= file.byteLength && bytes.byteAt(end - 1) <= 32) { end--; }
    let number = toString(pos.line);
    let marker = "";
    for (let i = 0; i < view(number).size(); i++) { marker = marker + " "; }
    marker = marker + " | ";
    for (let i = first; i < begin; i++) {
        if (bytes.byteAt(i) == 9) { marker = marker + "\t"; }
        else { marker = marker + " "; }
    }
    marker = marker + "^";
    if (end > last) { end = begin; }
    for (let i = begin + 1; i < end && i < last; i++) { marker = marker + "~"; }
    return header + "\n" + number + " | " + file.text[first:last] + "\n" + marker;
}

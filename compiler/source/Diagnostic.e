import compiler.source.SourceFile;
import std.strings;

func formatLocation(file: SourceFile, location: SourceLocation) -> String {
    return file.path + ":" + toString(location.line) + ":" + toString(location.column);
}

func formatSpan(span: ResolvedSpan) -> String {
    return span.path + ":" + toString(span.start.line) + ":" + toString(span.start.column)
        + "-" + toString(span.end.line) + ":" + toString(span.end.column) + "\n" + span.snippet;
}

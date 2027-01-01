import compiler.source.SourceFile;
import std.strings;

func formatLocation(file: SourceFile, location: SourceLocation) -> String {
    return file.path + ":" + toString(location.line) + ":" + toString(location.column);
}

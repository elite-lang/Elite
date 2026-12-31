import syntax library.result;
import std.errors;
import std.io;

specialize Source = std.Result(String, String);
specialize Size = std.Result(Int, Error);

func sourceText(path: String) -> Source {
    let file = readFile(path);
    if (!file.ok) { return errSource("cannot read " + path); }
    return okSource(file.text);
}

// Adapt the source error to the caller's error type.
func errSize(message: String) -> Size {
    let cause = Error(1, message);
    return errSize(cause.withContext("loading source"));
}

func sourceSize(path: String) -> Size {
    let text = sourceText(path)?;
    return okSize(len(text));
}

func main() -> Int {
    let result = sourceSize("missing/source.e");
    if (!result.isError()) { return 1; }
    let reason = result.errorOr(Error(0, ""));
    if (reason.code != 1) { return 2; }
    if (reason.message != "loading source\ncaused by: cannot read missing/source.e") { return 3; }
    return 42;
}

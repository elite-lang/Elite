import std.fs;
func main() -> Int {
    if (!isSymlink("pkg/link") || !isDirectory("pkg/link") || resolveWithin("pkg", "link").ok) { return 1; }
    if (!isSymlink("pkg/broken") || exists("pkg/broken") || canonicalPath("pkg/broken").ok) { return 2; }
    if (!resolveWithin("pkg", ".").ok) { return 3; }
    return 42;
}

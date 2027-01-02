import std.fs;
import std.io;

func main() -> Int {
    if (!currentDir().ok || !absolutePath("pkg").ok || !isDirectory("pkg")) { return 1; }
    let src = joinPath("pkg", "sources");
    if (!createDirectories(src).ok || !createDirectories(src).ok) { return 2; }
    let nested = joinPath(src, "nested");
    if (!createDirectories(nested).ok) { return 16; }
    let nestedFile = joinPath(nested, "c.e");
    if (!writeFile(nestedFile, "n")) { return 17; }
    let walked = walkDirectory(src);
    if (!walked.ok || walked.size() != 2 || walked.entryName(0) != "nested" || walked.entryName(1) != "nested/c.e") { return 18; }
    let badWalk = walkDirectory(nestedFile);
    let missingWalk = walkDirectory("missing-walk");
    if (badWalk.ok || missingWalk.ok) { return 19; }
    let file = joinPath(src, "z.test.e");
    if (normalizePath("pkg/x/../sources/z.test.e") != file || parentPath(file) != src) { return 3; }
    if (fileName(file) != "z.test.e" || stem(file) != "z.test" || extension(file) != ".e") { return 4; }
    if (!writeFile(file, "猫!") || !isFile(file) || fileSize(file).bytes != Int64(4)) { return 5; }
    let second = joinPath(src, "a.e");
    if (!copyFile(file, second).ok || copyFile(file, second).ok || !exists(second)) { return 6; }
    let names = listDirectory(src);
    if (!names.ok || names.size() != 3 || names.entryName(0) != "a.e" || names.entryName(1) != "nested" || names.entryName(2) != "z.test.e") { return 7; }
    if (names.entryName(-1) != "" || names.entryName(3) != "" || removePath(src).ok) { return 8; }
    let resolved = resolveWithin("pkg", "sources/./a.e");
    if (!resolved.ok || resolved.path != canonicalPath(second).path || resolveWithin("pkg", resolved.path).ok) { return 9; }
    if (resolveWithin("pkg", "../pkg2").ok || resolveWithin("pkg", "missing").ok) { return 10; }
    let snapshot = names;
    if (!renamePath(file, joinPath(src, "b.e")).ok || exists(file)) { return 11; }
    names = listDirectory(file);
    if (names.ok || names.code == 0 || names.size() != 0 || names.entryName(0) != "") { return 12; }
    if (!removePath(second).ok || !removePath(joinPath(src, "b.e")).ok) { return 13; }
    if (!removePath(nestedFile).ok || !removePath(nested).ok) { return 20; }
    let empty = listDirectory(src);
    if (!empty.ok || empty.count != 0 || snapshot.entryName(2) != "z.test.e") { return 14; }
    if (!removePath(src).ok || removePath(src).ok || fileInfo(file).ok || fileSize(file).ok) { return 15; }
    if (exists("tree")) {
        if (!removeTree("tree").ok) { return 21; }
    }
    let tree = joinPath("tree", "sub");
    if (!createDirectories(tree).ok || !writeFile(joinPath(tree, "a"), "x")) { return 22; }
    if (!removeTree("tree").ok || exists("tree") || removeTree("tree").ok) { return 23; }
    let hostTemp = tempDir();
    if (!hostTemp.ok || hostTemp.path == "") { return 24; }
    let scratch = createTempDirectory("elite-fs-");
    if (!scratch.ok || !isDirectory(scratch.path)) { return 25; }
    if (!writeFile(joinPath(scratch.path, "m"), "t") || !removeTree(scratch.path).ok || exists(scratch.path)) { return 26; }
    if (createTempDirectory("a/b").ok) { return 27; }
    let stamp = modifiedTime("pkg");
    if (!stamp.ok || stamp.seconds <= Int64(0) || modifiedTime("missing-mtime").ok) { return 28; }
    let origin = currentDir();
    if (!origin.ok || !createDirectories("cwd-probe").ok || !changeCurrentDir("cwd-probe").ok) { return 29; }
    if (!currentDir().ok || fileName(currentDir().path) != "cwd-probe") { return 30; }
    if (!changeCurrentDir(origin.path).ok || fileName(currentDir().path) == "cwd-probe") { return 31; }
    if (!removeTree("cwd-probe").ok) { return 32; }
    return 42;
}

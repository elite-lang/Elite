// The platform adapter uses std::filesystem. All paths use generic separators.
@native @private func elite_fs_path(op: Int, a: String, b: String, code: *Int) -> String;
@private func elite_fs_kind(path: String, follow: Int, code: *Int) -> Int;
@private func elite_fs_size(path: String, code: *Int) -> Int64;
@private func elite_fs_change(op: Int, a: String, b: String) -> Int;
@private func elite_fs_list(path: String, count: *Int, code: *Int) -> *Void;
@private func elite_fs_walk(path: String, count: *Int, code: *Int) -> *Void;
@native @private func elite_fs_entry(handle: *Void, index: Int) -> String;
@private func elite_fs_release(handle: *Void) -> Void;
@native @private func elite_fs_temp_dir(code: *Int) -> String;
@native @private func elite_fs_temp_create(prefix: String, code: *Int) -> String;
@private func elite_fs_mtime(path: String, code: *Int) -> Int64;

struct PathResult { let ok: Bool; let code: Int; let path: String; }
struct FileSize { let ok: Bool; let code: Int; let bytes: Int64; }
struct FileTime { let ok: Bool; let code: Int; let seconds: Int64; }
struct FileInfo { let ok: Bool; let code: Int; let regular: Bool; let directory: Bool; let symlink: Bool; }
struct FsStatus { let ok: Bool; let code: Int; }

@private func pathOp(op: Int, a: String, b: String) -> PathResult {
    let code = 0;
    let path = elite_fs_path(op, a, b, &code);
    return PathResult(code == 0, code, path);
}

func currentDir() -> PathResult { return pathOp(0, "", ""); }
func joinPath(base: String, child: String) -> String { return pathOp(1, base, child).path; }
func normalizePath(path: String) -> String { return pathOp(2, path, "").path; }
func parentPath(path: String) -> String { return pathOp(3, path, "").path; }
func fileName(path: String) -> String { return pathOp(4, path, "").path; }
func extension(path: String) -> String { return pathOp(5, path, "").path; }
func stem(path: String) -> String { return pathOp(6, path, "").path; }
func absolutePath(path: String) -> PathResult { return pathOp(7, path, ""); }
func canonicalPath(path: String) -> PathResult { return pathOp(8, path, ""); }
func resolveWithin(root: String, child: String) -> PathResult { return pathOp(9, root, child); }

func fileInfo(path: String, follow: Bool = true) -> FileInfo {
    let code = 0;
    let mode = 0;
    if (follow) { mode = 1; }
    let kind = elite_fs_kind(path, mode, &code);
    return FileInfo(code == 0, code, kind == 1, kind == 2, kind == 3);
}

func exists(path: String) -> Bool { return fileInfo(path).ok; }
func isFile(path: String) -> Bool { return fileInfo(path).regular; }
func isDirectory(path: String) -> Bool { return fileInfo(path).directory; }
func isSymlink(path: String) -> Bool { return fileInfo(path, false).symlink; }

func fileSize(path: String) -> FileSize {
    let code = 0;
    let n = elite_fs_size(path, &code);
    return FileSize(code == 0, code, n);
}

func modifiedTime(path: String) -> FileTime {
    let code = 0;
    let seconds = elite_fs_mtime(path, &code);
    return FileTime(code == 0, code, seconds);
}

@private func change(op: Int, a: String, b: String) -> FsStatus {
    let code = elite_fs_change(op, a, b);
    return FsStatus(code == 0, code);
}
func createDirectories(path: String) -> FsStatus { return change(0, path, ""); }
func removePath(path: String) -> FsStatus { return change(1, path, ""); }
func renamePath(source: String, target: String) -> FsStatus { return change(2, source, target); }
func copyFile(source: String, target: String) -> FsStatus { return change(3, source, target); }
// Recursively delete a file, link or directory. Missing paths fail.
func removeTree(path: String) -> FsStatus { return change(4, path, ""); }
func changeCurrentDir(path: String) -> FsStatus { return change(5, path, ""); }

func tempDir() -> PathResult {
    let code = 0;
    let path = elite_fs_temp_dir(&code);
    return PathResult(code == 0, code, path);
}

// Create a unique directory under the host temporary directory.
// An empty prefix uses "elite-". Prefixes must not contain path separators.
func createTempDirectory(prefix: String) -> PathResult {
    let code = 0;
    let path = elite_fs_temp_create(prefix, &code);
    return PathResult(code == 0, code, path);
}

// An immutable snapshot. No open directory iterator escapes the call.
struct DirectoryState { let refs: Int; let handle: const *Void; }
struct Directory {
    let state: const *DirectoryState;
    let ok: const Bool;
    let code: const Int;
    let count: const Int;
}

func listDirectory(path: String) -> Directory {
    let count = 0;
    let code = 0;
    let handle = elite_fs_list(path, &count, &code);
    return Directory(new DirectoryState(1, handle), code == 0, code, count);
}

// Recursive snapshot of relative paths under path, sorted by byte order.
// Directory symbolic links are listed and not followed.
func walkDirectory(path: String) -> Directory {
    let count = 0;
    let code = 0;
    let handle = elite_fs_walk(path, &count, &code);
    return Directory(new DirectoryState(1, handle), code == 0, code, count);
}

func size(d: Directory) -> Int { return d.count; }
func entryName(d: Directory, index: Int) -> String {
    if (!d.ok || index < 0 || index >= d.count) { return ""; }
    return elite_fs_entry(d.state.handle, index);
}

lifecycle @shareDirectory = onBindingCopied(exclusive, 0);
lifecycle @dropDirectory = onScopeExit(exclusive, 0);
@shareDirectory func retainDirectory(d: Directory) -> Void { d.state.refs += 1; }
@dropDirectory func releaseDirectory(d: Directory) -> Void {
    let p = d.state;
    p.refs -= 1;
    if (p.refs == 0) {
        elite_fs_release(p.handle);
        delete p;
    }
}

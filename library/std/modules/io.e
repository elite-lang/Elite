@native @private func elite_read_text(file: *Void, line: Int, status: *Int) -> String;
@private func elite_write_text(file: *Void, text: String, newline: Int) -> Int;
@private func fopen(path: String, mode: String) -> *Void;
@private func fclose(file: *Void) -> Int;

struct TextResult { let ok: Bool; let eof: Bool; let text: String; }

func print(text: String) -> Bool {
    return elite_write_text(null, text, 0) == 0;
}

func println(text: String) -> Bool {
    return elite_write_text(null, text, 1) == 0;
}

@private func readText(stream: *Void, line: Int) -> TextResult {
    let status = 0;
    let text = elite_read_text(stream, line, &status);
    return TextResult(status == 0, status == 1, text);
}

func readLine() -> TextResult { return readText(null, 1); }

@private func fgetc(stream: *Void) -> Int;
@private func fputc(byte: Int, stream: *Void) -> Int;
@private func ferror(stream: *Void) -> Int;
@private func fflush(stream: *Void) -> Int;

struct FileState {
    let refs: Int;
    let stream: *Void;
    let writable: Bool;
}
struct File { let state: const *FileState; }

@private func openStream(path: String, mode: String, writable: Bool) -> File {
    return File(new FileState(1, fopen(path, mode), writable));
}

func openRead(path: String) -> File { return openStream(path, "rb", false); }
func openWrite(path: String) -> File { return openStream(path, "wb", true); }
func openExclusive(path: String) -> File { return openStream(path, "wbx", true); }
func openAppend(path: String) -> File { return openStream(path, "ab", true); }
func isOpen(f: File) -> Bool { return f.state.stream != null; }

func close(f: File) -> Bool {
    let stream = f.state.stream;
    if (stream == null) { return false; }
    f.state.stream = null;
    return fclose(stream) == 0;
}

lifecycle @share = onBindingCopied(exclusive, 0);
lifecycle @release = onScopeExit(exclusive, 0);

@share func retainFile(f: File) -> Void { f.state.refs += 1; }
@release func releaseFile(f: File) -> Void {
    let state = f.state;
    state.refs -= 1;
    if (state.refs == 0) {
        close(f);
        delete state;
    }
}

func nextLine(f: File) -> TextResult {
    if (!isOpen(f) || f.state.writable) { return TextResult(false, false, ""); }
    return readText(f.state.stream, 1);
}

// Nonnegative bytes, -1 for EOF, -2 for an error.
func readByte(f: File) -> Int {
    if (!isOpen(f) || f.state.writable) { return -2; }
    let c = fgetc(f.state.stream);
    if (c >= 0) { return c; }
    if (ferror(f.state.stream) != 0) { return -2; }
    return -1;
}

func writeByte(f: File, byte: Int) -> Bool {
    if (!isOpen(f) || !f.state.writable || byte < 0 || byte > 255) { return false; }
    return fputc(byte, f.state.stream) >= 0;
}

func write(f: File, text: String) -> Bool {
    return isOpen(f) && f.state.writable && elite_write_text(f.state.stream, text, 0) == 0;
}

func flush(f: File) -> Bool {
    return isOpen(f) && f.state.writable && fflush(f.state.stream) == 0;
}

func readFile(path: String) -> TextResult {
    let f = openRead(path);
    if (!isOpen(f)) { return TextResult(false, false, ""); }
    let result = readText(f.state.stream, 0);
    if (!close(f)) { return TextResult(false, false, ""); }
    return result;
}

func writeFile(path: String, text: String) -> Bool {
    let f = openWrite(path);
    let ok = write(f, text);
    return close(f) && ok;
}

func appendFile(path: String, text: String) -> Bool {
    let f = openAppend(path);
    let ok = write(f, text);
    return close(f) && ok;
}

@private func elite_write_error(text: String, newline: Int) -> Int;
@native @private func elite_read_chunk(stream: *Void, limit: Int, status: *Int) -> String;

func eprint(text: String) -> Bool { return elite_write_error(text, 0) == 0; }
func eprintln(text: String) -> Bool { return elite_write_error(text, 1) == 0; }

// Read up to limit bytes without discarding line endings.
func readChunk(f: File, limit: Int) -> TextResult {
    if (!isOpen(f) || f.state.writable || limit <= 0) { return TextResult(false, false, ""); }
    let status = 0;
    let text = elite_read_chunk(f.state.stream, limit, &status);
    return TextResult(status == 0, status == 1, text);
}

@private func elite_read_into(stream: *Void, data: *UInt8, count: Int) -> Int;

// Binary input into caller-owned storage. Zero means EOF, -1 means error.
func readInto(f: File, buffer: [UInt8;]) -> Int {
    if (!isOpen(f) || f.state.writable || len(buffer) == 0) { return -1; }
    return elite_read_into(f.state.stream, &buffer[0], len(buffer));
}

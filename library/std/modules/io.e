import std.bytes;
import std.errors;

@native @private func elite_read_text(file: *Void, line: Int, status: *Int, code: *Int, offset: *Int64) -> String;
@private func elite_write_text(file: *Void, text: String, newline: Int) -> Int;
@private func elite_errno() -> Int;
@private func elite_io_einval() -> Int;
@private func elite_io_eio() -> Int;
@private func elite_io_enomem() -> Int;
@private func elite_io_open(path: String, mode: String, code: *Int) -> *Void;
@private func elite_io_close(file: *Void, code: *Int) -> Int;
@private func elite_io_read(file: *Void, data: *UInt8, count: Int, code: *Int) -> Int;
@private func elite_io_write(file: *Void, data: *UInt8, count: Int, code: *Int) -> Int;
@private func elite_io_tell(file: *Void, code: *Int) -> Int64;
@private func elite_io_seek(file: *Void, offset: Int64, origin: Int, code: *Int) -> Int;
@private func elite_io_flush(file: *Void, code: *Int) -> Int;

struct TextResult { let ok: Bool; let eof: Bool; let text: String; let code: Int; let position: Int64; }
struct IoStatus { let ok: Bool; let code: Int; let position: Int64; }
struct BytesResult { let ok: Bool; let eof: Bool; let code: Int; let position: Int64; let bytes: Bytes; }
struct SeekResult { let ok: Bool; let code: Int; let position: Int64; }

func print(text: String) -> Bool {
    return elite_write_text(null, text, 0) == 0;
}

func println(text: String) -> Bool {
    return elite_write_text(null, text, 1) == 0;
}

@private func failText(code: Int, position: Int64) -> TextResult {
    return TextResult(false, false, "", code, position);
}

@private func readText(stream: *Void, line: Int) -> TextResult {
    let status = 0;
    let code = 0;
    let position = Int64(0);
    let text = elite_read_text(stream, line, &status, &code, &position);
    return TextResult(status == 0, status == 1, text, code, position);
}

func readLine() -> TextResult { return readText(null, 1); }

@private func fgetc(stream: *Void) -> Int;
@private func fputc(byte: Int, stream: *Void) -> Int;
@private func ferror(stream: *Void) -> Int;

struct FileState {
    let refs: Int;
    let stream: *Void;
    let writable: Bool;
    let code: Int;
    let position: Int64;
}
struct File { let state: const *FileState; }

@private func hostCode() -> Int {
    let code = elite_errno();
    if (code == 0) { return elite_io_eio(); }
    return code;
}

@private func mark(f: File, code: Int) -> Void {
    f.state.code = code;
    if (isOpen(f)) {
        let ignored = 0;
        let position = elite_io_tell(f.state.stream, &ignored);
        if (position >= Int64(0)) { f.state.position = position; }
    }
}

@private func openStream(path: String, mode: String, writable: Bool) -> File {
    let code = 0;
    let stream = elite_io_open(path, mode, &code);
    return File(new FileState(1, stream, writable, code, Int64(0)));
}

func openRead(path: String) -> File { return openStream(path, "rb", false); }
func openWrite(path: String) -> File { return openStream(path, "wb", true); }
func openExclusive(path: String) -> File { return openStream(path, "wbx", true); }
func openAppend(path: String) -> File { return openStream(path, "ab", true); }
func isOpen(f: File) -> Bool { return f.state.stream != null; }
func code(f: File) -> Int { return f.state.code; }
func position(f: File) -> Int64 { return f.state.position; }
func error(f: File) -> Error {
    if (f.state.code == 0) { return Error(0, ""); }
    return Error(f.state.code, "I/O failed");
}

func close(f: File) -> Bool {
    let stream = f.state.stream;
    if (stream == null) { return false; }
    f.state.stream = null;
    let code = 0;
    if (elite_io_close(stream, &code) != 0) {
        f.state.code = code;
        return false;
    }
    f.state.code = 0;
    return true;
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
    if (!isOpen(f) || f.state.writable) {
        mark(f, elite_io_einval());
        return failText(f.state.code, f.state.position);
    }
    let result = readText(f.state.stream, 1);
    mark(f, result.code);
    f.state.position = result.position;
    return result;
}

// Nonnegative bytes, -1 for EOF, -2 for an error.
func readByte(f: File) -> Int {
    if (!isOpen(f) || f.state.writable) {
        mark(f, elite_io_einval());
        return -2;
    }
    let c = fgetc(f.state.stream);
    if (c >= 0) {
        mark(f, 0);
        return c;
    }
    if (ferror(f.state.stream) != 0) {
        mark(f, hostCode());
        return -2;
    }
    mark(f, 0);
    return -1;
}

func writeByte(f: File, byte: Int) -> Bool {
    if (!isOpen(f) || !f.state.writable || byte < 0 || byte > 255) {
        mark(f, elite_io_einval());
        return false;
    }
    if (fputc(byte, f.state.stream) < 0) {
        mark(f, hostCode());
        return false;
    }
    mark(f, 0);
    return true;
}

func write(f: File, text: String) -> Bool {
    if (!isOpen(f) || !f.state.writable) {
        mark(f, elite_io_einval());
        return false;
    }
    if (elite_write_text(f.state.stream, text, 0) != 0) {
        mark(f, hostCode());
        return false;
    }
    mark(f, 0);
    return true;
}

func flush(f: File) -> Bool {
    if (!isOpen(f) || !f.state.writable) {
        mark(f, elite_io_einval());
        return false;
    }
    let code = 0;
    if (elite_io_flush(f.state.stream, &code) != 0) {
        mark(f, code);
        return false;
    }
    mark(f, 0);
    return true;
}

func tell(f: File) -> Int64 {
    if (!isOpen(f)) {
        mark(f, elite_io_einval());
        return Int64(-1);
    }
    let code = 0;
    let position = elite_io_tell(f.state.stream, &code);
    mark(f, code);
    if (code != 0) { return Int64(-1); }
    f.state.position = position;
    return position;
}

func seek(f: File, offset: Int64, origin: Int = 0) -> Bool {
    if (!isOpen(f) || origin < 0 || origin > 2) {
        mark(f, elite_io_einval());
        return false;
    }
    let code = 0;
    if (elite_io_seek(f.state.stream, offset, origin, &code) != 0) {
        mark(f, code);
        return false;
    }
    mark(f, 0);
    return true;
}

func seekStatus(f: File, offset: Int64, origin: Int = 0) -> SeekResult {
    let ok = seek(f, offset, origin);
    return SeekResult(ok, f.state.code, f.state.position);
}

func tellStatus(f: File) -> SeekResult {
    let position = tell(f);
    return SeekResult(position >= Int64(0) && f.state.code == 0, f.state.code, position);
}

func readFile(path: String) -> TextResult {
    let f = openRead(path);
    if (!isOpen(f)) { return failText(f.state.code, Int64(0)); }
    let result = readText(f.state.stream, 0);
    if (!close(f)) { return failText(f.state.code, result.position); }
    return result;
}

func writeFile(path: String, text: String) -> Bool {
    let f = openWrite(path);
    let ok = write(f, text);
    return close(f) && ok;
}

func writeFileStatus(path: String, text: String) -> IoStatus {
    let f = openWrite(path);
    if (!isOpen(f)) { return IoStatus(false, f.state.code, Int64(0)); }
    let ok = write(f, text);
    let written = f.state.position;
    let code = f.state.code;
    if (!close(f)) { return IoStatus(false, f.state.code, written); }
    return IoStatus(ok, code, written);
}

func appendFile(path: String, text: String) -> Bool {
    let f = openAppend(path);
    let ok = write(f, text);
    return close(f) && ok;
}

func appendFileStatus(path: String, text: String) -> IoStatus {
    let f = openAppend(path);
    if (!isOpen(f)) { return IoStatus(false, f.state.code, Int64(0)); }
    let ok = write(f, text);
    let written = f.state.position;
    let code = f.state.code;
    if (!close(f)) { return IoStatus(false, f.state.code, written); }
    return IoStatus(ok, code, written);
}

@private func elite_write_error(text: String, newline: Int) -> Int;
@native @private func elite_read_chunk(stream: *Void, limit: Int, status: *Int, code: *Int, offset: *Int64) -> String;

func eprint(text: String) -> Bool { return elite_write_error(text, 0) == 0; }
func eprintln(text: String) -> Bool { return elite_write_error(text, 1) == 0; }

// Read up to limit bytes without discarding line endings.
func readChunk(f: File, limit: Int) -> TextResult {
    if (!isOpen(f) || f.state.writable || limit <= 0) {
        mark(f, elite_io_einval());
        return failText(f.state.code, f.state.position);
    }
    let status = 0;
    let code = 0;
    let position = Int64(0);
    let text = elite_read_chunk(f.state.stream, limit, &status, &code, &position);
    let result = TextResult(status == 0, status == 1, text, code, position);
    mark(f, result.code);
    f.state.position = result.position;
    return result;
}

@private func failBytes(code: Int, position: Int64) -> BytesResult {
    return BytesResult(false, false, code, position, bytes());
}

func readBytes(f: File, limit: Int) -> BytesResult {
    if (!isOpen(f) || f.state.writable || limit <= 0) {
        mark(f, elite_io_einval());
        return failBytes(f.state.code, f.state.position);
    }
    let buffer = bytes(limit);
    let code = 0;
    let n = elite_io_read(f.state.stream, &buffer.state.data[0], limit, &code);
    if (n < 0) {
        mark(f, code);
        return failBytes(f.state.code, f.state.position);
    }
    buffer.state.used = n;
    mark(f, 0);
    if (n == 0) { return BytesResult(false, true, 0, f.state.position, buffer); }
    return BytesResult(true, false, 0, f.state.position, buffer);
}

func writeBytes(f: File, data: Bytes) -> Bool {
    if (!isOpen(f) || !f.state.writable) {
        mark(f, elite_io_einval());
        return false;
    }
    let n = size(data);
    if (n == 0) {
        mark(f, 0);
        return true;
    }
    let code = 0;
    if (elite_io_write(f.state.stream, &data.state.data[0], n, &code) < 0) {
        mark(f, code);
        return false;
    }
    mark(f, 0);
    return true;
}

func writeBytesStatus(f: File, data: Bytes) -> IoStatus {
    let ok = writeBytes(f, data);
    return IoStatus(ok, f.state.code, f.state.position);
}

func readFileBytes(path: String) -> BytesResult {
    let f = openRead(path);
    if (!isOpen(f)) { return failBytes(f.state.code, Int64(0)); }
    let out = bytes();
    while (true) {
        let chunk = readBytes(f, 8192);
        if (chunk.eof) {
            let position = f.state.position;
            if (!close(f)) { return failBytes(f.state.code, position); }
            return BytesResult(true, false, 0, position, out);
        }
        if (!chunk.ok) {
            let code = chunk.code;
            let position = chunk.position;
            close(f);
            return failBytes(code, position);
        }
        if (!out.append(chunk.bytes)) {
            close(f);
            return failBytes(elite_io_enomem(), f.state.position);
        }
    }
    return failBytes(elite_io_eio(), Int64(0));
}

func writeFileBytes(path: String, data: Bytes) -> IoStatus {
    let f = openWrite(path);
    if (!isOpen(f)) { return IoStatus(false, f.state.code, Int64(0)); }
    let ok = writeBytes(f, data);
    let written = f.state.position;
    let code = f.state.code;
    if (!close(f)) { return IoStatus(false, f.state.code, written); }
    return IoStatus(ok, code, written);
}

func appendFileBytes(path: String, data: Bytes) -> IoStatus {
    let f = openAppend(path);
    if (!isOpen(f)) { return IoStatus(false, f.state.code, Int64(0)); }
    let ok = writeBytes(f, data);
    let written = f.state.position;
    let code = f.state.code;
    if (!close(f)) { return IoStatus(false, f.state.code, written); }
    return IoStatus(ok, code, written);
}

@private func elite_read_into(stream: *Void, data: *UInt8, count: Int) -> Int;

// Binary input into caller-owned storage. Zero means EOF, -1 means error.
func readInto(f: File, buffer: [UInt8;]) -> Int {
    if (!isOpen(f) || f.state.writable || len(buffer) == 0) { return -1; }
    return elite_read_into(f.state.stream, &buffer[0], len(buffer));
}

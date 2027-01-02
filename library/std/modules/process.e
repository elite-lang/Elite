import std.bytes;

@private func elite_arg_count() -> Int;
@private func elite_arg(index: Int) -> String;
@native @private func elite_get_env(name: String, found: *Int) -> String;
@private func elite_command_create(program: String) -> *Void;
@private func elite_command_arg(handle: *Void, arg: String) -> Int;
@private func elite_command_cwd(handle: *Void, path: String) -> Int;
@private func elite_command_env(handle: *Void, name: String, value: String) -> Int;
@private func elite_command_unset_env(handle: *Void, name: String) -> Int;
@private func elite_command_input(handle: *Void, data: *const UInt8, size: Int) -> Int;
@private func elite_command_run(handle: *Void, status: *Int) -> Int;
@private func elite_command_capture(handle: *Void, status: *Int) -> Int;
@private func elite_command_stdout(handle: *Void) -> *const UInt8;
@private func elite_command_stdout_size(handle: *Void) -> Int;
@private func elite_command_stderr(handle: *Void) -> *const UInt8;
@private func elite_command_stderr_size(handle: *Void) -> Int;
@private func elite_command_release(handle: *Void) -> Void;

struct Argument { let ok: Bool; let text: String; }
struct EnvValue { let ok: Bool; let value: String; }
struct ProcessStatus { let ok: Bool; let code: Int; let status: Int; }
struct CaptureResult { let ok: Bool; let code: Int; let status: Int; let stdout: Bytes; let stderr: Bytes; }

// Zero-based user arguments, excluding the executable and compiler options.
func argCount() -> Int { return elite_arg_count(); }
func argument(index: Int) -> Argument {
    if (index < 0 || index >= argCount()) { return Argument(false, ""); }
    return Argument(true, elite_arg(index));
}

// Missing names yield ok == false. An empty value is distinct and ok.
func getEnv(name: String) -> EnvValue {
    let found = 0;
    let value = elite_get_env(name, &found);
    return EnvValue(found != 0, value);
}

// argv-style spawn. The host searches PATH and does not invoke a shell.
struct CommandState { let refs: Int; let handle: const *Void; }
struct Command { let state: const *CommandState; }

func command(program: String) -> Command {
    return Command(new CommandState(1, elite_command_create(program)));
}

func addArg(c: Command, arg: String) -> Bool {
    return elite_command_arg(c.state.handle, arg) == 0;
}

func setCwd(c: Command, path: String) -> Bool {
    return elite_command_cwd(c.state.handle, path) == 0;
}

func setEnv(c: Command, name: String, value: String) -> Bool {
    return elite_command_env(c.state.handle, name, value) == 0;
}

func unsetEnv(c: Command, name: String) -> Bool {
    return elite_command_unset_env(c.state.handle, name) == 0;
}

func setInput(c: Command, data: Bytes) -> Bool {
    let n = data.size();
    if (n == 0) { return elite_command_input(c.state.handle, null, 0) == 0; }
    return elite_command_input(c.state.handle, &data.state.data[0], n) == 0;
}

func run(c: Command) -> ProcessStatus {
    let status = 0;
    let code = elite_command_run(c.state.handle, &status);
    return ProcessStatus(code == 0, code, status);
}

func run(program: String) -> ProcessStatus {
    let c = command(program);
    return run(c);
}

@private func copyCaptured(data: *const UInt8, n: Int) -> Bytes {
    let out = bytes();
    if (n <= 0) { return out; }
    for (let i = 0; i < n; i++) {
        if (!out.append(Int(data[i]))) { return bytes(); }
    }
    return out;
}

// Capture stdout and stderr. run() still inherits the parent streams.
func capture(c: Command) -> CaptureResult {
    let status = 0;
    let code = elite_command_capture(c.state.handle, &status);
    if (code != 0) { return CaptureResult(false, code, status, bytes(), bytes()); }
    let out = copyCaptured(elite_command_stdout(c.state.handle), elite_command_stdout_size(c.state.handle));
    let err = copyCaptured(elite_command_stderr(c.state.handle), elite_command_stderr_size(c.state.handle));
    return CaptureResult(true, 0, status, out, err);
}

func capture(program: String) -> CaptureResult {
    let c = command(program);
    return capture(c);
}

lifecycle @shareCommand = onBindingCopied(exclusive, 0);
lifecycle @dropCommand = onScopeExit(exclusive, 0);
@shareCommand func retainCommand(c: Command) -> Void { c.state.refs += 1; }
@dropCommand func releaseCommand(c: Command) -> Void {
    let p = c.state;
    p.refs -= 1;
    if (p.refs == 0) {
        elite_command_release(p.handle);
        delete p;
    }
}

@private func elite_arg_count() -> Int;
@private func elite_arg(index: Int) -> String;
@private func elite_get_env(name: String, found: *Int) -> String;
@private func elite_command_create(program: String) -> *Void;
@private func elite_command_arg(handle: *Void, arg: String) -> Int;
@private func elite_command_run(handle: *Void, status: *Int) -> Int;
@private func elite_command_release(handle: *Void) -> Void;

struct Argument { let ok: Bool; let text: String; }
struct EnvValue { let ok: Bool; let value: String; }
struct ProcessStatus { let ok: Bool; let code: Int; let status: Int; }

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

func run(c: Command) -> ProcessStatus {
    let status = 0;
    let code = elite_command_run(c.state.handle, &status);
    return ProcessStatus(code == 0, code, status);
}

func run(program: String) -> ProcessStatus {
    let c = command(program);
    return run(c);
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

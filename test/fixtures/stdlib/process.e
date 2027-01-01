import std.process;
import std.io;

func main() -> Int {
    let missing = getEnv("ELITE_STDLIB_MISSING_ENV_NAME");
    if (missing.ok || missing.value != "") { return 10; }
    let present = getEnv("ELITE_STDLIB_HOST_ENV");
    if (!present.ok || present.value != "host-ok") { return 11; }
    let empty = getEnv("ELITE_STDLIB_EMPTY_ENV");
    if (!empty.ok || empty.value != "") { return 12; }

    let ok = run("/bin/true");
    if (!ok.ok || ok.status != 0) { return 13; }
    let failed = run("/bin/false");
    if (!failed.ok || failed.status == 0) { return 14; }
    let missingProgram = run("/no/such/elite-stdlib-program");
    if (missingProgram.ok || missingProgram.code == 0) { return 15; }

    let check = command("/bin/test");
    if (!addArg(check, "42") || !addArg(check, "-eq") || !addArg(check, "42")) { return 16; }
    let matched = run(check);
    if (!matched.ok || matched.status != 0) { return 17; }
    let mismatch = command("/bin/test");
    if (!addArg(mismatch, "42") || !addArg(mismatch, "-eq") || !addArg(mismatch, "0")) { return 18; }
    let extra = run(mismatch);
    if (!extra.ok || extra.status == 0) { return 19; }

    if (argument(-1).ok || argument(argCount()).ok) { return 1; }
    if (argCount() == 0) { return 42; }
    if (argCount() != 4 || argument(0).text != "a b") { return 2; }
    if (!argument(1).ok || argument(1).text != "") { return 3; }
    if (argument(2).text != "--check" || argument(3).text != "猫") { return 4; }
    if (!eprint("error ") || !eprintln(argument(0).text)) { return 5; }
    if (!println(argument(3).text)) { return 6; }
    return 42;
}

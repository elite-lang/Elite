import std.process;
import std.bytes;
import std.fs;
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

    let spoken = command("/bin/sh");
    if (!addArg(spoken, "-c") || !addArg(spoken, "printf out; printf err >&2; exit 7")) { return 20; }
    let captured = capture(spoken);
    let outBytes = captured.stdout;
    let errBytes = captured.stderr;
    if (!captured.ok || captured.status != 7 || outBytes.size() != 3 || errBytes.size() != 3) { return 21; }
    if (outBytes.get(0) != 111 || outBytes.get(1) != 117 || outBytes.get(2) != 116) { return 22; }
    if (errBytes.get(0) != 101 || errBytes.get(1) != 114 || errBytes.get(2) != 114) { return 23; }
    let missingCapture = capture("/no/such/elite-stdlib-program");
    if (missingCapture.ok || missingCapture.code == 0) { return 24; }

    let directed = command("/bin/sh");
    if (!addArg(directed, "-c") || !addArg(directed, "printf %s \"$ELITE_CHILD_ENV\"")) { return 25; }
    if (!setEnv(directed, "ELITE_CHILD_ENV", "from-child") || !unsetEnv(directed, "ELITE_STDLIB_HOST_ENV")) { return 26; }
    let envOut = capture(directed);
    let envBytes = envOut.stdout;
    if (!envOut.ok || envOut.status != 0 || envBytes.size() != 10 || envBytes.get(0) != 102) { return 27; }

    let feeder = command("/bin/cat");
    let payload = fromString("stdin-ok");
    if (!setInput(feeder, payload)) { return 28; }
    let fed = capture(feeder);
    let fedBytes = fed.stdout;
    if (!fed.ok || fed.status != 0 || fedBytes.size() != 8 || fedBytes.get(0) != 115) { return 29; }

    if (argument(-1).ok || argument(argCount()).ok) { return 1; }
    if (argCount() == 0) { return 42; }
    if (argCount() != 4 || argument(0).text != "a b") { return 2; }
    if (!argument(1).ok || argument(1).text != "") { return 3; }
    if (argument(2).text != "--check" || argument(3).text != "猫") { return 4; }
    if (!eprint("error ") || !eprintln(argument(0).text)) { return 5; }
    if (!println(argument(3).text)) { return 6; }
    return 42;
}

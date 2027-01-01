"""Compare bootstrap output with the original JIT goldens. Exit 1 on mismatches."""
import argparse
import json
import shlex
import subprocess
import tempfile
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def cases(bin_dir):
    for path in sorted((ROOT / "test/golden/jit").glob("*.golden")):
        data = subprocess.check_output([bin_dir / "golden_test", path, "--json"])
        for line in data.splitlines():
            yield dict(json.loads(line), file=path.name)


def execute(argv):
    return subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True,
                          text=True, timeout=30)


def format_result(proc, source):
    result = f"exit {proc.returncode}\n"
    for label, text in (("stdout", proc.stdout), ("stderr", proc.stderr)):
        if text:
            result += label + ":\n"
        for line in text.splitlines():
            if line.startswith(str(source)):
                line = "{input}" + line[len(str(source)):]
            elif line.startswith(str(ROOT)):
                line = "{root}" + line[len(str(ROOT)):]
            result += line + "\n"
    return result


def compare(out, source, ir, tools):
    driver = tools / "elite-bootstrap"
    grammar = ROOT / "src/Parser/Elite.sdf3"
    if out["kind"] == "ast":
        proc = execute([driver, "--ast", grammar, source])
        return ("compared", proc.stdout) if not proc.returncode else ("ast-error", proc.stderr)
    args = shlex.split(out["command"])
    if args == ["elite-jit", "{stdout}"]:
        if not ir.exists():
            return "blocked", "previous step produced no IR"
        proc = execute([tools / "elite-jit", ir])
    else:
        if len(args) == 1:
            args.append("{input}")
        args = [arg.replace("{root}", str(ROOT)).replace("{input}", str(source))
                for arg in args]
        if args[0] == "--emit-llvm":
            args.insert(1, grammar)
        proc = execute([driver, *args])
        if args[0] == "--emit-llvm" and proc.returncode == 0:
            ir.write_text(proc.stdout)
    status = "compared"
    if proc.returncode < 0:
        status = "crash"
    elif proc.returncode == 2 and "usage: elite-bootstrap" in proc.stderr:
        status = "unsupported"
    return status, format_result(proc, source)


def run(case, tools):
    with tempfile.TemporaryDirectory(prefix="elite-golden-") as tmp:
        source = Path(tmp) / "input.e"
        modules = {name: Path(tmp) / f"{index}.ll"
                   for index, name in enumerate(case["inputs"])}
        for out in case["outputs"]:
            source.write_text(case["inputs"][out["input"]])
            ir = modules[out["input"]]
            try:
                status, actual = compare(out, source, ir, tools)
            except subprocess.TimeoutExpired:
                status, actual = "timeout", ""
            if status == "compared":
                status = "pass" if actual == out["expected"] else "mismatch"
            out.update(status=status, actual=actual)
    del case["inputs"]
    case["passed"] = all(o["status"] == "pass" for o in case["outputs"])
    return case


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bin", type=Path)
    parser.add_argument("--case", help="run only cases with this exact golden name")
    parser.add_argument("--jobs", type=int, default=4)
    parser.add_argument("--report", type=Path, default=Path("bootstrap-jit.jsonl"))
    args = parser.parse_args()
    total = passed = 0
    stats = Counter()
    runs = Counter()
    selected = (c for c in cases(args.bin) if args.case is None or c["name"] == args.case)
    with ThreadPoolExecutor(args.jobs) as pool, args.report.open("w") as report:
        for case in pool.map(lambda item: run(item, args.bin), selected):
            print(json.dumps(case, ensure_ascii=False), file=report, flush=True)
            total += 1
            passed += case["passed"]
            stats.update(o["status"] for o in case["outputs"])
            runs.update(o["status"] for o in case["outputs"]
                        if o["command"].split()[:1] == ["--run"])
    print(f"{passed}/{total} cases passed")
    print("All outputs:", dict(stats))
    print("--run:", dict(runs))
    return int(not total or passed != total)


if __name__ == "__main__":
    raise SystemExit(main())

"""Discover Elite unit tests and run each in its own native process."""
import argparse
import difflib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
TOKEN = re.compile(r'//[^\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|\w+|->|\S', re.S)


def location(path, source, offset):
    line = source.count("\n", 0, offset) + 1
    column = offset - source.rfind("\n", 0, offset)
    return f"{path.name}:{line}:{column}"


def discover(path):
    source = path.read_text(encoding="utf-8")
    tokens = [m for m in TOKEN.finditer(source) if not m[0].startswith(("//", "/*"))]
    words = [m[0] for m in tokens]
    edits, tests = [], []
    depth = 0
    for i, word in enumerate(words):
        depth += (word == "{") - (word == "}")
        if depth or word != "func" or i + 1 == len(words):
            continue
        name = words[i + 1]
        if name == "main":
            edits.append((tokens[i + 1].start(), tokens[i + 1].end(), "unit_original_main"))
        if not name.startswith("test_"):
            continue
        where = location(path, source, tokens[i].start())
        if words[i + 2:i + 7] == ["(", ")", "->", "Int", "{"]:
            tests.append((name, where, []))
            continue
        if words[i + 2:i + 5] != ["(", ")", "{"]:
            raise ValueError(f"{where}: expected func {name}() or func {name}() -> Int")
        # Both backends can return a small assertion index without runtime IO.
        sites = []
        tests.append((name, where, sites))
        opening = tokens[i + 4].start()
        edits.append((opening, opening, "-> Int "))
        level = 1
        for j in range(i + 5, len(words)):
            level += (words[j] == "{") - (words[j] == "}")
            pos = tokens[j].start()
            if level == 0:
                edits.append((pos, pos, "\nreturn 0;\n"))
                break
            if words[j] == "return":
                raise ValueError(f"{where}: use -> Int for explicit returns")
            if words[j] not in ("expect_true", "expect_eq"):
                continue
            site = location(path, source, pos)
            if words[j - 1] not in ("{", ";", "}") or words[j + 1:j + 2] != ["("]:
                raise ValueError(f"{site}: expected a standalone assertion")
            parens = 1
            end = j + 2
            while end < len(words) and parens:
                parens += (words[end] == "(") - (words[end] == ")")
                end += 1
            if words[end:end + 1] != [";"]:
                raise ValueError(f"{site}: expected ';' after assertion")
            sites.append(site)
            if len(sites) > 255:
                raise ValueError(f"{where}: more than 255 assertion sites")
            edits.append((pos, pos, "if ("))
            edits.append((tokens[end].start(), tokens[end].end(),
                          f" != 0) {{ return {len(sites)}; }}"))
    for start, end, text in reversed(edits):
        source = source[:start] + text + source[end:]
    return source, tests


def run(args):
    pattern = re.compile(args.filter)
    command = [args.compiler, "--build"]
    if args.bootstrap:
        command.append(ROOT / "src/Parser/Elite.sdf3")
    files = sorted(args.path.glob("*.e")) if args.path.is_dir() else [args.path]
    report = []
    failed = 0
    for path in files:
        source, tests = discover(path)
        if not tests:
            continue
        # Keep imports under the original .elite-root, separate from the test package.
        with tempfile.TemporaryDirectory(dir=path.parent) as directory:
            entry = Path(directory) / "main.e"
            binary = Path(directory) / "unit"
            for name, where, sites in tests:
                if not pattern.search(name):
                    continue
                call = f"{name}()" if sites else f"test_exit_code({name}())"
                entry.write_text(source + f"\nfunc main() -> Int {{ return {call}; }}\n",
                                 encoding="utf-8")
                subprocess.run([*command, entry, "-o", binary], check=True, timeout=60)
                status = subprocess.run([binary], timeout=10).returncode
                if status < 0:
                    raise RuntimeError(f"{name}: signal {-status}")
                if status:
                    failed += 1
                    site = sites[status - 1] if status <= len(sites) else where
                    report.append(f"FAIL {name} {site}")
                else:
                    report.append(f"PASS {name}")
    total = len(report)
    if not total:
        raise ValueError("no matching tests")
    report.append(f"{total} tests, {total - failed} passed, {failed} failed")
    actual = "\n".join(report) + "\n"
    print(actual, end="")
    if args.golden:
        expected = args.golden.read_text(encoding="utf-8")
        if expected != actual:
            sys.stderr.writelines(difflib.unified_diff(expected.splitlines(True),
                                  actual.splitlines(True), str(args.golden), "actual"))
            return 2
        return 0
    return int(failed > 0)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path)
    parser.add_argument("--compiler", required=True)
    parser.add_argument("--bootstrap", action="store_true")
    parser.add_argument("--filter", default=".")
    parser.add_argument("--golden", type=Path, help="succeed if the report matches exactly, including expected failures")
    try:
        sys.exit(run(parser.parse_args()))
    except (re.error, ValueError, OSError, RuntimeError, subprocess.SubprocessError) as error:
        print(error, file=sys.stderr)
        sys.exit(2)

"""Run every parser AST golden through the native bootstrap driver."""
from pathlib import Path
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
GRAMMAR = ROOT / "src/Parser/Elite.sdf3"
POWER = ROOT / "test/fixtures/Power.sdf3"


def cases():
    for path in sorted((ROOT / "test/golden").glob("*.golden")):
        lines = path.read_text(encoding="utf8").splitlines(keepends=True)
        inputs = {}
        last = None
        for index, line in enumerate(lines):
            if line.startswith("#case"):
                inputs.clear()
                last = None
            elif line.startswith("<<<"):
                header = line.split()
                last = header[1] if len(header) > 1 else str(len(inputs) + 1)
                end = index + 1
                while end < len(lines) and not lines[end].startswith((">>>", "<<<", "#case")):
                    end += 1
                inputs[last] = ("Power" in header[2:], "".join(lines[index+1:end]))
            elif line.startswith(">>>") and line.split()[1].lower() == "ast":
                header = line.split()
                key = header[2] if len(header) > 2 else last
                power, source = inputs[key]
                yield f"{path.name}:{index+1}", power, source, lines[index+1]


def main():
    count = 0
    failures = 0
    with tempfile.TemporaryDirectory() as work:
        entry = Path(work) / "sample.e"
        for label, power, source, expected in cases():
            count += 1
            entry.write_text(source, encoding="utf8")
            args = [POWER, entry, GRAMMAR] if power else [GRAMMAR, entry]
            result = subprocess.run([sys.argv[1], "--parse", *args, "--ast"], cwd=work,
                                    capture_output=True, encoding="utf8", timeout=30)
            if result.returncode or result.stdout != expected or result.stderr:
                failures += 1
                print(label, repr(source), result.returncode, result.stderr, result.stdout, expected)
    print(f"{count} AST goldens, {failures} failures")
    return int(not count or failures != 0)


if __name__ == "__main__":
    sys.exit(main())

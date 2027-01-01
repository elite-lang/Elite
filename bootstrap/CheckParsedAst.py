"""Compare the bootstrap front end with the Stage 0 AST goldens."""
import shutil
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]


def cases(path):
    outputs = []
    for line_number, line in enumerate(path.read_text(encoding="utf-8").splitlines(True), 1):
        if line.startswith("#case "):
            sources = {}
            body = None
        elif line.startswith("<<<"):
            header = line.split()
            last = header[1] if len(header) > 1 else str(len(sources) + 1)
            body = []
            sources[last] = (body, header[-1] == "Power")
        elif line.startswith(">>>"):
            header = line.split()
            body = None
            if header[1].lower() in ("ast", "error"):
                source, power = sources[header[2] if len(header) > 2 else last]
                body = []
                outputs.append((line_number, "".join(source), body, power, header[1].lower()))
        elif body is not None:
            body.append(line)
    return outputs


def main(driver):
    count = 0
    failures = 0
    rejected = 0
    with TemporaryDirectory() as directory:
        entry = Path(directory) / "input.e"
        base = shutil.copy(ROOT / "src/Parser/Elite.sdf3", directory)
        extension = shutil.copy(ROOT / "test/fixtures/Power.sdf3", directory)
        for path in sorted((ROOT / "test/golden").glob("*.golden")):
            for line, source, expected, power, kind in cases(path):
                entry.write_bytes(source.encode())
                result = subprocess.run([driver, "--ast", extension if power else base, entry],
                                        capture_output=True, text=True, timeout=20)
                count += 1
                want = "".join(expected)
                if kind == "error":
                    rejected += 1
                    offset = int(want.split(" at byte ")[1])
                    prefix = source.encode()[:offset]
                    row = prefix.count(b"\n") + 1
                    column = len(prefix.rsplit(b"\n", 1)[-1]) + 1
                    want = f"{entry}:{row}:{column}: unexpected input\n"
                    ok = result.returncode == 1 and not result.stdout and result.stderr == want
                else:
                    ok = result.returncode == 0 and not result.stderr and result.stdout == want
                if not ok:
                    failures += 1
                    print(f"{path.name}:{line} {source!r}\n{result.stderr or result.stdout}expected {want}")
    print(f"{count - failures}/{count} cases matched ({count - rejected} trees, {rejected} diagnostics)")
    return int(not count or failures > 0)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1]))

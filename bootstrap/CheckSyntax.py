"""Run the Stage 0 syntax goldens through both independent compiler paths."""

import re
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[1]


def cases():
    for suite in ("syntax_values", "meta_values", "comptime_calls", "meta_flow", "partial_evaluation", "combinations"):
        text = (ROOT / "test/golden/jit" / (suite + ".golden")).read_text()
        for block in text.split("#case end"):
            if not block.strip():
                continue
            if suite != "syntax_values" and not re.search(r"\b(Syntax|quote)\b", block.partition("<<<")[2]):
                continue
            match = re.fullmatch(
                r"\s*#case ([^\n]+)\n<<< (\w+)\n(.*?)>>> --run([^\n]*)\nexit (\d+)\s*",
                block, re.S,
            )
            if not match:
                raise ValueError(f"Unsupported syntax golden in {suite}: {block}")
            yield match.groups()


def run(elite, driver, jit):
    failures = []
    selected = list(cases())
    if not selected:
        raise SystemExit("No syntax goldens found")
    grammar = ROOT / "src/Parser/Elite.sdf3"
    with TemporaryDirectory() as tmp:
        for index, (title, name, source, path, expected) in enumerate(selected, 1):
            if path.strip():
                entry = Path(path.strip().replace("{root}", str(ROOT)))
            else:
                entry = Path(tmp) / f"{index}-{name}.e"
                entry.write_text(source)
            ir = Path(tmp) / "program.ll"
            reference = subprocess.run([elite, "--run", entry], timeout=15)
            with ir.open("wb") as output:
                compiled = subprocess.run(
                    [driver, "--emit-llvm", grammar, entry],
                    stdout=output, timeout=30,
                )
            actual = None
            if compiled.returncode == 0:
                actual = subprocess.run([jit, ir], timeout=10).returncode
            binary = Path(tmp) / f"program-{index}"
            built = subprocess.run([driver, "--build", grammar, entry, "-o", binary], timeout=30)
            native = None
            if built.returncode == 0:
                native = subprocess.run([binary], timeout=10).returncode
            results = (reference.returncode, actual, native)
            if any(status != int(expected) for status in results):
                failures.append(
                    f"{title}: expected {expected}, Stage 0 {reference.returncode}, "
                    f"bootstrap JIT {actual}, native {native}"
                )
    if failures:
        raise SystemExit("\n".join(failures))
    print(f"Passed {len(selected)} syntax goldens")


if __name__ == "__main__":
    run(*sys.argv[1:])

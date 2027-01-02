"""Measure M6 opt-in costs and verify erasure on Linux. Pass elite and llc paths."""
import csv
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time


def measure(command):
    start = time.perf_counter_ns()
    with subprocess.Popen(command, stdout=subprocess.DEVNULL) as child:
        _, status, usage = os.wait4(child.pid, 0)
        elapsed = (time.perf_counter_ns() - start) / 1e6
        child.returncode = os.waitstatus_to_exitcode(status)
        if child.returncode:
            raise subprocess.CalledProcessError(child.returncode, command)
    return round(elapsed, 3), usage.ru_maxrss, round(1000 * (usage.ru_utime + usage.ru_stime), 3)


def main(elite, llc):
    repo = Path(__file__).resolve().parents[1]
    source = (repo / "examples/resource_safety/main.e").read_text()
    plain = "".join(line for line in source.splitlines(True) if " = safety.check" not in line)
    assert plain != source
    with tempfile.TemporaryDirectory() as tmp:
        root = Path(tmp)
        (root / ".elite-root").touch()
        shutil.copytree(repo / "library/safety", root / "safety")
        app = root / "app/main.e"
        app.parent.mkdir()
        outputs = []
        for program in (plain, source):
            app.write_text(program)
            ir = subprocess.check_output([elite, "--emit-llvm", "-O3", app])
            asm = subprocess.check_output([llc, "-O3", "-o", "-"], input=ir)
            if not ir or not asm:
                raise RuntimeError("Empty compiler output")
            outputs.append((ir, asm))
        if outputs[0] != outputs[1]:
            raise RuntimeError("Optimized IR or assembly changed")
        print("Identical LLVM IR and assembly (bytes):", *map(len, outputs[0]), file=sys.stderr)
        writer = csv.writer(sys.stdout, lineterminator="\n")
        writer.writerow(["sample", "checks", "elapsed_ms", "rss_kib", "cpu_ms"])
        modes = [("off", plain), ("on", source)]
        for sample in range(8):
            for mode, program in modes:
                app.write_text(program)
                result = measure([elite, "--check", app])
                if sample:
                    writer.writerow([sample, mode, *result])
            modes.reverse()


if __name__ == "__main__":
    main(*sys.argv[1:])

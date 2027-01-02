"""Run the Stage 0 IR microbenchmark on Linux and emit raw CSV to stdout."""
import csv
import itertools
import os
import subprocess
import sys


def measure(binary, case):
    # wait4 reports this child only, unlike RUSAGE_CHILDREN's cumulative peak.
    with subprocess.Popen([binary, *map(str, case)], stdout=subprocess.PIPE,
                          text=True) as process:
        data = process.stdout.read()
        _, status, usage = os.wait4(process.pid, 0)
        process.returncode = os.waitstatus_to_exitcode(status)
        if process.returncode:
            raise RuntimeError(f"{case} failed with status {process.returncode}")
    return [*data.strip().split(","), usage.ru_maxrss]


def main(binary):
    writer = csv.writer(sys.stdout)
    writer.writerow(["functions", "group_size", "rules", "shape", "sample",
                     "ms", "evaluations", "conflicts", "rss_kib"])
    for n, size, shape in itertools.product(
            [100, 500, 1000, 5000], [1, 10, 50, 100],
            ["chain", "tree", "shared", "recursive"]):
        counts = [0, 1, 5, 10, 50]
        for sample in range(8):
            for rules in counts:
                case = (n, size, rules, shape)
                result = measure(binary, case)
                if sample:
                    writer.writerow([*case, sample, *result])
            counts.reverse()
        sys.stdout.flush()


if __name__ == "__main__":
    main(sys.argv[1])

"""Compare acceptance on the source snapshot left by the TypeInference test."""
import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import subprocess


def check(tool, path):
    try:
        result = subprocess.run(
            [tool, "--check", path], capture_output=True, text=True, timeout=30,
            errors="replace"
        )
    except subprocess.TimeoutExpired:
        return None, "timeout"
    return result.returncode, next(iter(result.stderr.splitlines()), "")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("build", type=Path)
    parser.add_argument("--jobs", type=int, default=2)
    args = parser.parse_args()
    build = args.build.resolve()
    cases = sorted((build / "test/inference_cases/app").glob("*.e"))
    if not cases:
        parser.error("run the TypeInference test first")
    tools = [build / "bin" / name for name in ("elite", "elite-bootstrap")]
    for tool in tools:
        if not tool.is_file():
            parser.error(f"missing executable: {tool}")

    def compare(path):
        reference, driver = (check(tool, path) for tool in tools)
        if reference[0] == driver[0] and reference[0] in (0, 1):
            return True
        print(f"{path.name}: Stage 0 {reference}, bootstrap {driver}")
        return False

    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        matches = sum(pool.map(compare, cases))
    print(f"{matches}/{len(cases)} matching exit statuses")
    return int(matches != len(cases))


if __name__ == "__main__":
    raise SystemExit(main())

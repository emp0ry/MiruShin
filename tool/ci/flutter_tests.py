"""Split entire Flutter suites across runners to avoid loading every file on each runner."""

from pathlib import Path
import subprocess
import sys


def shard(root: Path, index: int, count: int) -> list[Path]:
    if not 0 <= index < count:
        raise ValueError("Invalid Flutter test shard")
    files = sorted(path for path in root.rglob("*_test.dart") if path.is_file())
    selected = files[index::count]
    if not selected:
        raise ValueError("Empty Flutter test shard")
    return selected


if __name__ == "__main__":
    index, count = map(int, sys.argv[1:])
    selected = shard(Path("test"), index, count)
    print(f"Flutter group {index + 1}/{count} has {len(selected)} test files", flush=True)
    sys.exit(subprocess.call(["flutter", "test", "--no-pub", "--reporter", "expanded", *selected]))

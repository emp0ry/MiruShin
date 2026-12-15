"""Fail packaging when the optimized host is missing a thumbnail FFI symbol."""
from pathlib import Path
import subprocess
import sys


def verify(binary: Path) -> None:
    required = {
        "_mirushin_seek_thumbnail_" + suffix
        for suffix in (
            "decode", "free", "output_size", "session_create", "session_open",
            "session_decode", "session_cancel", "session_reset_cancel", "session_destroy",
        )
    }
    arches = subprocess.check_output(["lipo", "-archs", binary], text=True).split()
    if not arches:
        raise SystemExit("No Mach-O slice")
    for arch in arches:
        rows = subprocess.check_output(["nm", "-arch", arch, "-gU", binary], text=True)
        exported = {line.split()[-1] for line in rows.splitlines() if line.strip()}
        missing = required - exported
        if missing:
            raise SystemExit(f"{binary.name} {arch} missing {', '.join(sorted(missing))}")
        print(f"{binary.name} {arch} exports all {len(required)} thumbnail functions")


if __name__ == "__main__":
    verify(Path(sys.argv[1]))

"""Stage a fresh Store edition dependency graph. Run Flutter in the result."""

import argparse
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
LEGACY_DATA = "lib/features/addons/data"
RUNTIME_FILES = {
    f"{LEGACY_DATA}/sora_js_runtime_io.dart",
    f"{LEGACY_DATA}/sora_js_runtime_web.dart",
}


def stage(destination: Path) -> None:
    if destination.exists() or destination.is_relative_to(ROOT):
        raise ValueError("Choose a new staging directory outside the source checkout.")
    paths = subprocess.check_output(
        ["git", "-C", str(ROOT), "ls-files", "-z", "--cached", "--others", "--exclude-standard"]
    ).decode().split("\0")
    destination.mkdir(parents=True)
    for path in sorted(set(paths) - {""}):
        source = ROOT / path
        if (path in RUNTIME_FILES or path.startswith("android/vendor/android-js-runtimes/")
                or path.startswith("tool/addon-torrent-companion/")
                or not source.is_file()):
            continue
        target = destination / path
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)

    (destination / LEGACY_DATA / "sora_js_runtime.dart").write_text(
        "export 'sora_js_runtime_disabled.dart';\n",
        encoding="utf-8",
    )
    manifest = destination / "pubspec.yaml"
    original = manifest.read_text(encoding="utf-8")
    lines = original.splitlines(keepends=True)
    kept = [line for line in lines if not line.startswith("  flutter_js:")]
    if kept == lines:
        raise RuntimeError("The Flutter dependency manifest changed. Review Store staging.")
    manifest.write_text("".join(kept), encoding="utf-8")

    consent = destination / "lib/features/addons/application/legacy_addon_access.dart"
    flags = consent.read_text(encoding="utf-8")
    marker = "const bool legacyRuntimeIncluded = true;"
    if flags.count(marker) != 1:
        raise RuntimeError("The Legacy build capability changed. Review Store staging.")
    consent.write_text(
        flags.replace(marker, "const bool legacyRuntimeIncluded = false;"), encoding="utf-8"
    )


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    args = parser.parse_args()
    stage(args.destination.resolve())
    print("Staged Store addon dependencies. Use --dart-define=MIRUSHIN_EDITION=store when building.")


if __name__ == "__main__":
    main()

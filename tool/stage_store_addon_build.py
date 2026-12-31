"""Stage an explicit distribution profile without the executable addon engine."""

import argparse
from pathlib import Path
import shutil
import subprocess

ROOT = Path(__file__).resolve().parents[1]
LEGACY_DATA = "lib/features/addons/data"
RUNTIME_FILES = {
    f"{LEGACY_DATA}/legacy_js_title_page.dart",
    f"{LEGACY_DATA}/legacy_js_runtime_io.dart",
    f"{LEGACY_DATA}/legacy_js_runtime_web.dart",
}
PROFILES_WITHOUT_LEGACY = (
    "apple-app-store", "google-play", "microsoft-store", "official-web",
    "ios-notarized",
)


def stage(destination: Path, profile: str) -> None:
    if profile not in PROFILES_WITHOUT_LEGACY:
        raise ValueError("Choose an explicit supported staging profile.")
    if destination.exists() or destination.is_relative_to(ROOT):
        raise ValueError("Choose a new staging directory outside the source checkout.")
    paths = subprocess.check_output(
        ["git", "-C", str(ROOT), "ls-files", "-z", "--cached", "--others", "--exclude-standard"]
    ).decode().split("\0")
    destination.mkdir(parents=True)
    for path in sorted(set(paths) - {""}):
        source = ROOT / path
        if ((path in RUNTIME_FILES and not (profile == "official-web" and path.endswith("_web.dart")))
                or (profile != "official-web" and path.startswith("web/legacy-web"))
                or path.startswith("android/vendor/android-js-runtimes/")
                or (profile != "microsoft-store" and path.startswith("tool/addon-torrent-companion/"))
                or not source.is_file()):
            continue
        target = destination / path
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, target)

    (destination / LEGACY_DATA / "legacy_js_runtime.dart").write_text(
        "export 'legacy_js_runtime_web.dart';\n" if profile == "official-web"
        else "export 'legacy_js_runtime_disabled.dart';\n",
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

    policy = destination / "lib/core/content/distribution_profile.dart"
    source = policy.read_text(encoding="utf-8")
    marker = "static const _stagedProfile = '';"
    if source.count(marker) != 1:
        raise RuntimeError("The distribution profile changed. Review Store staging.")
    policy.write_text(source.replace(marker, f"static const _stagedProfile = '{profile}';"), encoding="utf-8")

    if profile in ("apple-app-store", "ios-notarized"):
        # Omit installer probes and IPA validation from all three configurations.
        project = destination / "ios/Runner.xcodeproj/project.pbxproj"
        settings = project.read_text(encoding="utf-8")
        marker = "MIRUSHIN_INDEPENDENT_IOS"
        if settings.count(marker) != 3:
            raise RuntimeError("The iOS build conditions changed. Review Store staging.")
        project.write_text(settings.replace(marker, ""), encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--profile", choices=PROFILES_WITHOUT_LEGACY, required=True)
    args = parser.parse_args()
    stage(args.destination.resolve(), args.profile)
    print(f"Staged {args.profile} without the Legacy engine. Build this checkout.")
    print(f"Pass --dart-define=MIRUSHIN_DISTRIBUTION={args.profile} when building.")


if __name__ == "__main__":
    main()

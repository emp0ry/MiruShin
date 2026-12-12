"""Bundle the pinned desktop torrent runtime in an existing build."""

import argparse
import hashlib
from pathlib import Path
import platform
import shutil
import subprocess
import tarfile
from tempfile import TemporaryDirectory
import urllib.request
import zipfile

SOURCE = Path(__file__).resolve().parent
VERSION = "22.24.0"
RELEASE = f"node-v{VERSION}"
ARCHIVES = {
    "darwin-arm64.tar.gz": "3c50870c74752340f1413be9b5005f1b1d71dbbe8e1a890a9425568614a75b5b",
    "darwin-x64.tar.gz": "c31d8e8e0312aa534472f9bbc08745cc00df11ec32038a29a52c34a486478741",
    "linux-x64.tar.xz": "d97f6cf3dcda8aac8401ffc168b0e6b6debb387a10816752e40e4bc88de33fa2",
    "win-x64.zip": "4263b6f719b291ceec663d4416100e745429f3981e76eb97d362409e635e3366",
}
PLATFORMS = {
    "Darwin": {"darwin-arm64.tar.gz": "node-arm64", "darwin-x64.tar.gz": "node-x64"},
    "Linux": {"linux-x64.tar.xz": "node"},
    "Windows": {"win-x64.zip": "node.exe"},
}


def unpack_node(suffix: str, name: str, destination: Path, scratch: Path) -> None:
    filename = f"{RELEASE}-{suffix}"
    archive = scratch / filename
    if not archive.exists():
        base = f"https://nodejs.org/dist/v{VERSION}"
        with urllib.request.urlopen(f"{base}/{filename}", timeout=60) as response:
            with archive.open("wb") as output:
                shutil.copyfileobj(response, output)
    with archive.open("rb") as source:
        actual = hashlib.file_digest(source, "sha256").hexdigest()
    if actual != ARCHIVES[suffix]:
        raise ValueError(f"Node archive checksum mismatch: {filename}")

    root = filename.split(".tar")[0].removesuffix(".zip")
    executable = destination / name
    if suffix.endswith(".zip"):
        with zipfile.ZipFile(archive) as package:
            for member, target in (("node.exe", executable), ("LICENSE", destination / "LICENSE.node")):
                target.write_bytes(package.read(f"{root}/{member}"))
    else:
        with tarfile.open(archive) as package:
            for member, target in (("bin/node", executable), ("LICENSE", destination / "LICENSE.node")):
                source = package.extractfile(f"{root}/{member}")
                if source is None:
                    raise ValueError(f"Missing {member} in {filename}")
                with source, target.open("wb") as output:
                    shutil.copyfileobj(source, output)
    executable.chmod(0o755)


def stage(bundle: Path, archives: Path | None) -> None:
    host = platform.system()
    if host not in PLATFORMS or not bundle.is_dir():
        raise ValueError("Choose an existing macOS, Linux or Windows app bundle.")
    target = bundle / (
        "Contents/Resources/TorrentEngine" if host == "Darwin" else "data/torrent-engine"
    )
    with TemporaryDirectory() as temporary:
        work = Path(temporary)
        payload = work / "runtime"
        payload.mkdir()
        for name in ("companion.mjs", "package.json", "package-lock.json"):
            shutil.copy2(SOURCE / name, payload / name)
        shutil.copytree(SOURCE / "vendor", payload / "vendor")
        npm = shutil.which("npm.cmd" if host == "Windows" else "npm")
        if npm is None:
            raise ValueError("Install Node.js and npm on the build machine.")
        subprocess.run(
            [npm, "ci", "--omit=optional", "--ignore-scripts", "--no-fund", "--no-audit"],
            cwd=payload,
            check=True,
        )
        for suffix, executable in PLATFORMS[host].items():
            unpack_node(suffix, executable, payload, archives or work)
        machine = platform.machine().lower()
        executable = (
            f"node-{'arm64' if machine == 'arm64' else 'x64'}"
            if host == "Darwin"
            else next(iter(PLATFORMS[host].values()))
        )
        ready = subprocess.run(
            [str(payload / executable), str(payload / "companion.mjs"), "--managed"],
            input="",
            capture_output=True,
            text=True,
            timeout=15,
        )
        if ready.returncode:
            raise RuntimeError(f"Torrent engine failed to start: {ready.stderr.strip()}")
        if not any(line.startswith("http://127.0.0.1:") for line in ready.stdout.splitlines()):
            raise ValueError(f"Torrent engine did not announce its port: {ready.stderr.strip()}")
        shutil.rmtree(payload / "node_modules" / ".bin", ignore_errors=True)
        if target.exists():
            shutil.rmtree(target)
        shutil.copytree(payload, target)
    print(f"Bundled desktop torrent engine in {target}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bundle", type=Path)
    parser.add_argument("--archives", type=Path)
    args = parser.parse_args()
    stage(args.bundle.resolve(), args.archives)
